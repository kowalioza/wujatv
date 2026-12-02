import SwiftUI

/// Jedno krótkie połączenie ze źródłem: czytamy transmisję, aż dojdziemy do najświeższego obrazu (zwykle 3–6 s).
final class ProbeRun: NSObject, URLSessionDataDelegate {
    struct Raw { let keys: [ProbeDemux.Key]; let edge: Double; let fps: Double; let mbps: Double; let settled: Bool }
    private let demux = ProbeDemux()
    private var est = EdgeEstimator()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var cont: CheckedContinuation<Raw?, Never>?
    private let q: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated; return q }()
    private var done = false
    private var lastSample = 0.0

    func run(_ url: URL) async -> Raw? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Raw?, Never>) in
                q.addOperation {
                    if self.done { c.resume(returning: nil); return }   // przerwane, zanim się zaczęło
                    self.cont = c
                    let cfg = URLSessionConfiguration.ephemeral
                    cfg.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
                    cfg.timeoutIntervalForRequest = 6
                    let s = URLSession(configuration: cfg, delegate: self, delegateQueue: self.q)
                    self.session = s
                    self.task = s.dataTask(with: url)
                    self.task?.resume()
                }
                // górna granica czasu jednego pomiaru
                DispatchQueue.global().asyncAfter(deadline: .now() + 11) { [weak self] in self?.q.addOperation { self?.finish(ok: true) } }
            }
        } onCancel: {
            q.addOperation { self.finish(ok: false) }
        }
    }

    private func finish(ok: Bool) {
        guard !done else { return }
        done = true
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
        var out: Raw?
        if ok, demux.lastPts >= 0, demux.firstPts >= 0, !demux.keys.isEmpty, est.known {
            let span = max(0.5, ptsSeconds(demux.lastPts, demux.firstPts))
            out = Raw(keys: demux.keys, edge: est.best, fps: Double(max(0, demux.frames - 1)) / span, mbps: Double(demux.bytes) * 8 / span / 1_000_000,
                      settled: est.settled(at: Date().timeIntervalSince1970))
        }
        let c = cont; cont = nil
        c?.resume(returning: out)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let h = response as? HTTPURLResponse, h.statusCode != 200 { completionHandler(.cancel); finish(ok: false); return }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !done else { return }
        demux.feed(data)
        let now = Date().timeIntervalSince1970
        if demux.lastPts >= 0, now - lastSample >= 0.1 {
            lastSample = now
            est.add(wall: now, pts: demux.lastPts)
            if est.settled(at: now), !demux.keys.isEmpty { finish(ok: true); return }
        }
        if demux.bytes > 90_000_000 { finish(ok: true) }
    }
    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) { finish(ok: true) }
}

/// Wynik pomiaru jednego źródła.
struct ProbeResult {
    enum State { case waiting, running, done, failed }
    var state = State.waiting
    var height = 0, fps = 0
    var mbps = 0.0
    /// „godzina urządzenia − zegar meczu” (s); mniejsza = bliżej nadawania. nil – zegara nie udało się odczytać.
    var lag: Double?
    var verified = false
    var note = ""
    var quality: String {
        guard height > 0 else { return "" }
        let res = height >= 2000 ? "4K" : height >= 1000 ? "1080p" : height >= 700 ? "720p" : "\(height)p"
        return "\(res) · \(fps) kl/s · \(String(format: "%.1f", mbps)) Mb/s"
    }
}

/// Porównanie źródeł jednego wydarzenia: jakość (rozdzielczość, liczba klatek, przepływność) i opóźnienie (zegar meczu).
/// Działa tylko, gdy nic nie gra – każdy pomiar zajmuje na kilka sekund połączenie z dostawcą.
@MainActor
final class SourceProbe: ObservableObject {
    static let shared = SourceProbe()
    @Published private(set) var results: [String: ProbeResult] = [:]
    @Published private(set) var runningFor: String?
    @Published private(set) var progress = ""
    private var task: Task<Void, Never>?

    static func key(_ e: LiveEvent, _ c: Channel) -> String { e.id + "|" + EventsModel.ckey(c) }
    func result(_ e: LiveEvent, _ c: Channel) -> ProbeResult? { results[SourceProbe.key(e, c)] }

    func cancel() {
        task?.cancel(); task = nil; runningFor = nil; progress = ""
        for (k, r) in results where r.state == .waiting || r.state == .running { results[k] = nil }
    }

    /// Odniesienie: najszybsze źródło z głównej grupy pomiarów (najpierw wśród źródeł potwierdzonych).
    private func reference(_ e: LiveEvent) -> Double? {
        let sure = e.channels.filter { !e.unsure.contains(EventsModel.ckey($0)) }.compactMap { result(e, $0)?.lag }
        return lagReference(sure) ?? lagReference(e.channels.compactMap { result(e, $0)?.lag })
    }
    /// Strata źródła do najszybszego (s); nil – brak pomiaru albo pomiar nie pasuje do pozostałych (inny mecz, błędny odczyt).
    private func behind(_ r: ProbeResult, _ ref: Double?) -> Double? {
        guard let l = r.lag, let ref = ref else { return nil }
        let d = l - ref
        return d >= -5 && d <= 150 ? max(0, d) : nil
    }

    /// Kolejność od najlepszego: strata do najszybszego źródła (s) + „kara” za gorszą jakość; potem źródła bez odczytanego
    /// zegara (według jakości), niezmierzone i na końcu te, które nie odpowiedziały.
    func sorted(_ e: LiveEvent) -> [Channel] {
        let ref = reference(e)
        func score(_ c: Channel) -> Double {
            guard let r = result(e, c) else { return 500 }
            switch r.state {
            case .failed: return 900
            case .waiting, .running: return 500
            case .done:
                let q = r.height > 0 ? qualityPenalty(height: r.height, fps: r.fps) : 30
                if let d = behind(r, ref) { return d + q }
                return 300 + q + (r.lag != nil ? 60 : 0)
            }
        }
        return e.channels.enumerated().map { ($0.offset, $0.element, score($0.element)) }
            .sorted { $0.2 != $1.2 ? $0.2 < $1.2 : $0.0 < $1.0 }.map { $0.1 }
    }

    /// Opis pod nazwą źródła.
    func describe(_ e: LiveEvent, _ c: Channel) -> String {
        guard let r = result(e, c) else { return "" }
        switch r.state {
        case .waiting: return "czeka na pomiar"
        case .running: return "sprawdzam…"
        case .failed: return r.note.isEmpty ? "źródło nie odpowiada" : r.note
        case .done:
            var parts = [r.quality]
            if let d = behind(r, reference(e)) {
                parts.append(d < 1.5 ? "najbliżej nadawania" : "+\(Int(d.rounded())) s za najszybszym")
                if !r.verified { parts.append("pomiar przybliżony") }
            } else if r.lag != nil { parts.append("zegar nie pasuje do pozostałych źródeł (inny mecz?)") }
            else if !r.note.isEmpty { parts.append(r.note) }
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    func compare(_ e: LiveEvent) {
        cancel()
        guard PlayerModel.shared.kind == .none else { return }
        LiveThumbs.shared.cancel()
        let cur = Store.shared.currentId ?? "-"
        // źródła na przemian z różnych kont – kolejne pomiary nie czekają wtedy na zwolnienie połączenia u tego samego dostawcy
        var byAcct: [String: [Channel]] = [:]
        var order: [String] = []
        for c in e.channels.prefix(12) {
            let a = e.owners[EventsModel.ckey(c)] ?? cur
            if byAcct[a] == nil { order.append(a) }
            byAcct[a, default: []].append(c)
        }
        var list: [(Channel, String)] = []
        var i = 0
        while list.count < min(12, e.channels.count) {
            var added = false
            for a in order { if let l = byAcct[a], i < l.count { list.append((l[i], a)); added = true } }
            if !added { break }
            i += 1
        }
        for (c, _) in list { results[SourceProbe.key(e, c)] = ProbeResult() }
        runningFor = e.id
        let started = e.start, mode = SourceProbe.clockMode(e.badge)
        task = Task { [weak self] in
            var n = 0
            for (c, acct) in list {
                guard let self = self, !Task.isCancelled, PlayerModel.shared.kind == .none else { break }
                n += 1
                self.progress = "sprawdzam \(n) z \(list.count)"
                let k = SourceProbe.key(e, c)
                guard let p = Store.shared.profiles.first(where: { $0.id == acct }) else { self.results[k]?.state = .failed; continue }
                self.results[k]?.state = .running
                let api = Xtream(p: p)
                if ConnGate.shared.needsWait(acct) {
                    _ = await ConnGate.shared.waitFree(acct, check: { (try? await api.login()).flatMap { Int("\($0["active_cons"] ?? "")") } })
                }
                if Task.isCancelled { break }
                let raw = await ProbeRun().run(api.liveURL(c.id))
                ConnGate.shared.closed(acct)
                if Task.isCancelled { break }
                guard let raw = raw else {
                    self.results[k] = ProbeResult(state: .failed, note: "źródło nie odpowiada")
                    dlog("porównanie", "„\(c.name)”: brak obrazu")
                    continue
                }
                let r: ProbeResult = await Task.detached(priority: .userInitiated) { SourceProbe.analyse(raw, started: started, mode: mode) }.value
                self.results[k] = r
                dlog("porównanie", "„\(c.name)”: \(r.quality)" + (r.lag != nil ? ", zegar meczu odczytany\(r.verified ? " (potwierdzony drugą klatką)" : "")" : ", \(r.note)") + (raw.settled ? "" : " [pomiar przerwany limitem czasu]"))
            }
            // przerwane: stan wyczyścił już cancel() (mogło też ruszyć następne porównanie)
            guard let self = self, !Task.isCancelled else { return }
            do {
                // kolejność od najlepszego źródła zostaje przy wydarzeniu (także po odświeżeniu listy)
                let best = self.sorted(e)
                EventsModel.shared.reorder(e.id, best)
                let ref = self.reference(e)
                let lags = e.channels.compactMap { c in self.result(e, c).flatMap { self.behind($0, ref) } }
                if let hi = lags.max() { dlog("porównanie", "„\(e.title)”: źródeł z odczytanym zegarem \(lags.count) z \(list.count), najwolniejsze \(Int(hi.rounded())) s za najszybszym; najlepsze: „\(best.first?.name ?? "-")”") }
                else { dlog("porównanie", "„\(e.title)”: w żadnym źródle nie udało się odczytać zegara meczu – kolejność według jakości") }
            }
            self.runningFor = nil; self.progress = ""
        }
    }

    /// Czy w tej dyscyplinie zegar na ekranie nadaje się do porównania (liczy w górę przez cały mecz)?
    enum ClockMode { case football, other, none }
    nonisolated static func clockMode(_ badge: String) -> ClockMode {
        let b = SportFixtures.norm(badge)
        // zegar liczony w dół i zatrzymywany – z jednej czy dwóch klatek nic pewnego nie wynika
        if ["nba", "nhl", "nfl", "euroliga", "koszykowka", "hokej", "futbol amerykanski"].contains(where: { b.contains($0) }) { return .none }
        if ["pilka nozna", "liga", "league", "serie a", "ligue", "ekstraklasa", "puchar", "copa", "mistrz"].contains(where: { b.contains($0) }) { return .football }
        return .other
    }

    /// Dekodowanie klatek kluczowych i odczyt zegara (poza głównym wątkiem).
    nonisolated static func analyse(_ raw: ProbeRun.Raw, started: Date, mode: ClockMode) -> ProbeResult {
        var r = ProbeResult(state: .done)
        r.fps = [24, 25, 30, 50, 60].min { abs(Double($0) - raw.fps) < abs(Double($1) - raw.fps) } ?? Int(raw.fps.rounded())
        r.mbps = raw.mbps
        guard !raw.keys.isEmpty else { r.note = "brak klatki kluczowej"; return r }
        let range = mode == .football ? ClockReader.expectedRange(sinceStart: Date().timeIntervalSince(started)) : nil
        func clock(_ k: ProbeDemux.Key) -> Int? {
            var size = CGSize.zero
            guard let img = LiveThumbs.decode(hevc: k.hevc, nals: k.nals, maxWidth: 1600, original: &size) else { return nil }
            if size.height > 0 { r.height = Int(size.height) }
            return mode == .none ? nil : ClockReader.read(img, expected: range).secs
        }
        // zegar bywa chwilowo zasłonięty (powtórka, plansza) – próbujemy do trzech ostatnich klatek kluczowych
        var found: (key: ProbeDemux.Key, secs: Int)?
        for k in raw.keys.reversed().prefix(mode == .none ? 1 : 3) {
            if let c = clock(k) { found = (k, c); break }
        }
        guard r.height > 0 else { r.note = "nie udało się zdekodować obrazu"; return r }
        guard let f = found else { r.note = mode == .none ? "" : "nie widać zegara meczu"; return r }
        // potwierdzenie drugą klatką: najstarsza z zapamiętanych, co najmniej 0,9 s wcześniej – zegar musi iść równo z obrazem
        if let o = raw.keys.first(where: { ptsSeconds(f.key.pts, $0.pts) >= 0.9 }), let co = clock(o) {
            let dp = ptsSeconds(f.key.pts, o.pts)
            if abs(Double(f.secs - co) - dp) <= 1.6 { r.verified = true }
            else if f.secs == co && dp >= 2 { r.note = "zegar meczu stoi (przerwa w grze?)"; return r }
            else { r.note = "zegar odczytany niepewnie"; return r }
        }
        // poza piłką nożną przyjmujemy tylko odczyt potwierdzony drugą klatką
        if mode != .football && !r.verified { r.note = "zegar odczytany niepewnie"; return r }
        // godzina urządzenia, o której ta klatka była najświeższym obrazem źródła, minus zegar meczu
        r.lag = raw.edge + Double(f.key.pts) / 90000 - Double(f.secs)
        return r
    }
}

/// Wybór źródła wydarzenia z porównaniem jakości i opóźnienia.
struct EventSourcesView: View {
    let event: LiveEvent
    let close: () -> Void
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var probe = SourceProbe.shared
    @FocusState private var focus: Int?
    init(event: LiveEvent, close: @escaping () -> Void) { self.event = event; self.close = close }

    var body: some View {
        let e = m.events.first { $0.id == event.id } ?? event
        let list = e.channels   // po porównaniu już w kolejności od najlepszego
        let busy = probe.runningFor == e.id
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                Text(e.badge.uppercased()).font(.system(size: 20, weight: .heavy)).tracking(1.5).foregroundStyle(W.accentRuby)
                Text(e.title).font(.system(size: 40, weight: .heavy)).lineLimit(1)
                HStack(spacing: 18) {
                    Button { if busy { probe.cancel() } else { probe.compare(e) } } label: {
                        Label(busy ? "Przerwij porównywanie (\(probe.progress))" : "Porównaj jakość i opóźnienie źródeł", systemImage: busy ? "stop.fill" : "speedometer")
                    }
                    .buttonStyle(PillStyle()).focused($focus, equals: -1)
                    Text(busy ? "Każde źródło włącza się na kilka sekund – w tym czasie odczytuję zegar meczu z obrazu." : "Źródeł: \(e.channels.count). Porównanie trwa ok. \(max(1, min(12, e.channels.count)) * 6) s; opóźnienie mierzę z zegara meczu na ekranie (piłka nożna, w trakcie gry).")
                        .font(.system(size: 20)).foregroundStyle(W.textSecondary).lineLimit(2)
                }
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(list.prefix(24).enumerated()), id: \.offset) { i, ch in
                            Button { probe.cancel(); close(); m.play(e, ch) } label: {
                                HStack(spacing: 18) {
                                    Text("\(i + 1)").font(.system(size: 24, weight: .heavy)).monospacedDigit().frame(width: 44)
                                    Logo(url: ch.icon, name: ch.name, radius: 6).frame(width: 84, height: 50)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(m.label(e, ch)).font(.system(size: 25, weight: .bold)).lineLimit(1)
                                        let d = probe.describe(e, ch)
                                        if !d.isEmpty { Text(d).font(.system(size: 19)).foregroundStyle(.secondary).lineLimit(1) }
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(CardStyle(radius: 14, padH: 20, padV: 12, scale: 1.0))
                            .focused($focus, equals: i)
                        }
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                }
            }
            .padding(.horizontal, 180).padding(.top, 70).padding(.bottom, 50)
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focus = 0 } }
        .onExitCommand { probe.cancel(); close() }
        .onDisappear { if probe.runningFor == event.id { probe.cancel() } }
    }
}
