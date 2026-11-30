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

struct AppSettings: Codable, Equatable {
    var latency: LatencyMode = .stable
    var deinterlace: Bool = true
    var autoAlt: Bool = true
    var updSeen: String = ""
}

struct GapMem: Codable { var s: Double; var at: Date }
struct QDay: Codable, Equatable { var day: String; var minutes: Double; var stalls: Int; var prov: Int }

/// Wszystkie zapisywane dane (UserDefaults – jedyne trwałe miejsce na Apple TV).
final class Store: ObservableObject {
    static let shared = Store()
    private let ud = UserDefaults.standard

    @Published var profiles: [Profile] = [] { didSet { put("profiles", profiles) } }
    @Published var currentId: String? { didSet { ud.set(currentId, forKey: "currentId") } }
    @Published var settings = AppSettings() { didSet { put("settings", settings) } }
    @Published var favs: [String: [String]] = [:] { didSet { put("favs", favs) } }
    @Published var pins: [String: [String]] = [:] { didSet { put("pins", pins) } }
    @Published var recentCats: [String: [String]] = [:] { didSet { put("recentCats", recentCats) } }
    @Published var qhist: [String: [QDay]] = [:]
    var gapMem: [String: GapMem] = [:]
    var latExtra: [String: Double] = [:]
    var resume: [String: Double] = [:]
    var lastChannel: [String: Int] = [:]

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
    func saveRuntime() {
        put("gapMem", gapMem); put("latExtra", latExtra); put("resume", resume)
        put("qhist", qhist); put("lastChannel", lastChannel)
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
