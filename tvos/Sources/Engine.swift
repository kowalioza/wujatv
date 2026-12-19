import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import Network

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
    // najwyższy priorytet: odbiór obrazu nie może czekać na miniatury, okładki ani przewijanie list
    private let q = DispatchQueue(label: "wujatv.source", qos: .userInteractive)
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

    // składanie pakietów i usuwanie powtórek po ponownym połączeniu (TSFilter.swift)
    private let filter = TSFilter()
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
    /// typowa przerwa w dostawie u tego dostawcy (s), z historii konta
    var typicalGap = 0.0
    /// to połączenie poszło mimo „zajętego” konta w API – jego wynik uczy ConnGate, ile naprawdę trzeba czekać
    private var lagProbe = false
    /// ile czekać na odpowiedź serwera, zanim ponowimy to samo połączenie (raz) – ustawia odtwarzacz z historii konta
    var firstWait = 3.0
    private var gotResponse = false
    private let busyLock = NSLock()
    private var busyUntil = Date.distantPast
    /// Źródło jest w trakcie ponownej próby: czeka na zwolnienie połączenia u dostawcy albo dopiero co się połączyło.
    var retryInProgress: Bool { busyLock.lock(); defer { busyLock.unlock() }; return Date() < busyUntil }
    /// nigdy nie skraca wcześniej ustawionego czasu (raport 3.11.1: krótszy wpis po połączeniu kasował dłuższy sprzed czekania)
    private func busy(_ s: Double) { busyLock.lock(); busyUntil = max(busyUntil, Date().addingTimeInterval(s)); busyLock.unlock() }
    private var respondedAt: Date?
    /// ile sekund temu serwer przyjął połączenie (HTTP 200) w bieżącej próbie; nil – jeszcze nie odpowiedział
    var sinceResponse: Double? { busyLock.lock(); defer { busyLock.unlock() }; return respondedAt.map { Date().timeIntervalSince($0) } }
    private var earlyRetries = 0
    var slotCheck: (() async -> Int?)?
    /// największa przerwa w dostawie zapamiętana dla tego kanału (z poprzednich włączeń)
    var knownGap = 0.0
    /// ile łącznie czekaliśmy na zwolnienie poprzedniego połączenia u dostawcy (do pomiaru startu kanału)
    private var gateTotal = 0.0
    private var gateBusy = false
    /// trwa czekanie na zwolnienie połączenia (jeszcze nie łączymy się z kanałem)
    var gateWaiting: Bool { busyLock.lock(); defer { busyLock.unlock() }; return gateBusy }
    /// pierwsze połączenie zawisło po czekaniu przerwanym limitem – czy to wina konta, okaże się, gdy ponowione da obraz
    private var hangSuspect = false
    private var lastHttp = 0, httpRepeats = 0
    var gateWaited: Double { busyLock.lock(); defer { busyLock.unlock() }; return gateTotal }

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
        let oq = OperationQueue(); oq.maxConcurrentOperationCount = 1; oq.qualityOfService = .userInteractive; oq.underlyingQueue = q
        session = URLSession(configuration: c, delegate: self, delegateQueue: oq)
        let g = gen
        filter.onDiscontinuity = { HLS.shared.discontinuity(gen: g) }
    }

    func start() {
        q.async {
            dlog("źródło", "łączę z kanałem „\(self.name)” (\(self.url.absoluteString))")
            self.gatedConnect()
            let t = DispatchSource.makeTimerSource(queue: self.q)
            #if os(macOS)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))   // Mac na baterii: łączenie wybudzeń
            #else
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            #endif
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
        if attempt > 0 { busy(ConnGate.shared.maxWait(a) + 4) }
        busyLock.lock(); gateBusy = true; busyLock.unlock()
        Task { [weak self] in
            let w = await ConnGate.shared.waitFree(a, check: chk)
            self?.q.async { [weak self] in
                guard let self = self else { return }
                if w.waited > 0.25 { dlog("źródło", "czekałem \(w.waited.s1) s, aż dostawca zwolni poprzednie połączenie (\(w.how))") }
                self.busyLock.lock(); self.gateTotal += w.waited; self.gateBusy = false; self.busyLock.unlock()
                self.lagProbe = w.timedOut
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
        gotThisAttempt = 0; attemptNew = 0; attemptAt = Date(); reconnecting = false; gotResponse = false
        busyLock.lock(); respondedAt = nil; busyLock.unlock()
        if attempt > 0 { filter.reconnected(); busy(4) }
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
            // Serwer nie odpowiedział wcale (nawet nagłówkami): zwykle zawieszone połączenie po stronie dostawcy – drugie
            // połączenie z tym samym źródłem zwykle od razu działa. Ponawiamy raz, zanim odtwarzacz sięgnie po inne konto.
            if !gotResponse, task != nil, earlyRetries < 1, now.timeIntervalSince(attemptAt) > firstWait {
                earlyRetries += 1
                // połączenie zawisło zaraz po czekaniu przerwanym limitem czasu (dostawca nadal pokazywał stare połączenie):
                // na tym koncie trzeba czekać do faktycznego zwolnienia
                // Samo zawiśnięcie niczego nie dowodzi – tak samo zachowuje się kanał wyłączony u dostawcy (raport 3.11.0:
                // po kilku martwych kanałach konto zostało uznane za „wymagające czekania” i każda zmiana kanału czekała do 8 s).
                // Konto oznaczamy dopiero, gdy ponowione połączenie da obraz.
                if lagProbe { lagProbe = false; hangSuspect = true }
                busy(ConnGate.shared.maxWait(acct) + 5)
                dlog("źródło", "serwer nie odpowiedział w \(firstWait.s1) s – ponawiam połączenie z tym samym źródłem")
                reconnect("ponowienie bez odpowiedzi serwera", delay: 0, countFail: false)
                return
            }
            if now.timeIntervalSince(attemptAt) > 20 { reconnect("brak odpowiedzi serwera przez 20 s", delay: 0.5 * Double(fails + 1), countFail: true) }
            return
        }
        let sil = now.timeIntervalSince(lastByte)
        // szybkie ponowne połączenie: serwer zamilkł w trakcie poprawnego odbioru
        // próg zależny od tego, jak ten serwer zwykle nadaje: przy porcjach co 2–3 s cisza 2,5 s to norma, nie awaria
        let usual = gaps.filter { now.timeIntervalSince($0.at) < 180 }.map { $0.len }.max() ?? 0
        // także typowa przerwa całego konta: na kanale świeżo włączonym historia z 3 min jest pusta, a dostawca nadający
        // porcjami co 2 s dawał wtedy próg 2,5 s – ponowne łączenie bez potrzeby (na koncie z limitem 1 kosztuje ok. 4 s czekania)
        // Źródło nadające porcjami co ok. 10 s (raport 3.15.0, Polsat Sport Extra 4): cisza 7–9 s jest tam normą, a próg
        // ograniczony do 6 s powodował ponowne łączenie co 20 s – za każdym razem serwer powtarzał 9 s starego obrazu,
        // a aplikacja uznawała to za „pomogło”. Próg rośnie więc razem z przerwami tego kanału (także zapamiętanymi), do 14 s.
        var quickAfter = min(14, max(2.5, max(usual, knownGap) * 1.3 + 1.2, typicalGap + 1.2))
        // Konto z limitem 1 połączenia: ponowne połączenie kosztuje tu ok. 4–5 s (dostawca długo zgłasza nasze stare
        // połączenie jako zajęte – raport 3.7.4: cisza 2,6 s + 4,3 s czekania = zacięcie 2 s, a serwer zwykle sam wznawia
        // nadawanie po ok. 2 s). Łączymy się więc od nowa dopiero przy wyraźnej awarii.
        if ConnGate.shared.limit(acct) <= 1 { quickAfter = max(quickAfter, 5) }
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
        gotResponse = true
        if let h = response as? HTTPURLResponse, h.statusCode != 200 {
            if lagProbe { lagProbe = false; ConnGate.shared.learned(acct, ok: false) }
            completionHandler(.cancel)
            if probeAt != nil {
                dlog("źródło", "szybkie ponowne połączenie: HTTP \(h.statusCode) – " + QuickStats.shared.result(qkey, ok: false, hard: "HTTP \(h.statusCode)"))
                probeAt = nil
            }
            reconnecting = false
            // Trzecia z rzędu taka sama odmowa (np. HTTP 407), zanim przyszły jakiekolwiek dane: kanał jest u dostawcy
            // wyłączony – od razu zapasowe źródło albo plansza, zamiast ponawiać przez kilkanaście sekund.
            let code = h.statusCode
            httpRepeats = code == lastHttp ? httpRepeats + 1 : 1; lastHttp = code
            if !started, (400..<500).contains(code), httpRepeats >= 3 {
                dlog("źródło", "serwer trzeci raz odpowiedział HTTP \(code) – kanał jest u dostawcy niedostępny, nie ponawiam")
                if task != nil { ConnGate.shared.closed(acct) }
                task = nil; stopped = true
                let f = onFatal
                DispatchQueue.main.async { f?("serwer dostawcy odrzuca ten kanał (HTTP \(code))") }
                return
            }
            reconnect("serwer odpowiedział HTTP \(h.statusCode)", delay: 1.0 * Double(fails + 1), countFail: true)
            return
        }
        busyLock.lock(); respondedAt = Date(); busyLock.unlock()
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
    private func process(_ data: Data) {
        let out = filter.process(data, rate: Hub.shared.rate)
        guard !out.isEmpty else { return }
        if !started { started = true; dlog("źródło", "pierwsze dane po \(Date().timeIntervalSince(attemptAt).s1) s") }
        if hangSuspect { hangSuspect = false; ConnGate.shared.hung(acct) }
        if lagProbe { lagProbe = false; ConnGate.shared.learned(acct, ok: true) }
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

    /// System zgłosił zmianę sieci (powrót łącza, zmiana Wi-Fi/kabel). Jeśli dane od dostawcy stoją – łączymy się od razu,
    /// zamiast czekać, aż cisza serwera dojdzie do progu (do 14 s). Gdy dane płyną, nic nie robimy.
    func networkChanged() {
        q.async {
            guard !self.stopped, !self.reconnecting else { return }
            let now = Date()
            if self.started && self.gotThisAttempt > 0 {
                let sil = now.timeIntervalSince(self.lastByte)
                if sil >= 1.0 { self.reconnect("zmiana sieci, serwer milczy od \(sil.s1) s", delay: 0, countFail: false) }
                else { dlog("źródło", "zmiana sieci – dane płyną dalej, bez ponownego łączenia") }
            } else if self.task != nil, now.timeIntervalSince(self.attemptAt) > 2 {
                self.reconnect("zmiana sieci w trakcie łączenia", delay: 0, countFail: false)
            }
        }
    }

    func recentGap(within s: Double) -> Double {
        q.sync {
            let now = Date()
            var g = gaps.filter { now.timeIntervalSince($0.at) < s }.map { $0.len }.max() ?? 0
            // trwająca cisza liczy się także w trakcie ponownego łączenia – wcześniej wtedy wychodziło „dane płyną”,
            // przez co odtwarzacz był niepotrzebnie otwierany na nowo, a zacięcie przypisywane odtwarzaczowi zamiast dostawcy
            if started { let sil = now.timeIntervalSince(lastByte); if sil >= 1.5 { g = max(g, sil) } }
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
        let acceptThread = Thread { [weak self] in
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
                // obraz dla odtwarzacza (lokalne połączenia) z najwyższym priorytetem; strona ustawień z sieci – zwykłym
                let t = Thread { self?.serve(c, local: local); close(c) }
                t.qualityOfService = local ? .userInteractive : .utility
                t.start()
            }
        }
        acceptThread.qualityOfService = .userInteractive
        acceptThread.start()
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
        case "/klatka0.jpg", "/klatka1.jpg", "/klatka2.jpg", "/klatka3.jpg", "/klatka4.jpg", "/klatka5.jpg":
            // diagnostyka odczytu zegara: ostatnie klatki, z których porównanie źródeł próbowało go odczytać
            let n = Int(String(path.dropFirst(7).prefix(1))) ?? 0
            if let d = FrameDump.shared.get(n) { respond(c, 200, "image/jpeg", d) } else { respond(c, 404, "text/plain; charset=utf-8", Data("brak".utf8)) }
        case "/wydarzenia.txt":
            respond(c, 200, "text/plain; charset=utf-8", Data(EventsDump.get().utf8))
        case "/api/mark":
            // widz zaznacza z telefonu chwilę przycięcia obrazu – w raporcie widać, co się wtedy działo
            dlog("widz", "▶▶▶ ZAZNACZONE PRZYCIĘCIE OBRAZU (przycisk na stronie ustawień)")
            respond(c, 200, "text/plain; charset=utf-8", Data("ok".utf8))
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
        case "/api/pair", "/api/sync":
            // synchronizacja kont i list między urządzeniami w sieci domowej (Sync.swift)
            var body = Data(acc[he.upperBound...])
            let want = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            while body.count < want && want < 20 << 20 {
                let n = recv(c, &buf, buf.count, 0)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            var pa = sockaddr_in()
            var plen = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &pa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(c, $0, &plen) } }
            let ip = String(cString: inet_ntoa(pa.sin_addr))
            let (pk, sk, sp, sc) = (q("k"), q("key"), q("port"), code)
            let r: (Int, Data) = DispatchQueue.main.sync { Sync.shared.serve(path: path, method: method, code: pk, key: sk, port: sp, ip: ip, body: body, serverCode: sc) }
            respond(c, r.0, "application/json; charset=utf-8", r.1)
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

/// Jednorazowy znacznik (pierwszy chętny wygrywa) – do wyścigu „odpowiedź albo limit czasu”.
final class OnceFlag: @unchecked Sendable {
    private let l = NSLock()
    private var done = false
    func claim() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true }
}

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
    func limit(_ acct: String) -> Int { lock.lock(); defer { lock.unlock() }; return max(limits[acct] ?? 1, tested[acct] ?? 0) }
    /// wynik testu jednoczesnych połączeń (Ustawienia): gdy dwa połączenia naraz działały, konto nie wymaga czekania na zwolnienie
    private var tested: [String: Int] = (UserDefaults.standard.dictionary(forKey: "connTested") as? [String: Int]) ?? [:]
    func setTested(_ acct: String, _ n: Int) { lock.lock(); tested[acct] = n; let t = tested; lock.unlock(); UserDefaults.standard.set(t, forKey: "connTested") }
    func closed(_ acct: String) { lock.lock(); closedAt[acct] = Date(); lock.unlock() }
    func sinceClose(_ acct: String) -> Double { lock.lock(); defer { lock.unlock() }; return closedAt[acct].map { Date().timeIntervalSince($0) } ?? 999 }
    /// czekamy tylko na kontach z limitem 1 i tylko, gdy połączenie zamknęliśmy przed chwilą
    func needsWait(_ acct: String) -> Bool { limit(acct) <= 1 && sinceClose(acct) < 5 }

    /// Nauka konta: część dostawców jeszcze kilka sekund po rozłączeniu pokazuje w API nasze stare połączenie jako
    /// aktywne, choć nowe przyjmuje bez problemu (raport: po każdym „limicie czasu 4 s” obraz przychodził po 0,2–0,3 s).
    /// Na takim koncie każda zmiana kanału kosztowała 4 s czekania. Po 2 takich udanych połączeniach czekamy najwyżej 1,2 s;
    /// gdy połączenie po skróconym czekaniu zostanie odrzucone – wracamy do pełnych 4 s.
    private var lagOK: [String: Int] = (UserDefaults.standard.dictionary(forKey: "connLag") as? [String: Int]) ?? [:]
    /// Konta, na których połączenie przed faktycznym zwolnieniem poprzedniego zawisło: czekamy dłużej (do 8 s).
    /// Oznaczenie nie jest już trwałe (raport 3.20.0: po jednym zawieszeniu każda zmiana kanału i każde ponowne połączenie
    /// czekały do 8 s, choć po czekaniu obraz przychodził od razu): wygasa po 20 minutach, a po udanym połączeniu
    /// mimo „limitu czasu” skraca się do 5 s; po dwóch takich – znika.
    private var strictAt: [String: Double] = (UserDefaults.standard.dictionary(forKey: "connStrict3") as? [String: Double]) ?? [:]
    private var strictOK: [String: Int] = [:]
    private func isStrict(_ acct: String) -> Bool { strictAt[acct].map { Date().timeIntervalSince1970 - $0 < 1200 } ?? false }
    func maxWait(_ acct: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        if isStrict(acct) { return (strictOK[acct] ?? 0) >= 1 ? 5 : 8 }
        return (lagOK[acct] ?? 0) >= 2 ? 1.2 : 4
    }
    func hung(_ acct: String) {
        lock.lock()
        let new = !isStrict(acct)
        strictAt[acct] = Date().timeIntervalSince1970; strictOK[acct] = 0
        lagOK[acct] = 0
        let s = strictAt, d = lagOK
        lock.unlock()
        UserDefaults.standard.set(s, forKey: "connStrict3"); UserDefaults.standard.set(d, forKey: "connLag")
        if new { dlog("źródło", "konto: połączenie przed zwolnieniem poprzedniego zawisa – przez 20 min czekam na zwolnienie do 8 s") }
    }
    func learned(_ acct: String, ok: Bool) {
        lock.lock()
        if isStrict(acct) {
            // połączenie po czekaniu przerwanym limitem czasu udało się: dostawca zwalnia szybciej, niż pokazuje jego API
            var note = ""
            if ok {
                let n = (strictOK[acct] ?? 0) + 1
                strictOK[acct] = n
                if n >= 2 { strictAt[acct] = nil; note = "konto: dwa udane połączenia mimo limitu czasu – wracam do zwykłego czekania (do 4 s)" }
                else { note = "konto: połączenie udane mimo limitu czasu – czekanie skrócone do 5 s" }
            }
            lagOK[acct] = 0
            let s = strictAt, d = lagOK
            lock.unlock()
            UserDefaults.standard.set(s, forKey: "connStrict3"); UserDefaults.standard.set(d, forKey: "connLag")
            if !note.isEmpty { dlog("źródło", note) }
            return
        }
        let before = lagOK[acct] ?? 0
        lagOK[acct] = ok ? min(5, before + 1) : 0
        let d = lagOK
        lock.unlock()
        UserDefaults.standard.set(d, forKey: "connLag")
        if ok && before == 1 { dlog("źródło", "konto: dostawca przyjmuje nowe połączenie mimo „aktywnego” starego – czekanie skrócone do 1,2 s") }
        if !ok && before >= 2 { dlog("źródło", "konto odrzuciło połączenie po skróconym czekaniu – wracam do 4 s") }
    }

    /// Każde pytanie API konta ma własny limit czasu 1,5 s: przy chwilowej awarii sieci zapytanie potrafiło wisieć 25 s
    /// (zmierzone w raporcie: kanał czekał 25,2 s na „zwolnienie połączenia”). Całe czekanie trwa najwyżej ok. 4 s.
    func waitFree(_ acct: String, check: @escaping () async -> Int?) async -> (waited: Double, how: String, timedOut: Bool) {
        let t0 = Date()
        let cap = maxWait(acct)
        while Date().timeIntervalSince(t0) < cap {
            let left = cap - Date().timeIntervalSince(t0)
            let r = await ConnGate.within(min(1.5, max(0.3, left)), check)
            if r.done, let a = r.value {
                if a < limit(acct) { return (Date().timeIntervalSince(t0), "aktywne połączenia: \(a)", false) }
            } else if sinceClose(acct) > 1.5 {
                return (Date().timeIntervalSince(t0), r.done ? "brak odpowiedzi API konta – minęło 1,5 s" : "API konta nie odpowiedziało w 1,5 s – minęło 1,5 s od zamknięcia", true)
            }
            if Date().timeIntervalSince(t0) + 0.35 >= cap { break }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        return (Date().timeIntervalSince(t0), "limit czasu \(cap.s1) s", true)
    }

    /// Wynik pytania albo nic po `secs` sekundach (pytanie jest wtedy przerywane, nie czekamy na nie).
    static func within(_ secs: Double, _ check: @escaping () async -> Int?) async -> (done: Bool, value: Int?) {
        let once = OnceFlag()
        return await withCheckedContinuation { (k: CheckedContinuation<(done: Bool, value: Int?), Never>) in
            let t = Task { let v = await check(); if once.claim() { k.resume(returning: (true, v)) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + secs) { if once.claim() { t.cancel(); k.resume(returning: (false, nil)) } }
        }
    }
}

// MARK: - Zmiany sieci

/// Obserwacja łącza (NWPathMonitor): zapis w dzienniku i natychmiastowa reakcja źródła kanału po powrocie/zmianie sieci.
final class NetWatch {
    static let shared = NetWatch()
    private let mon = NWPathMonitor()
    private let q = DispatchQueue(label: "wujatv.net", qos: .userInitiated)
    private var last: (ok: Bool, ifs: String)?
    private var started = false
    /// wywoływane na głównym wątku po powrocie lub zmianie łącza
    var onChange: (() -> Void)?

    func start() {
        guard !started else { return }
        started = true
        mon.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let ok = path.status == .satisfied
            let ifs = path.availableInterfaces.map { $0.name }.joined(separator: ",")
            let prev = self.last
            self.last = (ok, ifs)
            guard let p = prev else { return }                 // pierwszy odczyt zaraz po starcie – nic się nie zmieniło
            if p.ok == ok && p.ifs == ifs { return }
            dlog("sieć", ok ? "łącze dostępne (\(ifs.isEmpty ? "?" : ifs))" + (p.ok ? " – zmiana interfejsu" : " – powrót po przerwie") : "brak łącza")
            if ok { DispatchQueue.main.async { self.onChange?() } }
        }
        mon.start(queue: q)
    }
}
