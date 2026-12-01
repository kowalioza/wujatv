import SwiftUI

/// Okładki filmów i seriali oraz kadry odcinków, gdy dostawca ich nie podaje (albo jego adres nie działa).
///
/// Jak to działa, żeby nie obciążać urządzenia:
/// - pytamy tylko o okładki, które są na ekranie dłużej niż 0,45 s, i tylko gdy obrazka od dostawcy brak;
/// - okładka filmu/serialu: adres z OMDb, który i tak przychodzi razem z oceną IMDb (zwykle zero nowych zapytań),
///   a dla seriali bez niego – TVmaze (bez klucza);
/// - kadry odcinków: TVmaze, jedno zapytanie o cały serial (wszystkie sezony naraz);
/// - wynik (także „brak”) zapamiętany na dysku: znaleziony 30 dni, brak 3 dni; najwyżej 2 zapytania naraz.
actor ArtService {
    static let shared = ArtService()
    private struct E: Codable { var u: String; var at: Double }
    private var map: [String: E] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var saveQueued = false
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("okladki.json")
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 10
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (AppleTV) BynioTV", "Accept": "application/json"]
        return URLSession(configuration: c)
    }()

    init() {
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: E].self, from: d) { map = m }
    }

    private func fresh(_ k: String) -> String?? {
        guard let e = map[k] else { return nil }
        let age = Date().timeIntervalSince1970 - e.at
        if e.u.isEmpty { return age < 3 * 86400 ? .some(nil) : nil }
        return age < 30 * 86400 ? .some(e.u) : nil
    }
    private func set(_ k: String, _ u: String?) {
        map[k] = E(u: u ?? "", at: Date().timeIntervalSince1970)
        if map.count > 20000 { map.removeAll() }
        guard !saveQueued else { return }
        saveQueued = true
        Task { try? await Task.sleep(nanoseconds: 6_000_000_000); self.save() }
    }
    private func save() {
        saveQueued = false
        if let d = try? JSONEncoder().encode(map) { try? d.write(to: file, options: .atomic) }
    }
    private func acquire() async { if running < 2 { running += 1; return }; await withCheckedContinuation { waiters.append($0) } }
    private func release() { if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() } }
    private func json(_ s: String) async -> Any? {
        guard let u = URL(string: s), let (d, r) = try? await session.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    /// Okładka filmu (series = false) albo serialu.
    func poster(name: String, series: Bool) async -> String? {
        let key = (series ? "ps:" : "pm:") + name
        if let f = fresh(key) { return f }
        await acquire()
        defer { release() }
        if Task.isCancelled { return nil }
        if let f = fresh(key) { return f }
        let omdbKey = await MainActor.run { Store.shared.settings.omdbKey }
        let info = await MetaService.shared.artInfo(name: name, series: series, omdbKey: omdbKey)
        var u = info.poster
        if u == nil, series { u = await show(name: name, imdb: info.imdbId)?.image }
        set(key, u)
        dlog("okładki", "„\(cleanTitle(name).title)”: \(u == nil ? "brak okładki" : (info.poster != nil ? "okładka z OMDb" : "okładka z TVmaze"))")
        return u
    }

    /// Kadr odcinka (TVmaze). Pierwsze pytanie o serial pobiera kadry wszystkich jego odcinków.
    func episodeImage(series name: String, season: Int, episode: Int) async -> String? {
        let key = "e:\(name):\(season):\(episode)"
        if let f = fresh(key) { return f }
        await acquire()
        defer { release() }
        if Task.isCancelled { return nil }
        if let f = fresh(key) { return f }
        let omdbKey = await MainActor.run { Store.shared.settings.omdbKey }
        let info = await MetaService.shared.artInfo(name: name, series: true, omdbKey: omdbKey)
        guard let sh = await show(name: name, imdb: info.imdbId) else { set(key, nil); return nil }
        if let arr = await json("https://api.tvmaze.com/shows/\(sh.id)/episodes") as? [[String: Any]] {
            var n = 0
            for e in arr {
                guard let s = e["season"] as? Int, let num = e["number"] as? Int else { continue }
                let img = (e["image"] as? [String: Any])?["medium"] as? String
                set("e:\(name):\(s):\(num)", img); if img != nil { n += 1 }
            }
            dlog("okładki", "„\(cleanTitle(name).title)”: kadry odcinków z TVmaze – \(n) z \(arr.count)")
        }
        if map[key] == nil { set(key, nil) }
        return fresh(key) ?? nil
    }

    /// Serial w TVmaze: najpierw po numerze IMDb (pewne), potem po nazwie (z kontrolą roku, gdy go znamy).
    private func show(name: String, imdb: String?) async -> (id: Int, image: String?)? {
        let key = "tvm:" + name
        if let f = fresh(key) {
            guard let v = f, let bar = v.firstIndex(of: "|"), let id = Int(v[..<bar]) else { return nil }
            let img = String(v[v.index(after: bar)...])
            return (id, img.isEmpty ? nil : img)
        }
        var o: [String: Any]?
        if let i = imdb, i.hasPrefix("tt") { o = await json("https://api.tvmaze.com/lookup/shows?imdb=\(i)") as? [String: Any] }
        if o == nil {
            let (t, y) = cleanTitle(name)
            let q = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
            if let c = await json("https://api.tvmaze.com/singlesearch/shows?q=\(q)") as? [String: Any] {
                let py = (c["premiered"] as? String).flatMap { Int($0.prefix(4)) }
                if let y = y, let p = py, abs(p - y) > 1 { o = nil } else { o = c }
            }
        }
        guard let s = o, let id = s["id"] as? Int else { set(key, nil); return nil }
        let img = (s["image"] as? [String: Any])?["medium"] as? String
        set(key, "\(id)|\(img ?? "")")
        return (id, img)
    }
}

/// Adresy obrazków od dostawcy, które nie działają (żeby nie pytać o nie przy każdym przewinięciu).
final class ArtBad {
    static let shared = ArtBad()
    private var s: Set<String> = []
    private let lock = NSLock()
    func contains(_ u: String) -> Bool { lock.lock(); defer { lock.unlock() }; return s.contains(u) }
    func insert(_ u: String) { lock.lock(); s.insert(u); if s.count > 5000 { s.removeAll() }; lock.unlock() }
}

/// Obrazek okładki / kadru: najpierw od dostawcy, a gdy go nie ma albo nie działa – z ArtService.
/// kind: "m" film, "s" serial; season + episode = kadr odcinka.
struct ArtImage: View {
    let url: String?
    let name: String
    var kind: String? = nil
    var season: Int? = nil
    var episode: Int? = nil
    var maxPixel: CGFloat = 500
    @State private var img: UIImage?

    private func load(_ u: URL) async -> UIImage? {
        await withCheckedContinuation { c in ImageCache.shared.load(u, maxPixel: maxPixel) { c.resume(returning: $0) } }
    }

    var body: some View {
        Group {
            if let i = img { Image(uiImage: i).resizable().scaledToFill() } else { Color.clear }
        }
        .task(id: "\(url ?? "")|\(name)|\(season ?? -1)|\(episode ?? -1)") {
            if let s = url, !s.isEmpty, !ArtBad.shared.contains(s), let u = URL(string: s) {
                if let c = ImageCache.shared.cached(u) { img = c; return }
                img = nil
                if let i = await load(u) { if !Task.isCancelled { img = i }; return }
                if Task.isCancelled { return }
                ArtBad.shared.insert(s)
            } else { img = nil }
            guard let k = kind else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)   // przy szybkim przewijaniu nie szukamy okładek, które tylko mignęły
            if Task.isCancelled { return }
            let alt: String?
            if let s = season, let e = episode { alt = await ArtService.shared.episodeImage(series: name, season: s, episode: e) }
            else { alt = await ArtService.shared.poster(name: name, series: k == "s") }
            guard let a = alt, let u = URL(string: a), !Task.isCancelled else { return }
            if let i = await load(u), !Task.isCancelled { img = i }
        }
    }
}
