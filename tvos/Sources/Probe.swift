import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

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
    /// kierunek zegara: 1 – liczy w górę, -1 – w dół
    var dir = 1
    var note = ""
    /// rozpoznane napisy (do dziennika, gdy zegara nie znaleziono)
    var seen = ""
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

    /// Ile źródeł wydarzenia sprawdzamy – tyle samo, ile pokazuje lista wyboru źródła.
    /// (Wcześniej porównanie kończyło się na 12, choć lista pokazywała do 24.)
    static let maxSources = 24

    func compare(_ e: LiveEvent) {
        cancel()
        guard PlayerModel.shared.kind == .none else { return }
        LiveThumbs.shared.cancel()
        let cur = Store.shared.currentId ?? "-"
        // źródła na przemian z różnych kont – kolejne pomiary nie czekają wtedy na zwolnienie połączenia u tego samego dostawcy
        var byAcct: [String: [Channel]] = [:]
        var order: [String] = []
        let limit = min(SourceProbe.maxSources, e.channels.count)
        for c in e.channels.prefix(limit) {
            let a = e.owners[EventsModel.ckey(c)] ?? cur
            if byAcct[a] == nil { order.append(a) }
            byAcct[a, default: []].append(c)
        }
        var list: [(Channel, String)] = []
        var i = 0
        while list.count < limit {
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
                    PlayerModel.markFailed("\(acct):\(c.id)")
                    dlog("porównanie", "„\(c.name)”: brak obrazu")
                    continue
                }
                let r: ProbeResult = await Task.detached(priority: .userInitiated) { SourceProbe.analyse(raw, started: started, mode: mode) }.value
                self.results[k] = r
                dlog("porównanie", "„\(c.name)”: \(r.quality)" + (r.lag != nil ? ", zegar gry odczytany\(r.verified ? " (potwierdzony ruchem, liczy \(r.dir > 0 ? "w górę" : "w dół"))" : " z jednej klatki")" : ", \(r.note)\(r.seen.isEmpty ? "" : " – rozpoznane napisy: \(r.seen)")") + (raw.settled ? "" : " [pomiar przerwany limitem czasu]"))
            }
            // przerwane: stan wyczyścił już cancel() (mogło też ruszyć następne porównanie)
            guard let self = self, !Task.isCancelled else { return }
            // Kontrola dla zegarów zatrzymywanych (koszykówka, hokej, futbol amerykański): pierwsze zmierzone źródło mierzymy
            // jeszcze raz. Jeśli wynik różni się o ponad 2 s, zegar gry stał w trakcie porównania i różnic między źródłami
            // nie da się wtedy ustalić – odrzucamy opóźnienia (jakość zostaje).
            let measured = list.filter { self.results[SourceProbe.key(e, $0.0)]?.lag != nil }
            let stopClock = mode != .football || measured.contains { self.results[SourceProbe.key(e, $0.0)]?.dir == -1 }
            if stopClock, measured.count >= 2, let (c, acct) = measured.first, PlayerModel.shared.kind == .none,
               let p = Store.shared.profiles.first(where: { $0.id == acct }), let before = self.results[SourceProbe.key(e, c)]?.lag {
                self.progress = "kontrola zegara"
                let api = Xtream(p: p)
                if ConnGate.shared.needsWait(acct) {
                    _ = await ConnGate.shared.waitFree(acct, check: { (try? await api.login()).flatMap { Int("\($0["active_cons"] ?? "")") } })
                }
                let raw = await ProbeRun().run(api.liveURL(c.id))
                ConnGate.shared.closed(acct)
                if Task.isCancelled { return }
                var after: Double?
                if let raw = raw { after = await Task.detached(priority: .userInitiated) { SourceProbe.analyse(raw, started: started, mode: mode) }.value.lag }
                if let a = after, abs(a - before) <= 2 {
                    dlog("porównanie", "kontrola zegara: pierwsze źródło zmierzone ponownie, różnica \((a - before).s1) s – zegar szedł przez całe porównanie")
                } else {
                    dlog("porównanie", "kontrola zegara: \(after.map { "różnica \(($0 - before).s1) s" } ?? "zegara nie udało się odczytać ponownie") – zegar gry stał w trakcie porównania, opóźnienia odrzucone")
                    for (c2, _) in measured {
                        let k = SourceProbe.key(e, c2)
                        self.results[k]?.lag = nil
                        self.results[k]?.note = "zegar gry stał w trakcie porównania – powtórz"
                    }
                }
            }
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

    /// Rodzaj zegara gry w dyscyplinie:
    ///  • football – liczy w górę bez zatrzymań (piłka nożna, ręczna, rugby): wystarczy odczyt z jednego źródła na raz;
    ///  • stop – liczy w dół i jest zatrzymywany (koszykówka, hokej, futbol amerykański): odczyt musi być potwierdzony ruchem,
    ///    a po zmierzeniu wszystkich źródeł pierwsze mierzymy jeszcze raz – jeśli zegar w międzyczasie stał, wynik odrzucamy;
    ///  • other – nie wiadomo: traktujemy ostrożnie, jak „stop”.
    enum ClockMode { case football, stop, other }
    nonisolated static func clockMode(_ badge: String) -> ClockMode {
        let b = SportFixtures.norm(badge)
        if ["nba", "nhl", "nfl", "euroliga", "koszykowka", "hokej", "futbol amerykanski"].contains(where: { b.contains($0) }) { return .stop }
        if ["pilka nozna", "pilka reczna", "rugby", "liga", "league", "serie a", "ligue", "ekstraklasa", "puchar", "copa", "mistrz"].contains(where: { b.contains($0) }) { return .football }
        return .other
    }

    /// Dekodowanie klatek kluczowych i odczyt zegara (poza głównym wątkiem).
    nonisolated static func analyse(_ raw: ProbeRun.Raw, started: Date, mode: ClockMode) -> ProbeResult {
        var r = ProbeResult(state: .done)
        r.fps = [24, 25, 30, 50, 60].min { abs(Double($0) - raw.fps) < abs(Double($1) - raw.fps) } ?? Int(raw.fps.rounded())
        r.mbps = raw.mbps
        guard let newest = raw.keys.last else { r.note = "brak klatki kluczowej"; return r }
        // do czterech klatek: najnowsza, najstarsza (co najmniej 0,9 s wcześniej) i dwie pośrednie
        var pick = [newest]
        if let o = raw.keys.first(where: { ptsSeconds(newest.pts, $0.pts) >= 0.9 }) { pick.append(o) }
        for i in [raw.keys.count / 2, raw.keys.count / 2 - 1] where i > 0 && i < raw.keys.count && pick.count < 4 {
            let m = raw.keys[i]; if !pick.contains(where: { $0.pts == m.pts }) { pick.append(m) }
        }
        var readings: [ClockReader.Reading] = []
        var seen: [String] = []
        for k in pick {
            var size = CGSize.zero
            guard let img = LiveThumbs.decode(hevc: k.hevc, nals: k.nals, maxWidth: 1920, original: &size) else { continue }
            if size.height > 0 { r.height = Int(size.height) }
            let s = ClockReader.scan(img)
            FrameDump.shared.add(img, note: s.cands.isEmpty ? "bez zegara" : "zegar")
            readings.append(ClockReader.Reading(pts: k.pts, cands: s.cands))
            if seen.count < 14 { seen.append(contentsOf: s.seen) }
        }
        guard r.height > 0 else { r.note = "nie udało się zdekodować obrazu"; return r }
        func lag(_ secs: Int, _ pts: Int64, _ dir: Int) -> Double {
            // godzina urządzenia, o której ta klatka była najświeższym obrazem źródła, minus zegar gry (dla zegara liczącego w dół: plus)
            raw.edge + Double(pts) / 90000 - Double(dir * secs)
        }
        switch ClockReader.track(readings) {
        case .running(let secs, let pts, let dir, _):
            r.verified = true; r.dir = dir; r.lag = lag(secs, pts, dir)
        case .stopped:
            r.note = "zegar gry stoi (przerwa) – powtórz w trakcie gry"
        case .single(let secs, let pts, let top):
            // jedna klatka: tylko w dyscyplinach z zegarem bez zatrzymań; zapis u góry ekranu przyjmujemy zawsze (godzina
            // z terminarza bywa początkiem studia, nie meczu), w innym miejscu – gdy pasuje do czasu od rozpoczęcia
            if mode == .football, top || (ClockReader.expectedRange(sinceStart: Date().timeIntervalSince(started))?.contains(secs) ?? true) { r.lag = lag(secs, pts, 1) }
            else { r.note = "zegar odczytany z jednej klatki – niepewny" }
        case .none:
            r.note = "nie widać zegara gry (na ekranie studio, wywiad lub powtórka?)"
            r.seen = seen.prefix(14).map { String($0.prefix(18)) }.joined(separator: " | ")
        }
        return r
    }
}

/// Wybór źródła wydarzenia z porównaniem jakości i opóźnienia.
#if os(tvOS)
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
                    Text(busy ? "Każde źródło włącza się na kilka sekund – w tym czasie odczytuję zegar meczu z obrazu." : "Źródeł: \(e.channels.count). Porównanie trwa ok. \(max(1, min(SourceProbe.maxSources, e.channels.count)) * 6) s; opóźnienie mierzę z zegara gry na ekranie – porównuj w trakcie gry, nie w przerwie.")
                        .font(.system(size: 20)).foregroundStyle(W.textSecondary).lineLimit(2)
                }
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(list.prefix(SourceProbe.maxSources).enumerated()), id: \.offset) { i, ch in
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
#endif

/// Krótkie sprawdzenie zapasowego źródła w chwili, gdy główne przestało wysyłać obraz: łączymy się na kilka sekund
/// i patrzymy, czy przychodzą klatki. Dopiero sprawdzone źródło przejmuje oglądanie.
final class AltCheck: NSObject, URLSessionDataDelegate {
    private let demux = ProbeDemux()
    private var session: URLSession?
    private var done: ((Bool) -> Void)?
    private var finished = false
    private let q: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated; return q }()

    /// `done` jest wołane raz, na głównym wątku: true – źródło daje obraz.
    func start(_ url: URL, done: @escaping (Bool) -> Void) {
        q.addOperation {
            self.done = done
            self.demux.collectKeys = false
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
            cfg.timeoutIntervalForRequest = 6
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: self.q)
            self.session = s
            s.dataTask(with: url).resume()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { [weak self] in self?.q.addOperation { self?.finish(false) } }
    }
    func cancel() { q.addOperation { self.done = nil; self.finish(false) } }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel(); session = nil
        let d = done; done = nil
        if let d = d { DispatchQueue.main.async { d(ok) } }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let h = response as? HTTPURLResponse, h.statusCode != 200 { completionHandler(.cancel); finish(false); return }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        demux.feed(data)
        if demux.frames >= 15 { finish(true) }   // przyszło kilkanaście klatek obrazu – źródło żyje
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish(false) }
}

/// Ostatnie klatki, z których porównanie źródeł czytało zegar – do podejrzenia przez stronę diagnostyczną (/klatka0.jpg … /klatka5.jpg).
final class FrameDump {
    static let shared = FrameDump()
    private let lock = NSLock()
    private var frames: [Data] = []
    func add(_ img: CGImage, note: String) {
        guard let d = UIImage(cgImage: img).jpegData(compressionQuality: 0.9) else { return }
        lock.lock(); frames.insert(d, at: 0); if frames.count > 6 { frames.removeLast() }; lock.unlock()
    }
    func get(_ n: Int) -> Data? { lock.lock(); defer { lock.unlock() }; return n < frames.count ? frames[n] : nil }
}
