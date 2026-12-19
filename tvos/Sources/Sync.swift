import Foundation
import Combine

/// To, co ma być jednakowe na wszystkich urządzeniach: konta, ulubione, przypięcia, edycja list (ukryte, nazwy, kolejność),
/// klucze serwisów i ustawienia Centrum wydarzeń. Ustawienia odtwarzania (opóźnienie, odtwarzacz) zostają osobne dla urządzenia.
struct SyncDTO: Codable {
    var stamp: Double
    var profiles: [Profile]
    var favs: [String: [String]]
    var pins: [String: [String]]
    var edits: [String: ListEdit]
    var osKey: String
    var osUser: String
    var osPass: String
    var omdbKey: String
    var evKeywords: [String]
    var evCats: [String: [String]]
    var evNoRepeats: Bool
}

extension AppSettings {
    /// część ustawień objęta synchronizacją – zmiana pozostałych nie wysyła niczego na drugie urządzenie
    var syncPart: String { [osKey, osUser, osPass, omdbKey, evKeywords.joined(separator: "\u{1}"), evCats.keys.sorted().map { "\($0)=\(evCats[$0]!.joined(separator: ","))" }.joined(separator: ";"), evNoRepeats ? "1" : "0"].joined(separator: "\u{2}") }
}

/// Synchronizacja między Apple TV a komputerem w sieci domowej (bez żadnego serwera w internecie).
/// Urządzenia łączy się raz: na jednym wpisuje się adres i kod drugiego. Potem każda zmiana jest wysyłana po kilku sekundach,
/// a przy starcie i co półtorej minuty urządzenia porównują się – wygrywa nowsza zmiana (całość, nie pojedyncze pozycje).
final class Sync: ObservableObject {
    static let shared = Sync()
    private let ud = UserDefaults.standard
    @Published private(set) var status = ""
    @Published private(set) var peer: String
    @Published private(set) var paired: Bool
    private var key: String
    private(set) var stamp: Double
    private var applying = false
    private var work: DispatchWorkItem?
    private var timer: Timer?
    private var running = false

    private init() {
        key = ud.string(forKey: "syncKey") ?? ""
        peer = ud.string(forKey: "syncPeer") ?? ""
        stamp = ud.double(forKey: "syncStamp")
        paired = !(ud.string(forKey: "syncKey") ?? "").isEmpty
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in self?.runNow() }
        #if os(macOS)
        timer?.tolerance = 20   // Mac na baterii
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.runNow() }
    }

    /// lokalna zmiana danych objętych synchronizacją (wołane przez Store)
    func touched() {
        guard !applying else { return }
        stamp = Date().timeIntervalSince1970
        ud.set(stamp, forKey: "syncStamp")
        guard paired else { return }
        work?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.runNow() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    func runNow() {
        guard paired, !peer.isEmpty, !running else { return }
        running = true
        Task { [weak self] in
            await self?.run()
            await MainActor.run { self?.running = false }
        }
    }

    func unpair() {
        key = ""; paired = false
        ud.removeObject(forKey: "syncKey")
        status = "Synchronizacja wyłączona na tym urządzeniu."
        dlog("synchronizacja", "rozłączono")
    }

    // MARK: dane
    private func export() -> SyncDTO {
        let s = Store.shared
        return SyncDTO(stamp: stamp, profiles: s.profiles, favs: s.favs, pins: s.pins, edits: s.edits, osKey: s.settings.osKey, osUser: s.settings.osUser,
                       osPass: s.settings.osPass, omdbKey: s.settings.omdbKey, evKeywords: s.settings.evKeywords, evCats: s.settings.evCats, evNoRepeats: s.settings.evNoRepeats)
    }

    private func apply(_ d: SyncDTO) {
        let s = Store.shared
        applying = true
        let accountsChanged = d.profiles != s.profiles
        if accountsChanged { s.profiles = d.profiles }
        if s.favs != d.favs { s.favs = d.favs }
        if s.pins != d.pins { s.pins = d.pins }
        if s.edits != d.edits { s.edits = d.edits }
        var st = s.settings
        st.osKey = d.osKey; st.osUser = d.osUser; st.osPass = d.osPass; st.omdbKey = d.omdbKey
        st.evKeywords = d.evKeywords; st.evCats = d.evCats; st.evNoRepeats = d.evNoRepeats
        if st != s.settings { s.settings = st }
        if s.currentId == nil || !s.profiles.contains(where: { $0.id == s.currentId }) { s.currentId = s.profiles.first?.id }
        stamp = d.stamp
        ud.set(stamp, forKey: "syncStamp")
        applying = false
        dlog("synchronizacja", "przyjęto dane z drugiego urządzenia (konta: \(d.profiles.count), zmiana kont: \(accountsChanged ? "tak" : "nie"))")
        if accountsChanged { Task { @MainActor in PlayerModel.shared.stop(); Library.shared.reset(); await Library.shared.load(force: true) } }
    }

    private func setPeer(_ p: String) {
        guard !p.isEmpty, p != peer else { return }
        peer = p; ud.set(p, forKey: "syncPeer")
    }
    private func time() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date()) }

    // MARK: strona wołająca
    private static func clean(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["http://", "https://"] where h.hasPrefix(p) { h = String(h.dropFirst(p.count)) }
        if let i = h.firstIndex(of: "/") { h = String(h[..<i]) }
        if !h.contains(":") { h += ":8090" }
        return h
    }
    private func request(_ path: String, _ query: [String: String], body: Data?) async throws -> (Int, Data) {
        var c = URLComponents(string: "http://\(peer)\(path)")
        c?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let u = c?.url else { throw URLError(.badURL) }
        var r = URLRequest(url: u)
        r.timeoutInterval = 6
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if let b = body { r.httpMethod = "POST"; r.httpBody = b }
        let (d, resp) = try await URLSession.shared.data(for: r)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    /// Pierwsze połączenie: adres i kod drugiego urządzenia (z jego Ustawień). To urządzenie przejmuje jego konta i listy.
    func pair(host: String, code: String) async {
        let h = Sync.clean(host)
        let k = UUID().uuidString + UUID().uuidString
        await MainActor.run { self.status = "Łączę z \(h)…"; self.setPeer(h) }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["key": k, "port": Int(LocalServer.shared.port)])
            let (st, d) = try await request("/api/pair", ["k": code.trimmingCharacters(in: .whitespaces)], body: body)
            guard st == 200, let dto = try? JSONDecoder().decode(SyncDTO.self, from: d) else {
                await MainActor.run { self.status = st == 403 ? "Nieprawidłowy kod – sprawdź go w Ustawieniach drugiego urządzenia." : "Drugie urządzenie nie obsługuje synchronizacji (zaktualizuj tam BynioTV) albo odpowiedziało błędem \(st)." }
                return
            }
            await MainActor.run {
                self.key = k; self.ud.set(k, forKey: "syncKey"); self.paired = true
                self.apply(dto)
                self.status = "Połączono \(self.time()): przejęto konta i listy z drugiego urządzenia."
            }
        } catch {
            await MainActor.run { self.status = "Nie udało się połączyć z \(h): \(error.localizedDescription). Drugie urządzenie musi mieć otwartą aplikację BynioTV." }
        }
    }

    private func run() async {
        let (k, mine, port) = await MainActor.run { (self.key, self.stamp, Int(LocalServer.shared.port)) }
        do {
            let (code, d) = try await request("/api/sync", ["key": k, "port": String(port)], body: nil)
            if code == 403 { await MainActor.run { self.status = "Drugie urządzenie nie rozpoznaje tego połączenia – połącz urządzenia ponownie." }; return }
            guard code == 200, let dto = try? JSONDecoder().decode(SyncDTO.self, from: d) else { await MainActor.run { self.status = "Drugie urządzenie odpowiedziało błędem \(code)." }; return }
            if dto.stamp > mine + 0.5 {
                await MainActor.run { self.apply(dto); self.status = "Zgodne od \(self.time()) (pobrano zmiany z drugiego urządzenia)." }
            } else if mine > dto.stamp + 0.5 {
                let out = await MainActor.run { try? JSONEncoder().encode(self.export()) }
                guard let b = out else { return }
                let (c2, _) = try await request("/api/sync", ["key": k, "port": String(port)], body: b)
                await MainActor.run { self.status = c2 == 200 ? "Zgodne od \(self.time()) (wysłano zmiany na drugie urządzenie)." : "Wysłanie zmian nie powiodło się (błąd \(c2))." }
            } else {
                await MainActor.run { self.status = "Zgodne (sprawdzono \(self.time()))." }
            }
        } catch {
            await MainActor.run { self.status = "Drugie urządzenie jest teraz niedostępne (wyłączone albo aplikacja zamknięta) – zsynchronizuję, gdy wróci." }
        }
    }

    // MARK: strona odpowiadająca (lokalny serwer; wołane na głównym wątku)
    func serve(path: String, method: String, code: String?, key k: String?, port: String?, ip: String, body: Data, serverCode: String) -> (Int, Data) {
        let from = ip.isEmpty ? "" : "\(ip):\(port ?? "8090")"
        if path == "/api/pair" {
            guard code == serverCode else { return (403, Data()) }
            guard method == "POST", let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let nk = o["key"] as? String, nk.count >= 32 else { return (400, Data()) }
            key = nk; ud.set(nk, forKey: "syncKey"); paired = true
            if let p = o["port"] as? Int, !ip.isEmpty { setPeer("\(ip):\(p)") }
            status = "Połączono \(time()) z \(peer)."
            dlog("synchronizacja", "połączono z drugim urządzeniem")
            return (200, (try? JSONEncoder().encode(export())) ?? Data())
        }
        guard paired, let k = k, k == key else { return (403, Data()) }
        setPeer(from)
        if method == "POST" {
            guard let dto = try? JSONDecoder().decode(SyncDTO.self, from: body) else { return (400, Data()) }
            if dto.stamp > stamp { apply(dto); status = "Zgodne od \(time()) (przyjęto zmiany z drugiego urządzenia)." }
            return (200, Data("{}".utf8))
        }
        return (200, (try? JSONEncoder().encode(export())) ?? Data())
    }
}
