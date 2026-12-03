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
    private var sSame = 0, sDiff = 0, sOffsets: [Double] = [], sSamePts = 0
    private var hashSeen = 0

    var report: String {
        lock.lock(); defer { lock.unlock() }
        guard !sName.isEmpty else { return "" }
        return "Rezerwa w tle (tryb pomiaru) „\(sName)”: okien \(sWindows), z napływem poniżej 90%: \(sLow), bez danych: \(sNoData); "
            + "chwile, gdy główne źródło nie nadążało: rezerwa przejęłaby obraz \(sCover) razy, sama nie nadążała \(sNot) razy\n"
            + "  porównanie klatek: ten sam strumień w \(sSame) oknach, inne kodowanie w \(sDiff)"
            + (sOffsets.isEmpty ? "" : "; rezerwa względem głównego: mediana \(off(sOffsets.sorted()[sOffsets.count / 2])), zakres od \(off(sOffsets.min() ?? 0)) do \(off(sOffsets.max() ?? 0)); te same czasy obrazu w \(sSamePts) oknach")
            + "\n"
    }

    private func off(_ d: Double) -> String { d >= 0 ? "\(d.s1) s później" : "\((-d).s1) s wcześniej" }

    func start(url: URL, name: String, acct: String) {
        q.async {
            self.closeNow()
            self.token += 1
            self.url = url; self.name = name; self.acct = acct; self.fails = 0
            self.lock.lock(); self.sName = name; self.sWindows = 0; self.sLow = 0; self.sCover = 0; self.sNot = 0; self.sNoData = 0; self.sSame = 0; self.sDiff = 0; self.sOffsets = []; self.sSamePts = 0; self.lock.unlock()
            FrameTap.shared.set(active: true)
            dlog("rezerwa", "łączę w tle z „\(name)” (pomiar, bez wpływu na obraz)")
            self.connect()
        }
    }

    func stop() {
        q.async {
            FrameTap.shared.set(active: false)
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
        demux = ProbeDemux(); demux.collectKeys = false; demux.hashing = true; hashSeen = 0
        gotData = false; winPts = -1; winAt = Date()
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
        guard fails < 4 else { dlog("rezerwa", "„\(name)”: \(why) – rezygnuję z rezerwy na tym kanale"); url = nil; FrameTap.shared.set(active: false); return }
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
            // klatki rezerwy z tego okna porównane z ostatnimi ok. 50 s klatek głównego źródła
            let fresh = min(self.demux.hashTotal - self.hashSeen, self.demux.hashes.count)
            self.hashSeen = self.demux.hashTotal
            var cmp = ""
            var match: (share: Double, offset: Double?, samePts: Bool)?
            if fresh >= 60 {
                let m = matchFrames(FrameTap.shared.snapshot(), Array(self.demux.hashes.suffix(fresh)))
                match = m
                if let o = m.offset, m.share >= 0.5 { cmp = " · TEN SAM STRUMIEŃ (zgodnych klatek \(Int(m.share * 100))%), rezerwa \(self.off(o))\(m.samePts ? ", te same czasy obrazu" : "")" }
                else { cmp = " · inne kodowanie (zgodnych klatek \(Int(m.share * 100))%)" }
            }
            if first && pct == nil && self.task != nil { return }   // pierwsze okno po połączeniu – jeszcze nic do porównania
            self.lock.lock()
            var line: String
            if let p = pct {
                self.sWindows += 1; if p < 90 { self.sLow += 1 }
                line = "„\(self.name)”: napływ \(p)% (główne źródło \(mainPct)%)" + cmp
                if let m = match {
                    if let o = m.offset, m.share >= 0.5 { self.sSame += 1; self.sOffsets.append(o); if m.samePts { self.sSamePts += 1 }; if self.sOffsets.count > 400 { self.sOffsets.removeFirst(100) } }
                    else { self.sDiff += 1 }
                }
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
