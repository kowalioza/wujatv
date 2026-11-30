import Foundation
import Network

// MARK: - Hub: bufor ostatnich danych kanału (odtwarzacz czyta go przez lokalny serwer)

/// Trzyma ostatnie ~48 MB strumienia na żywo. Odtwarzacz (VLC) czyta z niego przez http://127.0.0.1,
/// więc po zmianie zapasu można go uruchomić ponownie od dowolnego miejsca bez utraty obrazu.
final class Hub {
    static let shared = Hub()
    private let lock = NSLock()
    private var chunks: [(off: Int64, data: Data)] = []
    private(set) var start: Int64 = 0
    private(set) var end: Int64 = 0
    private(set) var gen = 0
    /// do którego miejsca odtwarzacz już pobrał dane – reszta to zapas czekający w buforze
    private(set) var readOff: Int64 = 0
    private var waiters: [() -> Void] = []
    private let cap: Int64 = 48 << 20
    /// szacowana przepływność strumienia (bajty/s) – do zamiany sekund zapasu na bajty
    private(set) var rate: Double = 1_000_000
    private var rateBytes: Int64 = 0
    private var rateAt = Date()

    func reset() -> Int {
        lock.lock()
        chunks.removeAll(); start = 0; end = 0; readOff = 0; gen += 1; rateBytes = 0; rateAt = Date(); rate = 1_000_000
        let w = waiters; waiters.removeAll()
        let g = gen
        lock.unlock()
        w.forEach { $0() }
        return g
    }

    func append(_ d: Data, gen g: Int) {
        guard !d.isEmpty else { return }
        lock.lock()
        guard g == gen else { lock.unlock(); return }
        chunks.append((end, d)); end += Int64(d.count); rateBytes += Int64(d.count)
        while end - start > cap, chunks.count > 1 { chunks.removeFirst(); start = chunks[0].off }
        let w = waiters; waiters.removeAll()
        lock.unlock()
        w.forEach { $0() }
    }

    /// Aktualizacja szacunku przepływności (wywoływana co kilka sekund, tylko gdy dane płyną w tempie na żywo).
    func sampleRate(realtime: Bool) {
        lock.lock(); defer { lock.unlock() }
        let dt = Date().timeIntervalSince(rateAt)
        guard dt >= 4 else { return }
        if realtime && rateBytes > 0 { rate = rate * 0.7 + (Double(rateBytes) / dt) * 0.3 }
        rateBytes = 0; rateAt = Date()
    }

    func read(from off: Int64, max: Int, gen g: Int) -> (Data?, Int64, Bool) {
        lock.lock(); defer { lock.unlock() }
        if g != gen { return (nil, off, true) }
        var o = off < start ? start : off
        if o >= end { return (nil, o, false) }
        var out = Data()
        for c in chunks where c.off + Int64(c.data.count) > o {
            let s = Int(o - c.off)
            let n = Swift.min(c.data.count - s, max - out.count)
            out.append(c.data.subdata(in: s..<(s + n)))
            o += Int64(n)
            if out.count >= max { break }
        }
        readOff = o
        return (out, o, false)
    }
    /// zapas w sekundach: dane w buforze, których odtwarzacz jeszcze nie pobrał
    var cushion: Double { lock.lock(); defer { lock.unlock() }; return Double(Swift.max(0, end - readOff)) / rate }
    var hasData: Bool { lock.lock(); defer { lock.unlock() }; return end > 0 }

    func wait(_ f: @escaping () -> Void) { lock.lock(); waiters.append(f); lock.unlock() }

    func offset(backSeconds: Double) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        if backSeconds < 0 { return start }
        return Swift.max(start, end - Int64(backSeconds * rate))
    }

    func tail(_ bytes: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        var out = Data()
        let from = Swift.max(start, end - Int64(bytes))
        for c in chunks where c.off + Int64(c.data.count) > from {
            let s = Swift.max(0, Int(from - c.off))
            out.append(c.data.subdata(in: s..<c.data.count))
        }
        return out
    }
    var bufferedSeconds: Double { lock.lock(); defer { lock.unlock() }; return Double(end - start) / rate }
}

// MARK: - Statystyki szybkiego ponownego połączenia (na kanał)

final class QuickStats {
    static let shared = QuickStats()
    private let lock = NSLock()
    private var m: [String: (tries: Int, wins: Int, failsInRow: Int, offUntil: Date)] = [:]
    func allowed(_ k: String) -> Bool { lock.lock(); defer { lock.unlock() }; return (m[k]?.offUntil ?? .distantPast) < Date() }
    func result(_ k: String, ok: Bool, hard: String? = nil) -> String {
        lock.lock(); defer { lock.unlock() }
        var s = m[k] ?? (0, 0, 0, .distantPast)
        s.tries += 1
        if ok { s.wins += 1; s.failsInRow = 0 } else { s.failsInRow += 1 }
        var msg = "skuteczne \(s.wins) z \(s.tries)"
        if let h = hard { s.offUntil = Date().addingTimeInterval(1800); msg = "wyłączone na tym kanale na 30 min (\(h))" }
        else if s.failsInRow >= 2 { s.offUntil = Date().addingTimeInterval(1800); s.failsInRow = 0; msg = "nie pomaga na tym kanale – wyłączone na 30 min (skuteczne \(s.wins) z \(s.tries))" }
        m[k] = s
        return msg
    }
}

// MARK: - LiveSource: jedno połączenie z serwerem dostawcy naraz

/// Pobiera strumień TS z serwera dostawcy (zawsze jedno połączenie), łączy ponownie po przerwach,
/// usuwa powtórzony obraz po ponownym połączeniu (porównanie pakietów TS) i mierzy przerwy w dostawie.
final class LiveSource: NSObject, URLSessionDataDelegate {
    let url: URL
    let name: String
    private let qkey: String
    private let gen: Int
    private let q = DispatchQueue(label: "wujatv.source")
    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var timer: DispatchSourceTimer?
    private var stopped = false

    // stan połączenia
    private var attempt = 0, fails = 0
    private var gotThisAttempt: Int64 = 0
    private var attemptAt = Date()
    private(set) var lastByte = Date()
    private(set) var started = false
    private var goodAt: Date?
    private var lastQuick = Date.distantPast
    private var probeAt: Date?
    private var probeNew = 0, probeNeed = 1
    private var reconnecting = false

    // przerwy w dostawie (koniec, długość)
    private(set) var gaps: [(at: Date, len: Double)] = []
    var silence: Double { started ? Date().timeIntervalSince(lastByte) : 0 }

    // deduplikacja po ponownym połączeniu
    private var carry = Data()
    private var synced = false
    private var ring = [UInt64](repeating: 0, count: 200_000)
    private var ringPos = 0
    private var ringSet: [UInt64: Int] = [:]
    private var skipping = false
    private var matched = 0, pre = 0, misses = 0
    private var pending = Data()
    private var skippedPk = 0

    var onFatal: ((String) -> Void)?
    /// serwer kilka razy z rzędu wysłał porcję danych i od razu zamknął połączenie
    var onChunky: (() -> Void)?
    private var shortEnds = 0
    private var attemptNew = 0
    private var headersLogged = false
    var onEvent: ((String) -> Void)?

    init(url: URL, name: String, gen: Int) {
        self.url = url; self.name = name; self.gen = gen
        var k = url.absoluteString
        if let i = k.firstIndex(of: "?") { k = String(k[..<i]) }
        qkey = k
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3600
        c.timeoutIntervalForResource = 24 * 3600
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 1
        // jak w wersji Windows: część dostawców zrywa połączenie po sekundzie, jeśli nie rozpozna odtwarzacza
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        let oq = OperationQueue(); oq.maxConcurrentOperationCount = 1; oq.underlyingQueue = q
        session = URLSession(configuration: c, delegate: self, delegateQueue: oq)
    }

    func start() {
        q.async {
            dlog("źródło", "łączę z kanałem „\(self.name)” (\(self.url.absoluteString))")
            self.connect()
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume(); self.timer = t
        }
    }

    func stop() {
        q.async {
            self.stopped = true
            self.timer?.cancel(); self.timer = nil
            self.task?.cancel(); self.task = nil
            self.session.invalidateAndCancel()
        }
    }

    private func connect() {
        guard !stopped else { return }
        var r = URLRequest(url: url)
        r.timeoutInterval = 20
        task = session.dataTask(with: r)
        gotThisAttempt = 0; attemptNew = 0; attemptAt = Date(); reconnecting = false
        if attempt > 0 { skipping = true; matched = 0; pre = 0; misses = 0; pending.removeAll(); synced = false; carry.removeAll(); skippedPk = 0 }
        attempt += 1
        task?.resume()
    }

    private func reconnect(_ why: String, delay: Double, countFail: Bool) {
        guard !stopped, !reconnecting else { return }
        reconnecting = true
        if countFail { fails += 1 }
        task?.cancel(); task = nil
        if fails >= 6 {
            dlog("źródło", "rezygnuję po \(fails) nieudanych próbach: \(why)")
            stopped = true
            let f = onFatal
            DispatchQueue.main.async { f?(why) }
            return
        }
        dlog("źródło", "\(why) – ponowne połączenie" + (delay > 0 ? " za \(delay.s1) s" : ""))
        q.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    private func tick() {
        guard !stopped, !reconnecting else { return }
        let now = Date()
        Hub.shared.sampleRate(realtime: started && now.timeIntervalSince(attemptAt) > 30)
        if !started || gotThisAttempt == 0 {
            if now.timeIntervalSince(attemptAt) > 20 { reconnect("brak odpowiedzi serwera przez 20 s", delay: 0.5 * Double(fails + 1), countFail: true) }
            return
        }
        let sil = now.timeIntervalSince(lastByte)
        // szybkie ponowne połączenie: serwer zamilkł w trakcie poprawnego odbioru
        if sil >= 2.5, probeAt == nil, let g = goodAt, now.timeIntervalSince(g) > 20, now.timeIntervalSince(lastQuick) > 20, QuickStats.shared.allowed(qkey) {
            lastQuick = now; probeAt = now; probeNew = 0
            probeNeed = max(200_000, Int(Hub.shared.rate))   // ok. 1 s obrazu
            dlog("źródło", "serwer milczy od \(sil.s1) s – szybkie ponowne połączenie")
            reconnect("szybkie ponowne połączenie", delay: 0, countFail: false)
            return
        }
        if let p = probeAt, now.timeIntervalSince(p) > 3 {
            let msg = QuickStats.shared.result(qkey, ok: false)
            dlog("źródło", "szybkie ponowne połączenie: \(probeNew / 1000) KB nowego obrazu w 3 s – nie pomogło (\(msg))")
            probeAt = nil
        }
        if sil > 14 { reconnect("serwer nie przysyła danych od \(Int(sil)) s", delay: 0.3, countFail: true) }
    }

    // MARK: URLSession
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let h = response as? HTTPURLResponse, h.statusCode != 200 {
            completionHandler(.cancel)
            if probeAt != nil {
                dlog("źródło", "szybkie ponowne połączenie: HTTP \(h.statusCode) – " + QuickStats.shared.result(qkey, ok: false, hard: "HTTP \(h.statusCode)"))
                probeAt = nil
            }
            reconnecting = false
            reconnect("serwer odpowiedział HTTP \(h.statusCode)", delay: 1.0 * Double(fails + 1), countFail: true)
            return
        }
        if !headersLogged, let h = response as? HTTPURLResponse {
            headersLogged = true
            let host = h.url?.host ?? "?"
            dlog("źródło", "odpowiedź serwera: HTTP \(h.statusCode), typ \(h.value(forHTTPHeaderField: "Content-Type") ?? "-"), długość \(h.expectedContentLength), serwer końcowy \(host == url.host ? "ten sam" : "inny (przekierowanie)")")
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task, !stopped else { return }
        let now = Date()
        let sil = now.timeIntervalSince(lastByte)
        if started && sil >= 1.5 && gotThisAttempt > 0 {
            gaps.append((now, sil)); if gaps.count > 50 { gaps.removeFirst(10) }
            dlog("źródło", "przerwa w dostawie danych od serwera: \(sil.s1) s")
            let ev = onEvent; DispatchQueue.main.async { ev?("gap") }
        }
        lastByte = now
        gotThisAttempt += Int64(data.count)
        if goodAt == nil { goodAt = now }
        if gotThisAttempt > 500_000 { fails = 0 }
        process(data)
    }

    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard t === task, !stopped else { return }
        let ns = error as NSError?
        if ns?.code == NSURLErrorCancelled { return }
        reconnecting = false
        let life = Date().timeIntervalSince(attemptAt)
        let why = (error.map { "połączenie przerwane (\($0.localizedDescription))" } ?? "serwer zakończył transmisję")
            + " po \(life.s1) s (odebrano \(gotThisAttempt / 1024) KB, nowych \(attemptNew / 1024) KB)"
        if gotThisAttempt > 0 && life < 8 { shortEnds += 1 } else { shortEnds = 0 }
        if shortEnds == 3, let f = onChunky {
            dlog("źródło", why + " – trzeci raz z rzędu, przerywam ponawianie")
            stopped = true; timer?.cancel(); timer = nil
            DispatchQueue.main.async { f() }
            return
        }
        reconnect(why, delay: gotThisAttempt > 0 ? min(0.3 * Double(1 << min(shortEnds, 4)), 3) : 0.6 * Double(fails + 1), countFail: gotThisAttempt == 0)
    }

    // MARK: pakiety TS
    private func hash(_ p: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in p { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }
    private func remember(_ h: UInt64) {
        let old = ring[ringPos]
        if old != 0, let c = ringSet[old] { if c <= 1 { ringSet.removeValue(forKey: old) } else { ringSet[old] = c - 1 } }
        ring[ringPos] = h; ringSet[h, default: 0] += 1
        ringPos = (ringPos + 1) % ring.count
    }

    private func process(_ data: Data) {
        carry.append(data)
        if !synced {
            // szukamy trzech kolejnych bajtów synchronizacji 0x47 co 188 bajtów
            var found = -1
            carry.withUnsafeBytes { b in
                let n = b.count
                var i = 0
                while i + 376 < n {
                    if b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47 { found = i; break }
                    i += 1
                }
            }
            if found < 0 { if carry.count > 1_000_000 { carry.removeFirst(carry.count - 400) }; return }
            if found > 0 { carry.removeFirst(found) }
            synced = true
        }
        let n = carry.count / 188 * 188
        guard n > 0 else { return }
        var out = Data(capacity: n)
        carry.withUnsafeBytes { all in
            var i = 0
            while i < n {
                let p = UnsafeRawBufferPointer(rebasing: all[i..<(i + 188)])
                i += 188
                if p[0] != 0x47 { synced = false; continue }
                let pid = (Int(p[1] & 0x1F) << 8) | Int(p[2])
                let h = hash(p)
                if skipping {
                    if ringSet[h] != nil { matched += 1; misses = 0; pending.removeAll(); skippedPk += 1; continue }
                    if matched == 0 {
                        pre += 1
                        if pre > 150_000 { skipping = false; HLS.shared.discontinuity(gen: gen); dlog("źródło", "po ponownym połączeniu brak wspólnego fragmentu – kontynuacja"); }
                        else { continue }
                    } else {
                        if pid == 0 || pid == 0x1FFF { continue }
                        misses += 1
                        pending.append(contentsOf: p)
                        if misses < 3 { continue }
                        skipping = false
                        dlog("źródło", "po ponownym połączeniu pominięto \(skippedPk) powtórzonych pakietów (\((Double(skippedPk * 188) / max(Hub.shared.rate, 1)).s1) s obrazu)")
                        out.append(pending); pending.removeAll()
                        continue
                    }
                }
                remember(h)
                out.append(contentsOf: p)
            }
        }
        carry.removeFirst(n)
        if !synced { carry.removeAll() }
        guard !out.isEmpty else { return }
        if !started { started = true; dlog("źródło", "pierwsze dane po \(Date().timeIntervalSince(attemptAt).s1) s") }
        if let p = probeAt {
            probeNew += out.count
            if probeNew >= probeNeed {
                let dt = Date().timeIntervalSince(p)
                let ok = dt <= 1.5
                dlog("źródło", "szybkie ponowne połączenie: nowy obraz po \(dt.s1) s od rozłączenia – \(ok ? "pomogło" : "nie pomogło") (\(QuickStats.shared.result(qkey, ok: ok)))")
                probeAt = nil
            }
        }
        attemptNew += out.count
        Hub.shared.append(out, gen: gen)
        HLS.shared.feed(out, gen: gen)
    }

    func recentGap(within s: Double) -> Double {
        q.sync {
            let now = Date()
            var g = gaps.filter { now.timeIntervalSince($0.at) < s }.map { $0.len }.max() ?? 0
            if started && !reconnecting { g = max(g, now.timeIntervalSince(lastByte) >= 1.5 ? now.timeIntervalSince(lastByte) : 0) }
            return g
        }
    }
    var silenceNow: Double { q.sync { started ? Date().timeIntervalSince(lastByte) : 0 } }
}

// MARK: - Lokalny serwer HTTP (odtwarzacz + strona z raportem w sieci domowej)

final class LocalServer {
    static let shared = LocalServer()
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private let q = DispatchQueue(label: "wujatv.server", attributes: .concurrent)
    var reportProvider: (() -> String)?

    func start() {
        for p in [UInt16(8090), 8091, 8092, 0] {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: p) ?? .any)
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                let sem = DispatchSemaphore(value: 0)
                var ok = false
                l.stateUpdateHandler = { st in
                    switch st {
                    case .ready: ok = true; sem.signal()
                    case .failed, .cancelled: sem.signal()
                    default: break
                    }
                }
                l.start(queue: q)
                _ = sem.wait(timeout: .now() + 2)
                if ok, let real = l.port?.rawValue { listener = l; port = real; dlog("serwer", "lokalny serwer na porcie \(real)"); return }
                l.cancel()
            } catch { continue }
        }
        dlog("serwer", "nie udało się uruchomić lokalnego serwera")
    }

    func hlsURL(gen: Int) -> URL { URL(string: "http://127.0.0.1:\(port)/hls/\(gen)/live.m3u8")! }
    func liveURL(back: Double, gen: Int) -> URL { URL(string: "http://127.0.0.1:\(port)/live/\(gen).ts?back=\(back)")! }

    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        receiveHead(c, Data())
    }

    private func receiveHead(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] d, _, done, err in
            guard let self = self else { return }
            var a = acc; if let d = d { a.append(d) }
            if let r = a.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: a[..<r.lowerBound], as: UTF8.self)
                self.handle(c, head)
            } else if done || err != nil || a.count > 65536 {
                c.cancel()
            } else {
                self.receiveHead(c, a)
            }
        }
    }

    private func isLocal(_ c: NWConnection) -> Bool {
        if case let .hostPort(host, _) = c.endpoint {
            let h = "\(host)"
            return h.hasPrefix("127.") || h == "::1" || h.hasPrefix("::ffff:127.")
        }
        return false
    }

    private func handle(_ c: NWConnection, _ head: String) {
        let first = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { c.cancel(); return }
        if String(parts[1]).hasPrefix("/live/") && !isLocal(c) { dlog("serwer", "odmowa /live dla \(c.endpoint)") }
        let target = String(parts[1])
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        if path.hasPrefix("/live/") {
            guard isLocal(c) else { send(c, 403, "text/plain", Data("tylko lokalnie".utf8)); return }
            let gen = Int(path.dropFirst(6).split(separator: ".").first ?? "") ?? -1
            let back = Double(comps?.queryItems?.first { $0.name == "back" }?.value ?? "-1") ?? -1
            let from = Hub.shared.offset(backSeconds: back)
            dlog("serwer", "odtwarzacz pobiera kanał z bufora (od \(from / 1000) KB, w buforze \(Hub.shared.bufferedSeconds.s1) s)")
            stream(c, gen: gen, from: from)
            return
        }
        if path.hasPrefix("/hls/") {
            guard isLocal(c) else { send(c, 403, "text/plain", Data("tylko lokalnie".utf8)); return }
            let parts = path.split(separator: "/")
            guard parts.count == 3, let gen = Int(parts[1]) else { send(c, 404, "text/plain", Data()); return }
            if parts[2] == "live.m3u8" { sendPlaylist(c, gen: gen, tries: 0); return }
            if let seq = Int(parts[2].split(separator: ".").first ?? ""), let d = HLS.shared.segment(gen: gen, seq: seq) {
                send(c, 200, "video/mp2t", d)
            } else { send(c, 404, "text/plain", Data()) }
            return
        }
        switch path {
        case "/raport.txt":
            send(c, 200, "text/plain; charset=utf-8", Data((reportProvider?() ?? "").utf8), download: "WUJA-TV-raport.txt")
        case "/probka.ts":
            send(c, 200, "video/mp2t", Hub.shared.tail(20 << 20), download: "probka.ts")
        default:
            let html = """
            <!doctype html><meta charset="utf-8"><title>WUJA TV – Apple TV</title>
            <body style="font-family:sans-serif;background:#111;color:#eee;padding:30px">
            <h1>WUJA TV na Apple TV \(appVersion) (\(appBuild))</h1>
            <p><a style="color:#ff8a3d;font-size:22px" href="/raport.txt">Pobierz raport (dziennik i stan odtwarzacza)</a></p>
            <p><a style="color:#ff8a3d" href="/probka.ts">Pobierz próbkę ostatniego kanału (do 20 MB)</a></p>
            <p style="color:#999">Loginy i hasła w raporcie są zamaskowane.</p></body>
            """
            send(c, 200, "text/html; charset=utf-8", Data(html.utf8))
        }
    }

    /// Lista odtwarzania: pierwsza odpowiedź czeka, aż uzbiera się kilka sekund obrazu (do 12 s).
    private func sendPlaylist(_ c: NWConnection, gen: Int, tries: Int) {
        let n = HLS.shared.count, dur = HLS.shared.totalDuration
        if (n >= 3 || dur >= 6 || (n >= 1 && tries > 40)), let pl = HLS.shared.playlist(gen: gen) {
            send(c, 200, "application/vnd.apple.mpegurl", Data(pl.utf8)); return
        }
        if tries > 120 { send(c, 404, "text/plain", Data()); return }
        q.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.sendPlaylist(c, gen: gen, tries: tries + 1) }
    }

    private func send(_ c: NWConnection, _ code: Int, _ type: String, _ body: Data, download: String? = nil) {
        var h = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if let d = download { h += "Content-Disposition: attachment; filename=\"\(d)\"\r\n" }
        h += "\r\n"
        var all = Data(h.utf8); all.append(body)
        c.send(content: all, completion: .contentProcessed { _ in c.cancel() })
    }

    private func stream(_ c: NWConnection, gen: Int, from: Int64) {
        let h = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        c.send(content: Data(h.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil { c.cancel(); return }
            self?.pump(c, gen: gen, off: from)
        })
    }

    private func pump(_ c: NWConnection, gen: Int, off: Int64) {
        let (d, next, gone) = Hub.shared.read(from: off, max: 256 * 1024, gen: gen)
        if gone { c.cancel(); return }
        guard let data = d else {
            Hub.shared.wait { [weak self] in self?.q.async { self?.pump(c, gen: gen, off: next) } }
            return
        }
        c.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil { c.cancel(); return }
            self?.pump(c, gen: gen, off: next)
        })
    }
}

/// Adres IPv4 Apple TV w sieci domowej (do strony z raportem).
func localIPAddress() -> String? {
    var addr: String?
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let i = p.pointee
        guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
        let name = String(cString: i.ifa_name)
        guard name.hasPrefix("en") else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            addr = String(cString: host)
            if name == "en0" { break }
        }
    }
    return addr
}
