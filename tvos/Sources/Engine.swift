import Foundation
import UIKit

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
    var heldMB: Double { lock.lock(); defer { lock.unlock() }; return Double(end - start) / 1_048_576 }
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
    // Ochrona przed powtórką po ponownym połączeniu: część serwerów wysyła wtedy jeszcze raz ostatnie kilkadziesiąt sekund
    // w innym „opakowaniu” (inne bajty, ten sam obraz) – porównanie pakietów tego nie wykrywa, więc pilnujemy czasu obrazu.
    private var maxPts: Int64 = -1
    private var gatePts: Int64 = -1
    private var gateArmed = false
    private var gateDropping = false
    private var gateDropped = 0
    private let hostKey: String
    var maxGapSession: Double { q.sync { gaps.map { $0.len }.max() ?? 0 } }

    var onFatal: ((String) -> Void)?
    /// serwer kilka razy z rzędu wysłał porcję danych i od razu zamknął połączenie
    var onChunky: (() -> Void)?
    /// serwer zamiast transmisji na żywo wysłał plik o znanej długości (plansza zastępcza dostawcy)
    var onFile: (() -> Void)?
    private var fileMode = false
    private var shortEnds = 0
    private var attemptNew = 0
    private var headersLogged = false
    var onEvent: ((String) -> Void)?
    /// konto, z którego pochodzi strumień, i sprawdzenie liczby aktywnych połączeń u dostawcy (active_cons)
    var acct = "-"
    var slotCheck: (() async -> Int?)?

    init(url: URL, name: String, gen: Int) {
        self.url = url; self.name = name; self.gen = gen
        var k = url.absoluteString
        if let i = k.firstIndex(of: "?") { k = String(k[..<i]) }
        qkey = k
        hostKey = "host:" + (url.host ?? "")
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
            self.gatedConnect()
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume(); self.timer = t
        }
    }

    func stop() {
        // od razu (nie w kolejce): następne połączenie, otwierane zaraz potem przez nowy kanał, musi o tym wiedzieć
        ConnGate.shared.closed(acct)
        q.async {
            self.stopped = true
            self.timer?.cancel(); self.timer = nil
            if self.task != nil { ConnGate.shared.closed(self.acct) }
            self.task?.cancel(); self.task = nil
            self.session.invalidateAndCancel()
        }
    }

    /// Konto z limitem 1 połączenia: zanim połączymy się ze strumieniem, upewniamy się, że dostawca zwolnił poprzednie
    /// połączenie (nasze własne – poprzedni kanał, podgląd klatki albo zerwane połączenie). Bez tego dostawca widział przez
    /// chwilę dwa połączenia, uznawał to za drugie urządzenie i zrywał transmisję.
    private func gatedConnect() {
        guard !stopped else { return }
        guard let chk = slotCheck, ConnGate.shared.needsWait(acct) else { connect(); return }
        let a = acct
        Task { [weak self] in
            let w = await ConnGate.shared.waitFree(a, check: chk)
            self?.q.async { [weak self] in
                guard let self = self else { return }
                if w.waited > 0.25 { dlog("źródło", "czekałem \(w.waited.s1) s, aż dostawca zwolni poprzednie połączenie (\(w.how))") }
                self.connect()
            }
        }
    }

    private func connect() {
        guard !stopped else { return }
        if probeAt != nil { probeAt = Date() }   // czas próby szybkiego połączenia liczymy od faktycznego połączenia
        var r = URLRequest(url: url)
        r.timeoutInterval = 20
        task = session.dataTask(with: r)
        gotThisAttempt = 0; attemptNew = 0; attemptAt = Date(); reconnecting = false
        if attempt > 0 { gateArmed = maxPts >= 0; gatePts = maxPts; gateDropping = false; gateDropped = 0 }
        if attempt > 0 { skipping = true; matched = 0; pre = 0; misses = 0; pending.removeAll(); synced = false; carry.removeAll(); skippedPk = 0 }
        attempt += 1
        task?.resume()
    }

    private func reconnect(_ why: String, delay: Double, countFail: Bool) {
        guard !stopped, !reconnecting else { return }
        reconnecting = true
        if countFail { fails += 1 }
        if task != nil { ConnGate.shared.closed(acct) }
        task?.cancel(); task = nil
        if fails >= 6 {
            dlog("źródło", "rezygnuję po \(fails) nieudanych próbach: \(why)")
            stopped = true
            let f = onFatal
            DispatchQueue.main.async { f?(why) }
            return
        }
        dlog("źródło", "\(why) – ponowne połączenie" + (delay > 0 ? " za \(delay.s1) s" : ""))
        q.asyncAfter(deadline: .now() + delay) { [weak self] in self?.gatedConnect() }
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
        // próg zależny od tego, jak ten serwer zwykle nadaje: przy porcjach co 2–3 s cisza 2,5 s to norma, nie awaria
        let usual = gaps.filter { now.timeIntervalSince($0.at) < 180 }.map { $0.len }.max() ?? 0
        let quickAfter = min(6, max(2.5, usual + 1.2))
        if sil >= quickAfter, probeAt == nil, let g = goodAt, now.timeIntervalSince(g) > 20, now.timeIntervalSince(lastQuick) > 20, QuickStats.shared.allowed(qkey), QuickStats.shared.allowed(hostKey) {
            lastQuick = now; probeAt = now; probeNew = 0
            probeNeed = max(200_000, Int(Hub.shared.rate))   // ok. 1 s obrazu
            dlog("źródło", "serwer milczy od \(sil.s1) s – szybkie ponowne połączenie")
            reconnect("szybkie ponowne połączenie", delay: 0, countFail: false)
            return
        }
        if let p = probeAt, now.timeIntervalSince(p) > 3 {
            let msg = QuickStats.shared.result(qkey, ok: false)
            _ = QuickStats.shared.result(hostKey, ok: false)   // dwa razy z rzędu bez skutku u tego dostawcy – wyłączone dla całego konta na 30 min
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
            if h.expectedContentLength > 0 { fileMode = true; let f = onFile; DispatchQueue.main.async { f?() } }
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
        ConnGate.shared.closed(acct)
        reconnecting = false
        if fileMode && error == nil {
            dlog("źródło", "serwer wysłał plik (\(gotThisAttempt / 1024) KB) zamiast transmisji na żywo – nie ponawiam")
            stopped = true; timer?.cancel(); timer = nil
            return
        }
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
            if found < 0 { if carry.count > 1_000_000 { carry = Data(carry.suffix(400)) }; return }
            if found > 0 { carry = Data(carry.dropFirst(found)) }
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
                // czas obrazu z nagłówka PES (pakiet zaczynający klatkę obrazu)
                if p[1] & 0x40 != 0 {
                    let afc = Int(p[3] >> 4) & 3
                    var off = 4
                    if afc & 2 != 0 { off = 5 + Int(p[4]) }
                    if afc & 1 != 0, off + 14 < 188, p[off] == 0, p[off + 1] == 0, p[off + 2] == 1, p[off + 3] & 0xF0 == 0xE0, p[off + 7] & 0x80 != 0 {
                        let pts = (Int64(p[off + 9] >> 1) & 7) << 30 | Int64(p[off + 10]) << 22 | Int64(p[off + 11] >> 1) << 15 | Int64(p[off + 12]) << 7 | Int64(p[off + 13] >> 1)
                        if gateArmed {
                            var d = pts - gatePts
                            if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            let sec = Double(d) / 90000
                            if !gateDropping {
                                if sec <= -1.0 && sec > -240 { gateDropping = true }                 // serwer zaczął od starszego obrazu
                                else { gateArmed = false; if sec < -240 || sec > 60 { HLS.shared.discontinuity(gen: gen) } }
                            }
                            if gateDropping {
                                let rai = afc & 2 != 0 && p[4] > 0 && p[5] & 0x40 != 0
                                if sec > 0 && (rai || sec > 2) {
                                    gateArmed = false; gateDropping = false
                                    dlog("źródło", "po ponownym połączeniu serwer powtórzył starszy obraz – pominięto \((Double(gateDropped * 188) / max(Hub.shared.rate, 1)).s1) s powtórki")
                                }
                            }
                        }
                        if !gateDropping {
                            var d = pts - maxPts
                            if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            if maxPts < 0 || d > 0 || d < -Int64(90000 * 30) { maxPts = pts }
                        }
                    }
                }
                if gateDropping { gateDropped += 1; continue }
                remember(h)
                out.append(contentsOf: p)
            }
        }
        // Reszta po pełnych pakietach (< 188 bajtów) jako NOWE, zwarte dane. Wcześniej było tu carry.removeFirst(n):
        // na typie Data to tylko przesuwa początek, a cała dotychczasowa pamięć zostaje – przy długim oglądaniu jednego
        // kanału bufor rósł o przepływność kanału (zmierzone ok. 45 MB na minutę, do 1,8 GB), aż system zaczynał
        // ostrzegać o pamięci (przycięcia obrazu) i w końcu zamykał aplikację. Zwalniało się tylko przy ponownym połączeniu.
        carry = (synced && n < carry.count) ? Data(carry.dropFirst(n)) : Data()
        guard !out.isEmpty else { return }
        if !started { started = true; dlog("źródło", "pierwsze dane po \(Date().timeIntervalSince(attemptAt).s1) s") }
        if let p = probeAt {
            probeNew += out.count
            if probeNew >= probeNeed {
                let dt = Date().timeIntervalSince(p)
                let ok = dt <= 1.5
                _ = QuickStats.shared.result(hostKey, ok: ok)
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

// MARK: - Lokalny serwer HTTP (odtwarzacz, raport i ustawienia z przeglądarki)

/// Serwer na zwykłych gniazdach BSD. Poprzedni (Network.framework) po chwilowej utracie sieci przestawał
/// przyjmować połączenia odtwarzacza z tego samego urządzenia – kanały ruszały wtedy po kilkunastu sekundach.
final class LocalServer {
    static let shared = LocalServer()
    private(set) var port: UInt16 = 0
    private var fd: Int32 = -1
    var reportProvider: (() -> String)?
    /// kod do strony ustawień (pokazywany w Ustawieniach na telewizorze)
    let code = String(format: "%04d", Int.random(in: 0...9999))

    private let lock = NSLock()
    private var listenGen = 0

    func start() {
        signal(SIGPIPE, SIG_IGN)
        listenNow(why: nil)
    }

    /// Otwiera gniazdo nasłuchujące (najpierw na dotychczasowym porcie) i uruchamia wątek przyjmujący połączenia.
    private func listenNow(why: String?) {
        lock.lock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd); fd = -1 }
        let prefer = port == 0 ? [8090, 8091, 8092, 8093] : [Int(port)] + [8090, 8091, 8092, 8093].filter { $0 != Int(port) }
        for attempt in 0..<3 {
            for p in prefer {
                let s = socket(AF_INET, SOCK_STREAM, 0)
                if s < 0 { continue }
                var yes: Int32 = 1
                setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
                var a = sockaddr_in()
                a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                a.sin_family = sa_family_t(AF_INET)
                a.sin_port = in_port_t(UInt16(p)).bigEndian
                a.sin_addr = in_addr(s_addr: INADDR_ANY)
                let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                if r == 0 && listen(s, 64) == 0 { fd = s; port = UInt16(p); break }
                close(s)
            }
            if fd >= 0 { break }
            usleep(100_000 * UInt32(attempt + 1))
        }
        let lfd = fd
        listenGen += 1
        let myGen = listenGen
        lock.unlock()
        guard lfd >= 0 else { dlog("serwer", "nie udało się uruchomić lokalnego serwera"); return }
        dlog("serwer", why == nil ? "lokalny serwer na porcie \(port)" : "lokalny serwer uruchomiony ponownie na porcie \(port) (\(why!))")
        Thread.detachNewThread { [weak self] in
            var errors = 0
            while true {
                var ca = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let c = withUnsafeMutablePointer(to: &ca) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(lfd, $0, &len) } }
                if c < 0 {
                    let e = errno
                    guard let me = self else { return }
                    me.lock.lock(); let current = me.listenGen; me.lock.unlock()
                    if current != myGen { return }                     // gniazdo zostało wymienione – ten wątek kończy pracę
                    if e == EINTR || e == EAGAIN || e == ECONNABORTED { continue }
                    errors += 1
                    // System potrafi zabrać gniazdo uśpionej aplikacji – wtedy każde accept kończy się błędem. Otwieramy nowe.
                    if errors >= 3 { me.listenNow(why: "gniazdo przestało przyjmować połączenia, błąd \(e)"); return }
                    usleep(50_000); continue
                }
                errors = 0
                var yes: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                var tv = timeval(tv_sec: 15, tv_usec: 0)
                setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                let local = ca.sin_addr.s_addr == in_addr_t(0x7F000001).bigEndian
                Thread.detachNewThread { self?.serve(c, local: local); close(c) }
            }
        }
    }

    /// Po powrocie aplikacji z tła gniazdo nasłuchujące bywa martwe (system zabiera je uśpionym aplikacjom) –
    /// odtwarzacz nie mógł wtedy pobrać obrazu z własnej aplikacji, a strona ustawień nie odpowiadała aż do ponownego uruchomienia.
    func restart(_ why: String) { listenNow(why: why) }

    /// Szybka próba: czy serwer odpowiada (pytanie /ping z tego samego urządzenia, do 0,4 s). Jeśli nie – nowe gniazdo.
    func ensureAlive() {
        if !ping() { listenNow(why: "serwer nie odpowiadał") }
    }
    private func ping() -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var tv = timeval(tv_sec: 0, tv_usec: 400_000)
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian
        a.sin_addr = in_addr(s_addr: in_addr_t(0x7F000001).bigEndian)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 { return false }
        let req = Array("GET /ping HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        if Darwin.send(s, req, req.count, 0) <= 0 { return false }
        var buf = [UInt8](repeating: 0, count: 64)
        return recv(s, &buf, buf.count, 0) > 0
    }

    func hlsURL(gen: Int) -> URL { URL(string: "http://127.0.0.1:\(port)/hls/\(gen)/live.m3u8")! }
    func liveURL(back: Double, gen: Int) -> URL { URL(string: "http://127.0.0.1:\(port)/live/\(gen).ts?back=\(back)")! }

    private func writeAll(_ c: Int32, _ d: Data) -> Bool {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
            var off = 0
            while off < b.count {
                let n = Darwin.send(c, b.baseAddress! + off, b.count - off, 0)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    private func respond(_ c: Int32, _ code: Int, _ type: String, _ body: Data, download: String? = nil) {
        var h = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if let d = download { h += "Content-Disposition: attachment; filename=\"\(d)\"\r\n" }
        h += "\r\n"
        var all = Data(h.utf8); all.append(body)
        _ = writeAll(c, all)
    }

    private func serve(_ c: Int32, local: Bool) {
        var acc = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        var headEnd: Range<Data.Index>?
        while headEnd == nil && acc.count < 65536 {
            let n = recv(c, &buf, buf.count, 0)
            if n <= 0 { return }
            acc.append(buf, count: n)
            headEnd = acc.range(of: Data("\r\n\r\n".utf8))
        }
        guard let he = headEnd else { return }
        let head = String(decoding: acc[..<he.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let comps = URLComponents(string: "http://x" + String(parts[1]))
        let path = comps?.path ?? "/"
        func q(_ n: String) -> String? { comps?.queryItems?.first { $0.name == n }?.value }

        if path.hasPrefix("/live/") {
            guard local else { respond(c, 403, "text/plain", Data()); return }
            let gen = Int(path.dropFirst(6).split(separator: ".").first ?? "") ?? -1
            var off = Hub.shared.offset(backSeconds: Double(q("back") ?? "-1") ?? -1)
            dlog("serwer", "VLC pobiera kanał z bufora (w buforze \(Hub.shared.bufferedSeconds.s1) s)")
            guard writeAll(c, Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n".utf8)) else { return }
            while true {
                let (d, next, gone) = Hub.shared.read(from: off, max: 256 * 1024, gen: gen)
                if gone { return }
                off = next
                if let d = d { if !writeAll(c, d) { return } } else {
                    let sem = DispatchSemaphore(value: 0)
                    Hub.shared.wait { sem.signal() }
                    _ = sem.wait(timeout: .now() + 1)
                }
            }
        }
        if path.hasPrefix("/hls/") {
            guard local else { respond(c, 403, "text/plain", Data()); return }
            let pp = path.split(separator: "/")
            guard pp.count == 3, let gen = Int(pp[1]) else { respond(c, 404, "text/plain", Data()); return }
            if pp[2] == "live.m3u8" {
                // pierwsza odpowiedź czeka, aż będą co najmniej 2 odcinki (do 12 s)
                for t in 0..<120 {
                    let n = HLS.shared.count
                    // „settled”: pierwsza porcja od serwera (kilkanaście sekund naraz) została już pocięta – lista od razu kończy się przy nadawaniu
                    if ((n >= 2 && ((HLS.shared.startReady && HLS.shared.settled) || t > 50)) || (n >= 1 && t > 60)), let pl = HLS.shared.playlist(gen: gen) {
                        respond(c, 200, "application/vnd.apple.mpegurl", Data(pl.utf8)); return
                    }
                    usleep(100_000)
                }
                respond(c, 404, "text/plain", Data()); return
            }
            if let seq = Int(pp[2].split(separator: ".").first ?? ""), let d = HLS.shared.segment(gen: gen, seq: seq) {
                respond(c, 200, "video/mp2t", d)
            } else { respond(c, 404, "text/plain", Data()) }
            return
        }
        switch path {
        case "/raport.txt":
            respond(c, 200, "text/plain; charset=utf-8", Data((reportProvider?() ?? "").utf8), download: "BynioTV-raport.txt")
        case "/probka.ts":
            respond(c, 200, "video/mp2t", Hub.shared.tail(20 << 20), download: "probka.ts")
        case "/logo.png":
            let d = UIImage(named: "Logo")?.pngData() ?? Data()
            respond(c, d.isEmpty ? 404 : 200, "image/png", d)
        case "/api/stats":
            respond(c, 200, "application/json; charset=utf-8", Diag.stats())
        case "/ping":
            respond(c, 200, "text/plain", Data("ok".utf8))
        case "/api/cats":
            guard q("k") == code else { respond(c, 403, "text/plain; charset=utf-8", Data("Nieprawidłowy kod".utf8)); return }
            let d = CatsCache.shared.get()   // bez czekania na główny wątek (groziło zawieszeniem obrazu)
            respond(c, 200, "application/json; charset=utf-8", d)
        case "/api/ostest":
            guard q("k") == code else { respond(c, 403, "text/plain; charset=utf-8", Data("Nieprawidłowy kod".utf8)); return }
            var body = Data(acc[he.upperBound...])
            let want = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            while body.count < want && want < 1 << 20 {
                let n = recv(c, &buf, buf.count, 0)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: String] ?? [:]
            let sem = DispatchSemaphore(value: 0)
            let box = TextBox()
            Task.detached {
                if let k = o["omdb"] { box.text = await MetaService.shared.testOmdb(k) }
                else { box.text = await SubsService.shared.testLogin(key: o["key"] ?? "", user: o["user"] ?? "", pass: o["pass"] ?? "") }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 20)
            respond(c, 200, "text/plain; charset=utf-8", Data((box.text.isEmpty ? "Brak odpowiedzi serwisu w 20 s." : box.text).utf8))
        case "/api/config":
            guard q("k") == code else { respond(c, 403, "text/plain; charset=utf-8", Data("Nieprawidłowy kod – sprawdź go w Ustawieniach na telewizorze.".utf8)); return }
            if method == "POST" {
                var body = Data(acc[he.upperBound...])
                let want = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                while body.count < want && want < 20 << 20 {
                    let n = recv(c, &buf, buf.count, 0)
                    if n <= 0 { break }
                    body.append(buf, count: n)
                }
                let err: String? = DispatchQueue.main.sync { Store.shared.importConfig(body) }
                respond(c, err == nil ? 200 : 400, "text/plain; charset=utf-8", Data((err ?? "Zapisano").utf8))
            } else {
                let d: Data = DispatchQueue.main.sync { Store.shared.exportConfig() }
                respond(c, 200, "application/json; charset=utf-8", d)
            }
        default:
            respond(c, 200, "text/html; charset=utf-8", Data(webPage.utf8))
        }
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

final class TextBox: @unchecked Sendable { var text = "" }

/// Pilnuje, żeby aplikacja nie miała u dostawcy dwóch połączeń ze strumieniem naraz na koncie z limitem 1.
/// Zapamiętuje, kiedy na danym koncie zamknęliśmy ostatnie połączenie; nowe czeka, aż dostawca pokaże 0 aktywnych
/// połączeń (sprawdzenie przez API konta, nie liczy się jako połączenie ze strumieniem), najwyżej ok. 4 s.
final class ConnGate {
    static let shared = ConnGate()
    private let lock = NSLock()
    private var closedAt: [String: Date] = [:]
    private var limits: [String: Int] = [:]
    func setLimit(_ acct: String, _ n: Int) { lock.lock(); limits[acct] = n; lock.unlock() }
    /// nieznany limit traktujemy ostrożnie jak 1
    func limit(_ acct: String) -> Int { lock.lock(); defer { lock.unlock() }; return limits[acct] ?? 1 }
    func closed(_ acct: String) { lock.lock(); closedAt[acct] = Date(); lock.unlock() }
    func sinceClose(_ acct: String) -> Double { lock.lock(); defer { lock.unlock() }; return closedAt[acct].map { Date().timeIntervalSince($0) } ?? 999 }
    /// czekamy tylko na kontach z limitem 1 i tylko, gdy połączenie zamknęliśmy przed chwilą
    func needsWait(_ acct: String) -> Bool { limit(acct) <= 1 && sinceClose(acct) < 5 }

    func waitFree(_ acct: String, check: () async -> Int?) async -> (waited: Double, how: String) {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 4 {
            if let a = await check() {
                if a < limit(acct) { return (Date().timeIntervalSince(t0), "aktywne połączenia: \(a)") }
            } else if sinceClose(acct) > 1.5 {
                return (Date().timeIntervalSince(t0), "brak odpowiedzi API konta – minęło 1,5 s")
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        return (Date().timeIntervalSince(t0), "limit czasu 4 s")
    }
}
