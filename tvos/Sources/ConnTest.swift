import SwiftUI

/// Jedno próbne połączenie z kanałem: liczy odebrane dane i klatki obrazu.
final class TestConn: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private let demux: ProbeDemux = { let d = ProbeDemux(); d.collectKeys = false; return d }()
    private var session: URLSession?
    private var bytes = 0, status = 0, ended = false, lastAt = Date.distantPast
    private let q: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()

    func open(_ url: URL) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        cfg.timeoutIntervalForRequest = 20
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
        session = s
        s.dataTask(with: url).resume()
    }
    func close() { session?.invalidateAndCancel(); session = nil }
    /// (bajty, klatki obrazu, kod HTTP, czy połączenie się zakończyło, ile sekund temu przyszły ostatnie dane)
    var state: (bytes: Int, frames: Int, status: Int, ended: Bool, idle: Double) {
        lock.lock(); defer { lock.unlock() }
        return (bytes, demux.frames, status, ended, Date().timeIntervalSince(lastAt))
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock(); status = code; lock.unlock()
        completionHandler(code == 200 ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); bytes += data.count; lastAt = Date(); demux.feed(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); ended = true; lock.unlock()
    }
}

/// Test liczby jednoczesnych połączeń: czy konto faktycznie pozwala oglądać dwa kanały naraz.
/// Serwer dostawcy deklaruje limit przy logowaniu, ale nie wiadomo, czy go egzekwuje – tu sprawdzamy to wprost:
/// dwa połączenia naraz do dwóch różnych kanałów (wcześniej sprawdzonych pojedynczo) i obserwacja przez 12 s.
@MainActor
final class ConnLimitTest: ObservableObject {
    static let shared = ConnLimitTest()
    @Published private(set) var running = false
    @Published private(set) var lines: [String] = []

    private func say(_ s: String) { lines.append(s); dlog("test połączeń", s) }
    private func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    /// Czy kanał daje obraz (do 6 s czekania)? Połączenie jest zamykane.
    private func works(_ url: URL) async -> Bool {
        let c = TestConn(); c.open(url)
        defer { c.close() }
        for _ in 0..<24 {
            await pause(0.25)
            let s = c.state
            if s.frames >= 15 { return true }
            if s.ended || (s.status != 0 && s.status != 200) { return false }
        }
        return false
    }

    func run() {
        guard !running, PlayerModel.shared.kind == .none else { return }
        running = true; lines = []
        LiveThumbs.shared.cancel(); SourceProbe.shared.cancel()
        Task {
            for p in Store.shared.profiles {
                if PlayerModel.shared.kind != .none { say("Przerwano – włączono odtwarzanie."); break }
                await test(p)
            }
            say("Koniec testu.")
            running = false
        }
    }

    private func test(_ p: Profile) async {
        let api = Xtream(p: p)
        let info = try? await api.login()
        let declared = info.flatMap { Int("\($0["max_connections"] ?? "")") }
        say("Konto „\(p.name)”: serwer deklaruje limit \(declared.map { "\($0)" } ?? "nieznany").")
        guard let all = try? await api.liveStreams(), all.count >= 2 else { say("  Nie udało się wczytać listy kanałów – pomijam."); return }
        // dwa działające kanały, sprawdzone pojedynczo (kandydaci rozłożeni po liście, najwyżej 10 prób)
        var ok: [Channel] = []
        let step = max(1, all.count / 10)
        var i = step / 2, tries = 0
        while ok.count < 2, tries < 10, i < all.count {
            let c = all[i]; i += step; tries += 1
            if await works(api.liveURL(c.id)) { ok.append(c) }
            ConnGate.shared.closed(p.id)
            await pause(3)   // dostawca potrzebuje chwili na zwolnienie połączenia
        }
        guard ok.count == 2 else { say("  Nie znalazłem dwóch działających kanałów (prób: \(tries)) – testu nie da się wykonać."); return }
        await pause(4)
        let a = TestConn(), b = TestConn()
        defer { a.close(); b.close(); ConnGate.shared.closed(p.id) }
        a.open(api.liveURL(ok[0].id))
        var aUp = false
        for _ in 0..<32 { await pause(0.25); if a.state.frames >= 15 { aUp = true; break } }
        guard aUp else { say("  Pierwsze połączenie nie ruszyło – test nierozstrzygnięty."); return }
        b.open(api.liveURL(ok[1].id))
        // 12 s obserwacji obu połączeń naraz
        var bUp = false
        for _ in 0..<48 { await pause(0.25); if b.state.frames >= 15 { bUp = true } }
        let sa = a.state, sb = b.state
        let aAlive = !sa.ended && sa.idle < 4
        if bUp && aAlive && !sb.ended && sb.idle < 4 {
            say("  WYNIK: dwa połączenia naraz działały przez 12 s – konto pozwala na co najmniej 2 jednoczesne połączenia.")
            ConnGate.shared.setTested(p.id, 2)
        } else {
            var why: [String] = []
            if !bUp { why.append("drugie połączenie nie dało obrazu" + (sb.status != 0 && sb.status != 200 ? " (HTTP \(sb.status))" : sb.ended ? " (serwer je zakończył)" : "")) }
            else if sb.ended || sb.idle >= 4 { why.append("drugie połączenie zostało przerwane") }
            if !aAlive { why.append("pierwsze połączenie zostało przerwane po otwarciu drugiego") }
            say("  WYNIK: limit jednego połączenia jest egzekwowany – " + why.joined(separator: "; ") + ".")
            ConnGate.shared.setTested(p.id, 1)
        }
    }
}
