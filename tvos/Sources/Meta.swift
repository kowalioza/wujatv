import Foundation

/// Oczyszczenie nazwy od dostawcy: „4K-NF - The Mosquito Bowl (2026)” → („The Mosquito Bowl”, 2026).
func cleanTitle(_ raw: String) -> (title: String, year: Int?) {
    var s = raw
    var year: Int?
    if let r = s.range(of: #"[\(\[]\s*(19|20)\d{2}\s*[\)\]]"#, options: .regularExpression) {
        year = Int(s[r].filter { $0.isNumber })
        s.removeSubrange(r)
    }
    // przedrostki typu „PL - ”, „4K-NF - ”, „EN| ”
    if let r = s.range(of: #"^\s*[A-Z0-9+\-]{2,8}\s*(\||:| - )\s*"#, options: .regularExpression) { s.removeSubrange(r) }
    for pat in [#"[\(\[][^\)\]]*[\)\]]"#, #"\b(4K|UHD|FHD|HD|HDR|HEVC|LEKTOR|NAPISY|DUBBING|PL|MULTI)\b"#] {
        s = s.replacingOccurrences(of: pat, with: " ", options: .regularExpression)
    }
    s = s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " -|:."))
    return (s.isEmpty ? raw : s, year)
}

struct ExtMeta {
    var plot: String?
    var filmweb: Double?
    var filmwebVotes: Int?
    var imdb: String?
    var title: String?
}

/// Polski opis i ocena z Filmwebu (publiczne adresy używane przez stronę filmweb.pl – bez klucza; to nie jest
/// oficjalne API, więc może kiedyś przestać działać) oraz ocena IMDb przez OMDb (wymaga własnego klucza).
actor MetaService {
    static let shared = MetaService()
    private var cache: [String: ExtMeta] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 10
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (AppleTV) WujaTV", "Accept": "application/json", "x-locale": "pl_PL"]
        return URLSession(configuration: c)
    }()

    private func json(_ url: String) async -> Any? {
        guard let u = URL(string: url), let (d, r) = try? await session.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    func get(name: String, series: Bool, omdbKey: String?) async -> ExtMeta {
        let key = (series ? "s:" : "m:") + name
        if let c = cache[key] { return c }
        let (title, year) = cleanTitle(name)
        var m = ExtMeta()
        let q = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title
        if let o = await json("https://www.filmweb.pl/api/v1/live/search?query=\(q)&pageSize=6") as? [String: Any], let hits = o["searchHits"] as? [[String: Any]] {
            let want = series ? "serial" : "film"
            let cand = hits.filter { ($0["type"] as? String) == want }.prefix(3)
            var pick: Int?
            for h in cand {
                guard let id = h["id"] as? Int else { continue }
                if let y = year {
                    if let info = await json("https://www.filmweb.pl/api/v1/title/\(id)/info") as? [String: Any], let fy = info["year"] as? Int, abs(fy - y) <= 1 {
                        pick = id; m.title = info["title"] as? String; break
                    }
                } else { pick = id; break }
            }
            if pick == nil, year != nil, cand.count == 1 { pick = cand.first?["id"] as? Int }
            if let id = pick {
                async let r = json("https://www.filmweb.pl/api/v1/film/\(id)/rating")
                async let d = json("https://www.filmweb.pl/api/v1/film/\(id)/description")
                if let rr = await r as? [String: Any] { m.filmweb = rr["rate"] as? Double; m.filmwebVotes = rr["count"] as? Int }
                if let dd = await d as? [String: Any], let s = dd["synopsis"] as? String, !s.isEmpty { m.plot = s }
            }
        }
        if let k = omdbKey, !k.isEmpty {
            var u = "https://www.omdbapi.com/?apikey=\(k)&t=\(q)&type=\(series ? "series" : "movie")"
            if let y = year { u += "&y=\(y)" }
            if let o = await json(u) as? [String: Any], let r = o["imdbRating"] as? String, r != "N/A" { m.imdb = r }
        }
        cache[key] = m
        if cache.count > 400 { cache.removeAll() }
        dlog("opisy", "„\(title)”\(year.map { " (\($0))" } ?? ""): Filmweb \(m.filmweb.map { String(format: "%.1f", $0) } ?? "brak"), IMDb \(m.imdb ?? "brak"), polski opis: \(m.plot != nil)")
        return m
    }
}

// MARK: - Napisy z OpenSubtitles (wymaga własnego klucza API i konta – wpisywane w ustawieniach z przeglądarki)

struct SubResult { let path: URL; let release: String; let hashMatch: Bool }

actor SubsService {
    static let shared = SubsService()
    private var token: String?
    private var tokenFor = ""
    private let base = "https://api.opensubtitles.com/api/v1"

    private func req(_ path: String, key: String, method: String = "GET", body: [String: Any]? = nil, auth: Bool = false) async -> [String: Any]? {
        guard let u = URL(string: base + path) else { return nil }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "Api-Key")
        r.setValue("WujaTV v\(appVersion)", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let b = body { r.httpBody = try? JSONSerialization.data(withJSONObject: b); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if auth, let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { dlog("napisy", "brak połączenia z OpenSubtitles"); return nil }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        if code >= 300 { dlog("napisy", "OpenSubtitles \(path.prefix(20)): HTTP \(code) \(o?["message"] ?? "")"); return nil }
        return o
    }

    /// Skrót pliku wg OpenSubtitles: rozmiar + suma 64 KB z początku i końca (dokładne dopasowanie = napisy zsynchronizowane).
    private func movieHash(_ url: URL) async -> (String, Int64)? {
        func part(_ range: String) async -> (Data, Int64)? {
            var r = URLRequest(url: url); r.setValue(range, forHTTPHeaderField: "Range"); r.setValue(playerUserAgent, forHTTPHeaderField: "User-Agent"); r.timeoutInterval = 12
            guard let (d, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse, h.statusCode == 206 else { return nil }
            let total = (h.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap { Int64($0) } ?? 0
            return (d, total)
        }
        guard let (a, size) = await part("bytes=0-65535"), size > 131072, a.count == 65536,
              let (b, _) = await part("bytes=\(size - 65536)-\(size - 1)"), b.count == 65536 else { return nil }
        var h = UInt64(size)
        for d in [a, b] { d.withUnsafeBytes { p in for i in 0..<8192 { h = h &+ UInt64(littleEndian: p.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) } } }
        return (String(format: "%016llx", h), size)
    }

    func fetch(name: String, url: URL, season: Int? = nil, episode: Int? = nil, key: String, user: String, pass: String, lang: String = "pl") async -> SubResult? {
        guard !key.isEmpty else { return nil }
        let (title, year) = cleanTitle(name)
        var q = "/subtitles?languages=\(lang)&query=" + (title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        if let y = year, season == nil { q += "&year=\(y)" }
        if let s = season { q += "&season_number=\(s)" }
        if let e = episode { q += "&episode_number=\(e)" }
        let hash = await movieHash(url)
        if let h = hash { q += "&moviehash=\(h.0)" }
        guard let o = await req(q, key: key), let data = o["data"] as? [[String: Any]], !data.isEmpty else { dlog("napisy", "brak polskich napisów dla „\(title)”"); return nil }
        func attr(_ x: [String: Any]) -> [String: Any] { x["attributes"] as? [String: Any] ?? [:] }
        let sorted = data.sorted { a, b in
            let (x, y) = (attr(a), attr(b))
            let (hx, hy) = (x["moviehash_match"] as? Bool ?? false, y["moviehash_match"] as? Bool ?? false)
            if hx != hy { return hx }
            return (x["download_count"] as? Int ?? 0) > (y["download_count"] as? Int ?? 0)
        }
        guard let best = sorted.first, let fid = (attr(best)["files"] as? [[String: Any]])?.first?["file_id"] as? Int else { return nil }
        if !user.isEmpty, token == nil || tokenFor != user {
            if let l = await req("/login", key: key, method: "POST", body: ["username": user, "password": pass]) { token = l["token"] as? String; tokenFor = user }
        }
        guard let dl = await req("/download", key: key, method: "POST", body: ["file_id": fid, "sub_format": "srt"], auth: true), let link = dl["link"] as? String, let lu = URL(string: link),
              let (srt, _) = try? await URLSession.shared.data(from: lu), srt.count > 50 else { return nil }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("napisy-\(fid).srt")
        try? srt.write(to: path)
        let hm = attr(best)["moviehash_match"] as? Bool ?? false
        let rel = attr(best)["release"] as? String ?? ""
        dlog("napisy", "pobrano polskie napisy „\(rel)” (\(hm ? "dokładne dopasowanie do pliku" : "dopasowanie po tytule"); pozostało pobrań dziś: \(dl["remaining"] ?? "?"))")
        return SubResult(path: path, release: rel, hashMatch: hm)
    }
}
