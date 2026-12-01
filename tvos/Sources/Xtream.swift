import Foundation

struct Category: Identifiable, Hashable, Codable {
    let id: String
    let name: String
}

struct Channel: Identifiable, Hashable, Codable {
    let id: Int
    let num: Int
    let name: String
    let icon: String?
    let catId: String
    let epgId: String?
    var key: String { "\(Store.shared.currentId ?? "-"):\(id)" }
}

struct Movie: Identifiable, Hashable {
    let id: Int
    let name: String
    let icon: String?
    let catId: String
    let ext: String
    let rating: String?
    var added: Double = 0
}

struct VodInfo {
    var plot = "", genre = "", duration = "", year = "", director = "", cast = "", backdrop: String?
}

struct Series: Identifiable, Hashable {
    let id: Int
    let name: String
    let icon: String?
    let catId: String
    let plot: String?
    var rating: String? = nil
    var modified: Double = 0
}

struct Episode: Identifiable, Hashable {
    let id: String
    let title: String
    let ext: String
    let season: Int
    let num: Int
    let plot: String?
    /// kadr odcinka od dostawcy (bywa pusty) i długość w sekundach
    var image: String? = nil
    var secs: Int? = nil
}

struct EpgItem: Hashable {
    let title: String
    let start: Date
    let end: Date
}

enum XtreamError: LocalizedError {
    case badServer, http(Int), auth, format
    var errorDescription: String? {
        switch self {
        case .badServer: return "Nieprawidłowy adres serwera"
        case .http(let c): return "Serwer odpowiedział błędem HTTP \(c)"
        case .auth: return "Serwer odrzucił login lub hasło"
        case .format: return "Nieoczekiwana odpowiedź serwera"
        }
    }
}

// Pola z Xtream bywają liczbami albo tekstem – pomocnicze odczyty.
private func str(_ v: Any?) -> String? {
    switch v {
    case let s as String: return s.isEmpty ? nil : s
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
}
private func int(_ v: Any?) -> Int? {
    switch v {
    case let n as NSNumber: return n.intValue
    case let s as String: return Int(s)
    default: return nil
    }
}

struct Xtream {
    let p: Profile
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 25
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*"]
        return URLSession(configuration: c)
    }()

    var base: String {
        var s = p.server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
    private var u: String { p.user.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.user }
    private var pw: String { p.pass.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.pass }

    func api(_ action: String?, _ extra: [String: String] = [:]) async throws -> Any {
        guard var c = URLComponents(string: base + "/player_api.php") else { throw XtreamError.badServer }
        var q = [URLQueryItem(name: "username", value: p.user), URLQueryItem(name: "password", value: p.pass)]
        if let a = action { q.append(URLQueryItem(name: "action", value: a)) }
        extra.forEach { q.append(URLQueryItem(name: $0.key, value: $0.value)) }
        c.queryItems = q
        guard let url = c.url else { throw XtreamError.badServer }
        let (data, resp) = try await Xtream.session.data(from: url)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw XtreamError.http(h.statusCode) }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    func login() async throws -> [String: Any] {
        guard let o = try await api(nil) as? [String: Any], let ui = o["user_info"] as? [String: Any] else { throw XtreamError.format }
        if int(ui["auth"]) == 0 { throw XtreamError.auth }
        return ui
    }

    func categories(_ sec: String) async throws -> [Category] {
        let action = sec == "live" ? "get_live_categories" : sec == "vod" ? "get_vod_categories" : "get_series_categories"
        guard let arr = try await api(action) as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let id = str(d["category_id"]) else { return nil }
            return Category(id: id, name: str(d["category_name"]) ?? "?")
        }
    }

    func liveStreams() async throws -> [Channel] {
        guard let arr = try await api("get_live_streams") as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let id = int(d["stream_id"]) else { return nil }
            return Channel(id: id, num: int(d["num"]) ?? 0, name: str(d["name"]) ?? "Kanał \(id)", icon: str(d["stream_icon"]),
                           catId: str(d["category_id"]) ?? "", epgId: str(d["epg_channel_id"]))
        }
    }

    func movies() async throws -> [Movie] {
        guard let arr = try await api("get_vod_streams") as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let id = int(d["stream_id"]) else { return nil }
            return Movie(id: id, name: str(d["name"]) ?? "Film \(id)", icon: str(d["stream_icon"]), catId: str(d["category_id"]) ?? "",
                         ext: str(d["container_extension"]) ?? "mp4", rating: str(d["rating"]), added: Double(str(d["added"]) ?? "") ?? 0)
        }
    }

    func series() async throws -> [Series] {
        guard let arr = try await api("get_series") as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let id = int(d["series_id"]) else { return nil }
            return Series(id: id, name: str(d["name"]) ?? "Serial \(id)", icon: str(d["cover"]), catId: str(d["category_id"]) ?? "", plot: str(d["plot"]),
                          rating: str(d["rating"]), modified: Double(str(d["last_modified"]) ?? "") ?? 0)
        }
    }

    func episodes(_ seriesId: Int) async throws -> [Episode] {
        guard let o = try await api("get_series_info", ["series_id": String(seriesId)]) as? [String: Any] else { return [] }
        var out: [Episode] = []
        if let eps = o["episodes"] as? [String: Any] {
            for (s, v) in eps {
                for e in (v as? [[String: Any]]) ?? [] {
                    guard let id = str(e["id"]) else { continue }
                    let info = e["info"] as? [String: Any]
                    out.append(Episode(id: id, title: str(e["title"]) ?? "Odcinek", ext: str(e["container_extension"]) ?? "mp4",
                                       season: int(e["season"]) ?? Int(s) ?? 1, num: int(e["episode_num"]) ?? 0, plot: str(info?["plot"]),
                                       image: str(info?["movie_image"]) ?? str(info?["cover_big"]), secs: int(info?["duration_secs"])))
                }
            }
        }
        return out.sorted { ($0.season, $0.num) < ($1.season, $1.num) }
    }

    func vodInfo(_ id: Int) async -> VodInfo {
        var v = VodInfo()
        guard let o = try? await api("get_vod_info", ["vod_id": String(id)]) as? [String: Any], let i = o["info"] as? [String: Any] else { return v }
        v.plot = str(i["plot"]) ?? str(i["description"]) ?? ""
        v.genre = str(i["genre"]) ?? ""
        v.duration = str(i["duration"]) ?? ""
        v.year = str(i["releasedate"]).map { String($0.prefix(4)) } ?? str(i["year"]) ?? ""
        v.director = str(i["director"]) ?? ""
        v.cast = str(i["cast"]) ?? str(i["actors"]) ?? ""
        if let b = i["backdrop_path"] as? [Any], let f = b.first as? String { v.backdrop = f } else { v.backdrop = str(i["cover_big"]) ?? str(i["movie_image"]) }
        return v
    }

    func shortEpg(_ streamId: Int, limit: Int = 3) async -> [EpgItem] {
        guard let o = try? await api("get_short_epg", ["stream_id": String(streamId), "limit": String(limit)]) as? [String: Any],
              let l = o["epg_listings"] as? [[String: Any]] else { return [] }
        func b64(_ s: String?) -> String {
            guard let s = s, let d = Data(base64Encoded: s), let t = String(data: d, encoding: .utf8) else { return s ?? "" }
            return t
        }
        return l.compactMap { e in
            guard let st = Double(str(e["start_timestamp"]) ?? ""), let en = Double(str(e["stop_timestamp"]) ?? "") else { return nil }
            return EpgItem(title: b64(str(e["title"])), start: Date(timeIntervalSince1970: st), end: Date(timeIntervalSince1970: en))
        }.filter { $0.end > Date() }
    }

    func liveURL(_ id: Int) -> URL { URL(string: "\(base)/live/\(u)/\(pw)/\(id).ts")! }
    func movieURL(_ m: Movie) -> URL { URL(string: "\(base)/movie/\(u)/\(pw)/\(m.id).\(m.ext)")! }
    func episodeURL(_ e: Episode) -> URL { URL(string: "\(base)/series/\(u)/\(pw)/\(e.id).\(e.ext)")! }
}

let playerUserAgent = "VLC/3.0.21 LibVLC/3.0.21"
let appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
let appBuild: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

/// Klucz do grupowania tych samych kanałów z różnych źródeł (zapasowe źródła) – jak ALT.key w wersji Windows.
func altKey(_ name: String) -> String {
    var s = name.lowercased()
    if let r = s.range(of: #"^\s*[a-z]{2,4}\s*[|:\-]\s*"#, options: .regularExpression) { s.removeSubrange(r) }
    for pat in [#"\b(fhd|uhd|hd|sd|4k|hevc|h265|1080p?|720p?|50fps|backup|bk|alt|vip|raw)\b"#, #"[\(\[].*?[\)\]]"#, #"[^a-z0-9ąćęłńóśźż+]+"#] {
        s = s.replacingOccurrences(of: pat, with: " ", options: .regularExpression)
    }
    return s.split(separator: " ").joined(separator: " ")
}
