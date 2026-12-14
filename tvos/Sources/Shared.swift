import SwiftUI

// Wspólne drobiazgi używane przez widoki na Apple TV i na macOS (przeniesione z plików widoków tvOS).

func hm(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
func resLabel(_ s: CGSize) -> String {
    let h = Int(s.height)
    return h >= 2000 ? "4K" : h >= 1000 ? "1080p" : h >= 700 ? "720p" : "\(h)p"
}

/// „1×”, „1,25×”
func rateLabel(_ r: Float) -> String { String(format: "%g", Double(r)).replacingOccurrences(of: ".", with: ",") + "×" }

func prettyDuration(_ raw: String) -> String? {
    let r = raw.trimmingCharacters(in: .whitespaces)
    if r.isEmpty { return nil }
    let p = r.split(separator: ":").compactMap { Int($0) }
    guard p.count >= 2 else { return r }
    let mins = p.count == 3 ? p[0] * 60 + p[1] : p[0]
    if mins <= 0 { return nil }
    return mins >= 60 ? "\(mins / 60) h \(mins % 60) min" : "\(mins) min"
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

/// Film albo serial w jednej postaci (wspólny ekran zakładek Filmy i Seriale).
struct MediaItem: Identifiable, Hashable {
    let id: Int
    let name: String
    let icon: String?
    let rating: String?
    let catId: String
    let added: Double
    let series: Bool
    var kind: String { series ? "s" : "m" }
    var favKey: String { series ? "series" : "vod" }
    init(_ m: Movie) { id = m.id; name = m.name; icon = m.icon; rating = m.rating; catId = m.catId; added = m.added; series = false }
    init(_ s: Series) { id = s.id; name = s.name; icon = s.icon; rating = s.rating; catId = s.catId; added = s.modified; series = true }
}

/// Wspólne kolory ekranów w stylu odtwarzacza.
enum DK {
    static let panel = Color(hex: "#131318")
    static let deep = Color(hex: "#0C0C10")
    static let line = Color(hex: "#2E2E36")
    static let soft = Color(hex: "#B4B4BA")
    static let dim = Color(hex: "#9A9AA1")
    static let row = Color(hex: "#17171D")
}

/// Tytuł odcinka bez dopisków dostawcy: „4K-A+ - Dope Thief (2025) (US) - S01E01 - Jolly Ranchers” → „Jolly Ranchers”.
func episodeName(_ raw: String) -> String {
    var t = raw
    if let r = raw.range(of: #"[Ss]\d{1,2}\s?[EeOo]\d{1,3}"#, options: [.regularExpression, .backwards]) { t = String(raw[r.upperBound...]) }
    t = t.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|.").union(.whitespaces))
    if t.isEmpty { return "" }
    let c = cleanTitle(t).title
    return c.isEmpty ? t : c
}

/// „Lektor PL”, „Napisy PL”, „4K” – z nazwy od dostawcy (tylko gdy dostawca to w niej oznacza).
func nameTags(_ raw: String) -> [String] {
    let n = fold(raw)
    var t: [String] = []
    if n.contains("lektor") { t.append("Lektor PL") }
    if n.contains("dubbing") { t.append("Dubbing PL") }
    if n.contains("napisy") { t.append("Napisy PL") }
    if raw.range(of: #"\b(4K|UHD)\b"#, options: .regularExpression) != nil { t.append("4K") }
    return t
}

func playMovie(_ m: Movie, fromStart: Bool = false) {
    guard let p = Store.shared.profile else { return }
    if fromStart { Store.shared.resume["m\(m.id)"] = 0 }
    PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)", image: m.icon)
}
func playEpisode(_ e: Episode, of s: Series, eps: [Episode]) {
    guard let p = Store.shared.profile else { return }
    PlayerModel.shared.playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)", name: s.name,
                               season: e.season, episode: e.num, image: s.icon, series: s, episodes: eps)
}
/// ostatnio oglądany odcinek serialu
func lastEpisode(_ s: Series) -> Store.RecentVod? { Store.shared.recentVod.first { $0.name == s.name && $0.season != nil } }

/// Program kilku kanałów dla przewodnika (pamięć 10 min, najwyżej 3 zapytania naraz).
actor GuideEpg {
    static let shared = GuideEpg()

    /// Porządkuje program od dostawcy: te same audycje podane dwa razy i audycje nachodzące na siebie
    /// zamienia na jedną oś czasu (audycja kończy się tam, gdzie zaczyna się następna).
    static func tidy(_ items: [EpgItem]) -> [EpgItem] {
        var out: [EpgItem] = []
        for e in items.sorted(by: { $0.start < $1.start }) where e.end > e.start {
            guard let last = out.last else { out.append(e); continue }
            if e.start >= last.end { out.append(e); continue }
            // zaczyna się prawie razem z poprzednią – to ta sama pozycja podana drugi raz
            if e.start.timeIntervalSince(last.start) < 300 { continue }
            out[out.count - 1] = EpgItem(title: last.title, start: last.start, end: e.start)
            out.append(e)
        }
        return out
    }
    private var cache: [String: (at: Date, items: [EpgItem])] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func get(_ ch: Channel) async -> [EpgItem] {
        let key = "\(Store.shared.currentId ?? "-"):\(ch.id)"   // numery kanałów na różnych kontach się powtarzają
        if let c = cache[key], Date().timeIntervalSince(c.at) < 600 { return c.items }
        while running >= 3 { await withCheckedContinuation { waiters.append($0) } }
        running += 1
        let e = GuideEpg.tidy(await EpgService.epg(for: ch, limit: 16, allowDownload: true))
        running -= 1
        if !waiters.isEmpty { waiters.removeFirst().resume() }
        cache[key] = (Date(), e)
        if cache.count > 600 { cache.removeAll() }
        return e
    }
}

