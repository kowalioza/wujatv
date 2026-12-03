import Foundation

/// Gorąca rezerwa – etap 1: „tryb cienia”.
/// Gdy kanał ma odpowiednik na innym koncie, aplikacja podczas oglądania trzyma z nim drugie połączenie i mierzy, czy
/// tamto źródło nadąża z obrazem. Niczego nie przełącza i niczego nie pokazuje – zapisuje tylko, w których chwilach
/// rezerwa przejęłaby obraz (główne źródło nie nadążało, a rezerwa tak). Na tej podstawie zdecydujemy o etapie 2:
/// przełączaniu na rezerwę bez zatrzymania obrazu.
/// Rezerwa zawsze używa INNEGO konta niż grające źródło, więc nie zabiera mu połączenia.
final class Standby: NSObject, URLSessionDataDelegate {
    static let shared = Standby()
    private let q = DispatchQueue(label: "rezerwa", qos: .utility)
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var demux = ProbeDemux()
    private var url: URL?
    private var acct = "", name = ""
    private var token = 0
    private var fails = 0
    private var gotData = false
    private var winPts: Int64 = -1
    private var winAt = Date()
    // podsumowanie do raportu
    private let lock = NSLock()
    private var sName = "", sWindows = 0, sLow = 0, sCover = 0, sNot = 0, sNoData = 0

    var report: String {
        lock.lock(); defer { lock.unlock() }
        guard !sName.isEmpty else { return "" }
        return "Rezerwa w tle (tryb pomiaru) „\(sName)”: okien \(sWindows), z napływem poniżej 90%: \(sLow), bez danych: \(sNoData); "
            + "chwile, gdy główne źródło nie nadążało: rezerwa przejęłaby obraz \(sCover) razy, sama nie nadążała \(sNot) razy\n"
    }

    func start(url: URL, name: String, acct: String) {
        q.async {
            self.closeNow()
            self.token += 1
            self.url = url; self.name = name; self.acct = acct; self.fails = 0
            self.lock.lock(); self.sName = name; self.sWindows = 0; self.sLow = 0; self.sCover = 0; self.sNot = 0; self.sNoData = 0; self.lock.unlock()
            dlog("rezerwa", "łączę w tle z „\(name)” (pomiar, bez wpływu na obraz)")
            self.connect()
        }
    }

    func stop() {
        q.async {
            guard self.url != nil else { return }
            self.token += 1
            self.closeNow()
            self.url = nil
        }
    }

    private func closeNow() {
        if task != nil { ConnGate.shared.closed(acct) }
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
    }

    private func connect() {
        guard let u = url else { return }
        demux = ProbeDemux(); gotData = false; winPts = -1; winAt = Date()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        let oq = OperationQueue(); oq.maxConcurrentOperationCount = 1; oq.underlyingQueue = q
        let s = URLSession(configuration: c, delegate: self, delegateQueue: oq)
        session = s
        task = s.dataTask(with: u)
        task?.resume()
    }

    private func failed(_ why: String) {
        closeNow()
        fails += 1
        guard fails < 4 else { dlog("rezerwa", "„\(name)”: \(why) – rezygnuję z rezerwy na tym kanale"); url = nil; return }
        dlog("rezerwa", "„\(name)”: \(why) – ponowię za 30 s")
        let t = token
        q.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self = self, self.token == t, self.url != nil, self.task == nil else { return }
            self.connect()
        }
    }

    /// Wołane co 15 s razem z miernikiem głównego źródła: napływ rezerwy w tym samym oknie i wpis do dziennika.
    func window(mainPct: Int) {
        q.async {
            guard self.url != nil else { return }
            let now = Date(), wall = now.timeIntervalSince(self.winAt)
            var pct: Int?
            if self.gotData, self.winPts >= 0, self.demux.lastPts >= 0, wall > 5 {
                let m = ptsSeconds(self.demux.lastPts, self.winPts)
                if m >= 0, m < 120 { pct = Int((m / wall * 100).rounded()) }
            }
            let first = self.winPts < 0
            self.winPts = self.demux.lastPts; self.winAt = now
            if first && pct == nil && self.task != nil { return }   // pierwsze okno po połączeniu – jeszcze nic do porównania
            self.lock.lock()
            var line: String
            if let p = pct {
                self.sWindows += 1; if p < 90 { self.sLow += 1 }
                line = "„\(self.name)”: napływ \(p)% (główne źródło \(mainPct)%)"
                if mainPct < 85 {
                    if p >= 95 { self.sCover += 1; line += " – REZERWA PRZEJĘŁABY OBRAZ" } else { self.sNot += 1; line += " – rezerwa też nie nadąża" }
                }
            } else {
                self.sNoData += 1
                line = "„\(self.name)”: brak danych w tym oknie (główne źródło \(mainPct)%)"
                if mainPct < 85 { self.sNot += 1 }
            }
            self.lock.unlock()
            // spokojne okna zapisujemy co czwarte, żeby nie zaśmiecać dziennika; odchylenia – zawsze
            if mainPct < 90 || (pct ?? 0) < 90 || self.sWindows % 4 == 1 { dlog("rezerwa", line) }
        }
    }

    // MARK: URLSession
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard session === self.session else { completionHandler(.cancel); return }
        if let h = response as? HTTPURLResponse, h.statusCode != 200 {
            completionHandler(.cancel)
            failed("serwer odpowiedział HTTP \(h.statusCode)")
            return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === self.session else { return }
        if !gotData { gotData = true; fails = 0; dlog("rezerwa", "„\(name)”: połączono, odbieram obraz w tle") }
        demux.feed(data)
    }
    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session, task != nil else { return }
        failed("połączenie zakończone")
    }
}
