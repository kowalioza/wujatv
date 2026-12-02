import Foundation

/// Listy kategorii, kanałów, filmów i seriali bieżącego konta.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()
    @Published var liveCats: [Category] = []
    @Published var channels: [Channel] = []
    @Published var liveCounts: [String: Int] = [:]
    @Published var vodCats: [Category] = []
    @Published var movies: [Movie] = []
    @Published var seriesCats: [Category] = []
    @Published var series: [Series] = []
    @Published var loading = false
    @Published var error: String?
    @Published var accountInfo = ""
    @Published var chByCat: [String: [Channel]] = [:]
    @Published var moviesByCat: [String: [Movie]] = [:]
    @Published var seriesByCat: [String: [Series]] = [:]
    @Published var vodCounts: [String: Int] = [:]
    @Published var seriesCounts: [String: Int] = [:]
    @Published var newMovies: [Movie] = []
    @Published var newSeries: [Series] = []
    /// filmy i seriale wczytywane dopiero, gdy są potrzebne (zakładki, szukanie, ulubione) – mniej pamięci podczas Live TV
    @Published var vodLoaded = false
    @Published var vodLoading = false
    private var vodTask: Task<Void, Never>?
    var chById: [Int: Channel] = [:]
    /// te same kanały w różnych wersjach (HD/RAW/4K…) – do zapasowych źródeł i pożyczania programu TV
    private var altIndex: [String: [Channel]] = [:]
    private var altKeyOf: [Int: String] = [:]
    func channels(forAltKey k: String) -> [Channel] { altIndex[k] ?? [] }
    /// Dopasowanie luźniejsze: bez odstępów („polsat sport extra 2” = „polsatsportextra2”), indeks budowany przy pierwszym użyciu.
    private var looseIndex: [String: [Channel]] = [:]
    private var looseFor = 0
    func channelsLoose(_ k: String) -> [Channel] {
        if looseFor != altIndex.count || looseIndex.isEmpty {
            var d: [String: [Channel]] = [:]
            for (key, v) in altIndex { d[key.replacingOccurrences(of: " ", with: ""), default: []].append(contentsOf: v) }
            looseIndex = d; looseFor = altIndex.count
        }
        return looseIndex[k.replacingOccurrences(of: " ", with: "")] ?? []
    }
    /// Kanały pozostałych kont (klucz nazwy → kanały) – zapasowe źródła z innego konta.
    private var foreign: [(profile: Profile, index: [String: [Channel]])] = []
    private var foreignLoading = false
    /// liczba wczytanych innych kont – zmiana odświeża zakładkę Wydarzenia
    @Published var foreignCount = 0
    /// kanały pozostałych kont: konto + indeks nazw (do Wydarzeń – źródła ze wszystkich kont)
    var foreignPools: [(profile: Profile, index: [String: [Channel]])] { foreign }
    func foreignChannel(_ pid: String, _ id: Int) -> Channel? {
        guard let f = foreign.first(where: { $0.profile.id == pid }) else { return nil }
        for l in f.index.values { if let c = l.first(where: { $0.id == id }) { return c } }
        return nil
    }
    func foreignSiblings(of ch: Channel) -> [(Profile, Channel)] {
        guard let k = altKeyOf[ch.id], !k.isEmpty else { return [] }
        var out: [(Profile, Channel)] = []
        for f in foreign {
            let l = (f.index[k] ?? []).sorted { EventRules.quality($0.name) > EventRules.quality($1.name) }.prefix(3)
            for c in l { out.append((f.profile, c)) }
        }
        return out
    }
    func loadForeign() async {
        guard !foreignLoading else { return }
        foreignLoading = true; defer { foreignLoading = false }
        let cur = Store.shared.currentId
        let others = Store.shared.profiles.filter { $0.id != cur }
        foreign.removeAll { f in !others.contains(f.profile) }
        defer { foreignCount = foreign.count }
        for p in others where !foreign.contains(where: { $0.profile == p }) {
            guard let list = try? await Xtream(p: p).liveStreams(), !list.isEmpty else { dlog("biblioteka", "konto „\(p.name)” (zapasowe źródła): nie udało się wczytać kanałów"); continue }
            let idx = await Task.detached(priority: .utility) { () -> [String: [Channel]] in
                var d: [String: [Channel]] = [:]
                for c in list { let k = altKey(c.name); if !k.isEmpty { d[k, default: []].append(c) } }
                return d
            }.value
            foreign.append((p, idx))
            foreignCount = foreign.count
            dlog("biblioteka", "konto „\(p.name)” jako zapasowe źródła: \(list.count) kanałów")
        }
    }
    /// Ten sam kanał (po nazwie) na innych kontach, z identyfikatorem programu TV – do pożyczenia programu. Najwyżej 2.
    func epgDonors(for name: String, except pid: String) -> [(Profile, Channel)] {
        let k = altKey(name)
        guard !k.isEmpty else { return [] }
        func has(_ c: Channel) -> Bool { !(c.epgId ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        var out: [(Profile, Channel)] = []
        if let me = Store.shared.profile, me.id != pid, let c = (altIndex[k] ?? []).first(where: has) { out.append((me, c)) }
        for f in foreign where f.profile.id != pid {
            if let c = (f.index[k] ?? []).first(where: has) { out.append((f.profile, c)) }
        }
        return Array(out.prefix(2))
    }
    /// Adresy logo tego samego kanału: inne warianty na bieżącym koncie, potem pozostałe konta (bez powtórzeń).
    func logoCandidates(for name: String) -> [String] {
        let k = altKey(name)
        guard !k.isEmpty else { return [] }
        var out: [String] = []
        func add(_ c: Channel) { if let i = c.icon?.trimmingCharacters(in: .whitespaces), !i.isEmpty, !out.contains(i) { out.append(i) } }
        for c in altIndex[k] ?? [] { add(c) }
        for f in foreign { for c in (f.index[k] ?? []).prefix(4) { add(c) } }
        if out.count < 2 {
            // dopasowanie bez odstępów („tvp1” = „tvp 1”)
            for c in channelsLoose(k).prefix(4) { add(c) }
        }
        return out
    }
    /// zapasowe źródła dla kanału z innego konta (po nazwie): bieżące konto + pozostałe konta, bez samego kanału
    func siblings(named name: String, from pid: String, id: Int) -> [(Profile?, Channel)] {
        let k = altKey(name)
        guard !k.isEmpty else { return [] }
        var out: [(Profile?, Channel)] = (altIndex[k] ?? []).map { (nil, $0) }
        for f in foreign {
            for c in (f.index[k] ?? []).sorted(by: { EventRules.quality($0.name) > EventRules.quality($1.name) }).prefix(3) where !(f.profile.id == pid && c.id == id) {
                out.append((f.profile, c))
            }
        }
        return out
    }
    func siblings(of ch: Channel) -> [Channel] {
        guard let k = altKeyOf[ch.id], !k.isEmpty else { return [] }
        return (altIndex[k] ?? []).filter { $0.id != ch.id }
    }
    var movieById: [Int: Movie] = [:]
    private var loadedFor: String?

    func load(force: Bool = false) async {
        guard let p = Store.shared.profile else { return }
        if !force && loadedFor == p.id && !channels.isEmpty { return }
        loading = true; error = nil
        let api = Xtream(p: p)
        dlog("biblioteka", "wczytuję listy konta „\(p.name)”")
        LogoStore.shared.setAccountHosts(Set(Store.shared.profiles.compactMap { URL(string: $0.server)?.host }))
        // start z listy zapamiętanej na urządzeniu – kanały są od razu, a świeża lista od dostawcy podmienia ją w tle
        if channels.isEmpty || loadedFor != p.id, let c = await ChannelCache.load(p.id), !c.channels.isEmpty {
            await applyLive(c.cats, c.channels, p.id)
            loading = false
            dlog("biblioteka", "kanały z pamięci urządzenia: \(c.channels.count) (lista sprzed \(Int(Date().timeIntervalSince(c.at) / 60)) min) – odświeżam w tle")
        }
        do {
            let ui = try await api.login()
            if let mx = Int("\(ui["max_connections"] ?? "")"), mx > 0 { ConnGate.shared.setLimit(p.id, mx) }
            dlog("biblioteka", "konto: limit połączeń \(ui["max_connections"] ?? "?"), aktywne teraz \(ui["active_cons"] ?? "?"), stan \(ui["status"] ?? "?")")
            if let exp = ui["exp_date"] as? String, let t = Double(exp) {
                let d = DateFormatter(); d.dateFormat = "dd.MM.yyyy"
                accountInfo = "Konto ważne do \(d.string(from: Date(timeIntervalSince1970: t)))"
            } else { accountInfo = "" }
            async let lc = api.categories("live")
            async let ch = api.liveStreams()
            async let vc = api.categories("vod")
            async let sc = api.categories("series")
            let (a, b) = try await (lc, ch)
            await applyLive(a, b, p.id)
            loading = false
            dlog("biblioteka", "kanały: \(b.count) w \(a.count) kategoriach")
            Task { await self.loadForeign() }
            vodCats = (try? await vc) ?? []
            seriesCats = (try? await sc) ?? []
            vodLoaded = false
            CatsCache.shared.set(catsJSON())
            Task { await ChannelCache.save(p.id, cats: a, channels: b) }
        } catch {
            loading = false
            self.error = error.localizedDescription
            dlog("biblioteka", "błąd: \(error.localizedDescription)")
        }
    }

    private func applyLive(_ a: [Category], _ b: [Channel], _ pid: String) async {
        liveCats = a; channels = b
        PlayerModel.shared.allChannels = b
        let (g, byId) = await Task.detached(priority: .userInitiated) {
            (Dictionary(grouping: b, by: { $0.catId }), Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        }.value
        chByCat = g; liveCounts = g.mapValues { $0.count }; chById = byId
        loadedFor = pid
        let (ai, ak) = await Task.detached(priority: .utility) { () -> ([String: [Channel]], [Int: String]) in
            var idx: [String: [Channel]] = [:], keys: [Int: String] = [:]
            for c in b { let k = altKey(c.name); keys[c.id] = k; if !k.isEmpty { idx[k, default: []].append(c) } }
            return (idx, keys)
        }.value
        altIndex = ai; altKeyOf = ak
        CatsCache.shared.set(catsJSON())
    }

    /// Filmy i seriale: wczytywane raz, przy pierwszej potrzebie.
    func ensureVOD() async {
        if vodLoaded { return }
        if let t = vodTask { await t.value; return }
        guard let p = Store.shared.profile else { return }
        let t = Task { await self.loadVOD(p) }
        vodTask = t
        await t.value
        vodTask = nil
    }

    private func loadVOD(_ p: Profile) async {
        vodLoading = true; defer { vodLoading = false }
        let api = Xtream(p: p)
        let t0 = Date()
        async let mv = api.movies()
        async let se = api.series()
        do {
            let m = (try? await mv) ?? []
            guard Store.shared.profile?.id == p.id else { return }
            let (mg, mid, mnew) = await Task.detached(priority: .utility) {
                (Dictionary(grouping: m, by: { $0.catId }), Dictionary(m.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                 Array(m.sorted { $0.added > $1.added }.prefix(30)))
            }.value
            movies = m; moviesByCat = mg; vodCounts = mg.mapValues { $0.count }; movieById = mid; newMovies = mnew
            let sr = (try? await se) ?? []
            guard Store.shared.profile?.id == p.id else { return }
            let (sg, snew) = await Task.detached(priority: .utility) {
                (Dictionary(grouping: sr, by: { $0.catId }), Array(sr.sorted { $0.modified > $1.modified }.prefix(30)))
            }.value
            series = sr; seriesByCat = sg; seriesCounts = sg.mapValues { $0.count }; newSeries = snew
            vodLoaded = !m.isEmpty || !sr.isEmpty
            CatsCache.shared.set(catsJSON())
            let mem = Diag.memory()
            dlog("biblioteka", "filmy: \(movies.count), seriale: \(series.count) – wczytane na żądanie w \(Date().timeIntervalSince(t0).s1) s, pamięć \(Int(mem.used)) MB")
        }
    }

    /// kategorie bieżącego konta dla strony ustawień w przeglądarce
    func catsJSON() -> Data {
        func m(_ c: [Category], _ n: [String: Int]) -> [[String: Any]] { c.map { ["id": $0.id, "name": $0.name, "n": n[$0.id] ?? 0] } }
        let o: [String: Any] = ["live": m(liveCats, liveCounts), "vod": m(vodCats, vodCounts), "series": m(seriesCats, seriesCounts)]
        return (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
    }

    func reset() {
        loadedFor = nil; liveCats = []; channels = []; vodCats = []; movies = []; seriesCats = []; series = []; vodLoaded = false; vodTask?.cancel(); vodTask = nil
        movieById = [:]; vodCounts = [:]; seriesCounts = [:]
        chByCat = [:]; moviesByCat = [:]; seriesByCat = [:]; newMovies = []; newSeries = []
    }
}

/// Sprawdzanie nowej wersji (plik latest.json w publicznym repozytorium).
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var latest: String?
    @Published var notes: [String] = []
    @Published var status = ""
    static let url = URL(string: "https://raw.githubusercontent.com/kowalioza/wujatv/main/tvos-dist/latest.json")!

    var newer: Bool { latest.map { Updater.isNewer($0, appVersion) } ?? false }

    static func isNewer(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func check() async {
        status = "Sprawdzam…"
        do {
            var r = URLRequest(url: Updater.url); r.cachePolicy = .reloadIgnoringLocalCacheData; r.timeoutInterval = 15
            let (d, _) = try await URLSession.shared.data(for: r)
            guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let v = o["version"] as? String else { status = "Nieprawidłowa odpowiedź"; return }
            latest = v; notes = o["notes"] as? [String] ?? []
            status = newer ? "Dostępna nowa wersja \(v) – zainstaluj ją przez ATVLoadly" : "Masz najnowszą wersję (\(appVersion))"
            dlog("aktualizacje", "najnowsza wersja: \(v), zainstalowana: \(appVersion)")
        } catch {
            status = "Nie udało się sprawdzić: \(error.localizedDescription)"
        }
    }
}


/// „Teraz w TV” dla widocznych kanałów listy – najwyżej 2 zapytania naraz, pamięć 5 minut (jak w wersji Windows).
actor NowEpg {
    static let shared = NowEpg()
    private var cache: [String: (EpgItem?, Date)] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// tylko z pamięci (bez pytania dostawcy) – do paska kanału w chwili przełączania
    func cached(_ id: Int) -> EpgItem? {
        guard let p = Store.shared.profile, let c = cache["\(p.id):\(id)"], let e = c.0, e.end > Date() else { return nil }
        return e
    }

    func get(_ id: Int) async -> EpgItem? {
        guard let p = Store.shared.profile else { return nil }
        let key = "\(p.id):\(id)"   // numery kanałów na różnych kontach się powtarzają
        if let c = cache[key], Date().timeIntervalSince(c.1) < 300, c.0.map({ $0.end > Date() }) ?? true { return c.0 }
        while running >= 2 { await withCheckedContinuation { waiters.append($0) } }
        running += 1
        let ch = await MainActor.run { Library.shared.chById[id] }
        let e: EpgItem?
        if let ch = ch { e = await EpgService.epg(for: ch, limit: 1, allowDownload: false).first } else { e = await Xtream(p: p).shortEpg(id, limit: 1).first }
        running -= 1
        if !waiters.isEmpty { waiters.removeFirst().resume() }
        cache[key] = (e, Date())
        if cache.count > 3000 { cache.removeAll() }
        return e
    }
}

/// Lista kanałów zapamiętana na urządzeniu (start aplikacji bez czekania na dostawcę).
enum ChannelCache {
    private struct Box: Codable { var at: Date; var cats: [Category]; var channels: [Channel] }
    private static func url(_ pid: String) -> URL {
        let safe = pid.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("kanaly_\(safe).plist")
    }
    static func save(_ pid: String, cats: [Category], channels: [Channel]) async {
        await Task.detached(priority: .background) {
            let e = PropertyListEncoder(); e.outputFormat = .binary
            if let d = try? e.encode(Box(at: Date(), cats: cats, channels: channels)) { try? d.write(to: url(pid), options: .atomic) }
        }.value
    }
    static func load(_ pid: String) async -> (at: Date, cats: [Category], channels: [Channel])? {
        await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: url(pid)), let b = try? PropertyListDecoder().decode(Box.self, from: d),
                  Date().timeIntervalSince(b.at) < 7 * 86400 else { return nil }
            return (b.at, b.cats, b.channels)
        }.value
    }
}

/// Kategorie dla strony ustawień – przygotowane zawczasu, żeby serwer nie czekał na główny wątek aplikacji.
final class CatsCache {
    static let shared = CatsCache()
    private let lock = NSLock()
    private var data = Data("{}".utf8)
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
