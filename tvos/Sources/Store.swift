import Foundation
import Combine

struct Profile: Codable, Identifiable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var server: String
    var user: String
    var pass: String
}

/// Tryby opóźnienia – jak w wersji Windows. „base” = zapas startowy w sekundach.
enum LatencyMode: String, Codable, CaseIterable, Identifiable {
    case stable, balanced, low
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stable: return "Stabilne – zachowuje zapas od serwera (zalecane)"
        case .balanced: return "Zrównoważone – zapas 4 s"
        case .low: return "Minimalne – najbliżej nadawania na żywo"
        }
    }
    var base: Double {
        switch self {
        case .stable: return 8
        case .balanced: return 4
        case .low: return 2
        }
    }
}

struct ConfigDTO: Codable {
    var profiles: [Profile]
    var currentId: String?
    var settings: AppSettings
    var favs: [String: [String]]?
    var pins: [String: [String]]?
    var edits: [String: ListEdit]?
}

struct AppSettings: Codable, Equatable {
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        latency = (try? c.decode(LatencyMode.self, forKey: .latency)) ?? .low
        deinterlace = (try? c.decode(Bool.self, forKey: .deinterlace)) ?? true
        autoAlt = (try? c.decode(Bool.self, forKey: .autoAlt)) ?? true
        updSeen = (try? c.decode(String.self, forKey: .updSeen)) ?? ""
        engine = try? c.decode(String.self, forKey: .engine)
        osKey = (try? c.decode(String.self, forKey: .osKey)) ?? ""
        osUser = (try? c.decode(String.self, forKey: .osUser)) ?? ""
        osPass = (try? c.decode(String.self, forKey: .osPass)) ?? ""
        omdbKey = (try? c.decode(String.self, forKey: .omdbKey)) ?? ""
        autoSubs = (try? c.decode(Bool.self, forKey: .autoSubs)) ?? true
        autoNext = (try? c.decode(Bool.self, forKey: .autoNext)) ?? true
        extEpg = (try? c.decode(Bool.self, forKey: .extEpg)) ?? true
        matchRate = (try? c.decode(Bool.self, forKey: .matchRate)) ?? false
        evKeywords = (try? c.decode([String].self, forKey: .evKeywords)) ?? EventRules.defaultKeywords
        evCats = (try? c.decode([String: [String]].self, forKey: .evCats)) ?? [:]
        evNoRepeats = (try? c.decode(Bool.self, forKey: .evNoRepeats)) ?? true
        subSize = (try? c.decode(Int.self, forKey: .subSize)) ?? 1
        subBg = (try? c.decode(Int.self, forKey: .subBg)) ?? 0
        subColor = (try? c.decode(Int.self, forKey: .subColor)) ?? 0
        subPos = (try? c.decode(Int.self, forKey: .subPos)) ?? 0
    }
    /// OpenSubtitles: klucz API i konto; OMDb: klucz do ocen IMDb
    var osKey = "", osUser = "", osPass = "", omdbKey = ""
    /// polskie napisy automatycznie, gdy dźwięk nie jest po polsku
    var autoSubs = true
    /// seriale: następny odcinek włącza się sam po zakończeniu bieżącego
    var autoNext = true
    /// Centrum wydarzeń: słowa kluczowe, kategorie Live TV (dla każdego konta osobno; puste = dobór automatyczny), pomijanie powtórek
    var evKeywords: [String] = EventRules.defaultKeywords
    var evCats: [String: [String]] = [:]
    var evNoRepeats = true
    /// wygląd napisów rysowanych przez aplikację: wielkość 0–3, tło 0 brak / 1 półprzezroczyste / 2 czarne, kolor 0 biały / 1 żółty, położenie 0 nisko / 1 wyżej
    var subSize = 1, subBg = 0, subColor = 0, subPos = 0
    static let subSizes = ["małe", "średnie", "duże", "bardzo duże"]
    static let subBgs = ["bez tła (obrys)", "półprzezroczyste", "czarne"]
    static let subColors = ["białe", "żółte"]
    static let subPoss = ["nisko", "wyżej"]
    /// zewnętrzny program TV dla kanałów bez programu od dostawcy
    var extEpg = true
    /// przełączanie trybu ekranu między 50 Hz (kanały europejskie) a 60 Hz (kanały z USA) – domyślnie wyłączone,
    /// bo każde przełączenie to 1–2 s czarnego ekranu
    var matchRate = false
    var latency: LatencyMode = .low
    var deinterlace: Bool = true
    var autoAlt: Bool = true
    var updSeen: String = ""
    /// odtwarzacz kanałów na żywo: nil/"auto" – Apple, a VLC dla formatów, których Apple nie obsługuje; "apple"; "vlc"
    var engine: String?
}

struct GapMem: Codable { var s: Double; var at: Date }

/// Edycja list (jak „Edytuj listy” w wersji Windows): ukryte, zmienione nazwy, własna kolejność.
struct ListEdit: Codable, Equatable {
    var hidden: Set<String> = []
    var names: [String: String] = [:]
    var order: [String] = []
}
struct QDay: Codable, Equatable { var day: String; var minutes: Double; var stalls: Int; var prov: Int }

/// Wszystkie zapisywane dane (UserDefaults – jedyne trwałe miejsce na Apple TV).
final class Store: ObservableObject {
    static let shared = Store()
    private let ud = UserDefaults.standard

    @Published var profiles: [Profile] = [] { didSet { put("profiles", profiles); if oldValue != profiles { Sync.shared.touched() } } }
    @Published var currentId: String? { didSet { ud.set(currentId, forKey: "currentId") } }
    @Published var settings = AppSettings() { didSet { put("settings", settings); if oldValue.syncPart != settings.syncPart { Sync.shared.touched() } } }
    @Published var favs: [String: [String]] = [:] { didSet { put("favs", favs); editsVersion += 1; if oldValue != favs { Sync.shared.touched() } } }
    @Published var pins: [String: [String]] = [:] { didSet { put("pins", pins); editsVersion += 1; if oldValue != pins { Sync.shared.touched() } } }
    @Published var recentCats: [String: [String]] = [:] { didSet { put("recentCats", recentCats) } }
    @Published var qhist: [String: [QDay]] = [:]
    @Published var edits: [String: ListEdit] = [:] { didSet { put("edits", edits); editsVersion += 1; if oldValue != edits { Sync.shared.touched() } } }
    @Published var editsVersion = 0
    @Published var recentCh: [String: [Int]] = [:] { didSet { put("recentCh", recentCh) } }
    var gapMem: [String: GapMem] = [:]
    var latExtra: [String: Double] = [:]
    var resume: [String: Double] = [:]
    var lastChannel: [String: Int] = [:]
    /// długości filmów i odcinków (do paska postępu „Kontynuuj oglądanie”)
    var lengths: [String: Double] = [:]
    func progress(_ k: String) -> Double {
        guard let t = resume[k], t > 60 else { return 0 }
        guard let l = lengths[k], l > 0 else { return 0.5 }
        return max(0.03, min(0.97, t / l))
    }

    private init() {
        profiles = get("profiles") ?? []
        currentId = ud.string(forKey: "currentId")
        settings = get("settings") ?? AppSettings()
        favs = get("favs") ?? [:]
        pins = get("pins") ?? [:]
        recentCats = get("recentCats") ?? [:]
        qhist = get("qhist") ?? [:]
        gapMem = get("gapMem") ?? [:]
        latExtra = get("latExtra") ?? [:]
        resume = get("resume") ?? [:]
        lastChannel = get("lastChannel") ?? [:]
        lengths = get("lengths") ?? [:]
        edits = get("edits") ?? [:]
        recentCh = get("recentCh") ?? [:]
        recentVod = get("recentVod") ?? []
        if currentId == nil || !profiles.contains(where: { $0.id == currentId }) { currentId = profiles.first?.id }
    }

    var profile: Profile? { profiles.first { $0.id == currentId } }

    private func put<T: Encodable>(_ k: String, _ v: T) {
        if let d = try? JSONEncoder().encode(v) { ud.set(d, forKey: k) }
    }
    private func get<T: Decodable>(_ k: String) -> T? {
        guard let d = ud.data(forKey: k) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    private var runtimeWork: DispatchWorkItem?
    /// Zapis za chwilę (jeden na serię zmian kanału) – przy szybkim przełączaniu nie zapisujemy wszystkiego przy każdym kanale.
    func saveRuntimeSoon() {
        runtimeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveRuntime() }
        runtimeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }
    func saveRuntime() {
        runtimeWork?.cancel(); runtimeWork = nil
        put("gapMem", gapMem); put("latExtra", latExtra); put("resume", resume)
        put("qhist", qhist); put("lastChannel", lastChannel); put("lengths", lengths)
    }

    // ---- ulubione / przypięte (osobno dla konta i sekcji) ----
    func key(_ sec: String) -> String { "\(currentId ?? "-"):\(sec)" }
    func isFav(_ sec: String, _ id: String) -> Bool { favs[key(sec)]?.contains(id) ?? false }
    func toggleFav(_ sec: String, _ id: String) {
        var l = favs[key(sec)] ?? []
        if let i = l.firstIndex(of: id) { l.remove(at: i) } else { l.append(id) }
        favs[key(sec)] = l
    }
    func isPinned(_ sec: String, _ id: String) -> Bool { pins[key(sec)]?.contains(id) ?? false }
    func togglePin(_ sec: String, _ id: String) {
        var l = pins[key(sec)] ?? []
        if let i = l.firstIndex(of: id) { l.remove(at: i) } else { l.append(id) }
        pins[key(sec)] = l
    }
    func touchCat(_ sec: String, _ id: String) {
        var l = recentCats[key(sec)] ?? []
        l.removeAll { $0 == id }
        l.insert(id, at: 0)
        recentCats[key(sec)] = Array(l.prefix(12))
    }

    // ---- ustawienia z przeglądarki / kopia zapasowa ----
    func exportConfig() -> Data {
        let c = ConfigDTO(profiles: profiles, currentId: currentId, settings: settings, favs: favs, pins: pins, edits: edits)
        return (try? JSONEncoder().encode(c)) ?? Data()
    }
    /// zwraca opis błędu albo nil
    func importConfig(_ d: Data) -> String? {
        guard let c = try? JSONDecoder().decode(ConfigDTO.self, from: d) else { return "Nieprawidłowe dane" }
        for p in c.profiles where p.server.trimmingCharacters(in: .whitespaces).isEmpty || p.user.isEmpty { return "Konto „\(p.name)”: brak adresu serwera lub loginu" }
        let changed = c.profiles != profiles || c.currentId != currentId
        profiles = c.profiles
        settings = c.settings
        if let f = c.favs { favs = f }
        if let p = c.pins { pins = p }
        if let e = c.edits { edits = e }
        currentId = c.currentId.flatMap { id in profiles.contains { $0.id == id } ? id : nil } ?? profiles.first?.id
        dlog("ustawienia", "wgrano ustawienia z przeglądarki (konta: \(profiles.count))")
        if changed { Task { @MainActor in PlayerModel.shared.stop(); Library.shared.reset(); await Library.shared.load(force: true) } }
        return nil
    }

    // ---- edycja list ----
    /// klucz: kategorie sekcji („cats”) albo kanały („ch”); kolejność kanałów osobno dla kategorii
    func editKey(_ sec: String, _ what: String) -> String { "\(currentId ?? "-"):\(sec):\(what)" }
    func edit(_ k: String) -> ListEdit { edits[k] ?? ListEdit() }
    func name(_ k: String, _ id: String, _ def: String) -> String { edits[k]?.names[id] ?? def }

    /// Zastosowanie edycji: nazwy, kolejność, ukrycie (w trybie edycji ukryte zostają, ale są oznaczone).
    func apply<T>(_ k: String, _ items: [T], id: (T) -> String, showHidden: Bool) -> [T] {
        let e = edits[k] ?? ListEdit()
        var list = items
        if !e.order.isEmpty {
            let pos = Dictionary(e.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            list = list.enumerated().sorted { a, b in
                let pa = pos[id(a.element)], pb = pos[id(b.element)]
                switch (pa, pb) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.offset < b.offset
                }
            }.map { $0.element }
        }
        if !showHidden && !e.hidden.isEmpty { list = list.filter { !e.hidden.contains(id($0)) } }
        return list
    }
    func toggleHidden(_ k: String, _ id: String) {
        var e = edit(k); if e.hidden.contains(id) { e.hidden.remove(id) } else { e.hidden.insert(id) }; edits[k] = e
    }
    func rename(_ k: String, _ id: String, _ name: String?) {
        var e = edit(k); if let n = name, !n.isEmpty { e.names[id] = n } else { e.names.removeValue(forKey: id) }; edits[k] = e
    }
    /// Przesunięcie w bieżącej kolejności (ids = pełna lista po edycji, łącznie z ukrytymi).
    func move(_ k: String, ids: [String], _ id: String, by: Int) {
        var l = ids
        guard let i = l.firstIndex(of: id) else { return }
        l.remove(at: i)
        let j = by == Int.min ? 0 : by == Int.max ? l.count : max(0, min(l.count, i + by))
        l.insert(id, at: j)
        var e = edit(k); e.order = l; edits[k] = e
    }
    func setHidden(_ k: String, _ ids: Set<String>, _ hidden: Bool) {
        var e = edit(k); if hidden { e.hidden.formUnion(ids) } else { e.hidden.subtract(ids) }; edits[k] = e
    }
    func moveToTop(_ k: String, all: [String], _ ids: Set<String>) {
        var e = edit(k); e.order = all.filter { ids.contains($0) } + all.filter { !ids.contains($0) }; edits[k] = e
    }
    func resetEdits(_ k: String) { edits.removeValue(forKey: k) }

    func touchChannel(_ id: Int) {
        let k = currentId ?? "-"
        var l = recentCh[k] ?? []
        l.removeAll { $0 == id }; l.insert(id, at: 0)
        recentCh[k] = Array(l.prefix(20))
    }

    // ---- ostatnio oglądane filmy i odcinki (górna półka Apple TV) ----
    struct RecentVod: Codable { var key: String; var title: String; var image: String?; var url: String; var name: String; var season: Int?; var episode: Int? }
    var recentVod: [RecentVod] = [] { didSet { put("recentVod", recentVod) } }
    func touchVod(_ r: RecentVod) {
        var l = recentVod
        l.removeAll { $0.key == r.key }; l.insert(r, at: 0)
        recentVod = Array(l.prefix(12))
    }


    // ---- historia jakości (14 dni) ----
    static let dayFmt: DateFormatter = { let d = DateFormatter(); d.dateFormat = "yyyy-MM-dd"; return d }()
    func qAdd(_ chKey: String, minutes: Double = 0, stall: Bool = false, provider: Bool = false) {
        let day = Store.dayFmt.string(from: Date())
        var l = qhist[chKey] ?? []
        if l.last?.day != day { l.append(QDay(day: day, minutes: 0, stalls: 0, prov: 0)) }
        l[l.count - 1].minutes += minutes
        if stall { l[l.count - 1].stalls += 1; if provider { l[l.count - 1].prov += 1 } }
        qhist[chKey] = Array(l.suffix(14))
        if qhist.count > 600 {
            let old = qhist.sorted { ($0.value.last?.day ?? "") < ($1.value.last?.day ?? "") }.prefix(150)
            old.forEach { qhist.removeValue(forKey: $0.key) }
        }
    }
    /// 0 = brak danych, 1 = dobrze, 2 = drobne zacięcia, 3 = częste zacięcia (ostatnie 3 dni)
    func qLevel(_ chKey: String) -> Int {
        guard let l = qhist[chKey]?.suffix(3), !l.isEmpty else { return 0 }
        let min = l.reduce(0) { $0 + $1.minutes }, st = l.reduce(0) { $0 + $1.stalls }
        if min < 2 { return 0 }
        let perH = Double(st) / max(min / 60, 0.25)
        return perH < 1 ? 1 : perH < 6 ? 2 : 3
    }
}
