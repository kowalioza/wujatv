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
    var original: String?

    /// Oceny do pokazania: (serwis, ocena). Ocena od dostawcy listy tylko wtedy, gdy nie ma żadnej innej.
    func chips(provider: String?) -> [(String, String)] {
        var out: [(String, String)] = []
        if let i = imdb { out.append(("IMDb", i.replacingOccurrences(of: ".", with: ","))) }
        if let f = filmweb, f > 0 { out.append(("Filmweb", String(format: "%.1f", f).replacingOccurrences(of: ".", with: ","))) }
        if out.isEmpty, let r = provider, let v = Double(r), v > 0 { out.append(("Dostawca", String(format: "%.1f", v).replacingOccurrences(of: ".", with: ","))) }
        return out
    }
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

    private var omdbError: String?
    private var omdbErrorAt = Date.distantPast
    private var omdbLogged = ""
    private var lastOmdbKey = ""
    private func keyChanged(_ k: String?) {
        let n = MetaService.omdbClean(k ?? "")
        if n != lastOmdbKey { lastOmdbKey = n; omdbError = nil; cache.removeAll() }
        if omdbError != nil, Date().timeIntervalSince(omdbErrorAt) > 3600 { omdbError = nil }
    }

    /// Klucz OMDb to 8 znaków (litery a–f i cyfry). Gdy ktoś wklei cały odnośnik z e-maila, wyciągamy z niego sam klucz.
    static func omdbClean(_ raw: String) -> String {
        var k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = k.range(of: "apikey=", options: .caseInsensitive) { k = String(k[r.upperBound...]) }
        if let r = k.range(of: "&") { k = String(k[..<r.lowerBound]) }
        return k.filter { $0.isLetter || $0.isNumber }
    }

    /// Jedno zapytanie do OMDb. `error` = serwis odrzucił klucz albo limit; brak filmu to nie błąd.
    private func omdb(_ k: String, _ title: String, _ year: Int?, _ series: Bool) async -> (rating: String?, error: String?, poster: String?, id: String?) {
        let q = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? title
        var u = "https://www.omdbapi.com/?apikey=\(k)&t=\(q)&type=\(series ? "series" : "movie")"
        if let y = year { u += "&y=\(y)" }
        guard let url = URL(string: u) else { return (nil, nil, nil, nil) }
        var got: (Data, URLResponse)?
        for attempt in 0..<2 {   // jedna ponowna próba przy chwilowym błędzie sieci
            do { got = try await session.data(from: url); break }
            catch { if attempt == 1 { return (nil, "brak połączenia z omdbapi.com (\((error as NSError).code))", nil, nil) }; try? await Task.sleep(nanoseconds: 600_000_000) }
        }
        guard let (d, resp) = got else { return (nil, "brak połączenia z omdbapi.com", nil, nil) }
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200, (o["Response"] as? String) == "True" {
            let r = o["imdbRating"] as? String
            let pst = o["Poster"] as? String
            return ((r == nil || r == "N/A") ? nil : r, nil, (pst?.hasPrefix("http") == true) ? pst : nil, o["imdbID"] as? String)
        }
        let e = o["Error"] as? String ?? "HTTP \(code)"
        if e.lowercased().contains("not found") { return (nil, nil, nil, nil) }
        return (nil, e, nil, nil)
    }

    /// Sprawdzenie klucza z ustawień w przeglądarce.
    func testOmdb(_ raw: String) async -> String {
        let k = MetaService.omdbClean(raw)
        if k.isEmpty { return "Brak klucza OMDb." }
        let r = await omdb(k, "The Godfather", 1972, false)
        if let e = r.error {
            return "OMDb odmówił: \(e). Klucz po oczyszczeniu ma \(k.count) zn. (powinien mieć 8). Jeśli to „Invalid API key”, kliknij najpierw odnośnik aktywacyjny z e-maila od OMDb."
        }
        cache.removeAll(); omdbError = nil
        return "Klucz działa (ocena testowa IMDb: \(r.rating ?? "?"))."
    }

    // ograniczenie liczby równoczesnych zapytań (oceny na okładkach wczytują się przy przewijaniu)
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private func acquire() async { if running < 4 { running += 1; return }; await withCheckedContinuation { waiters.append($0) } }
    private func release() { if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() } }

    /// Same oceny (do okładek na listach): z pamięci urządzenia albo z serwisów, najwyżej 4 zapytania naraz.
    func ratings(name: String, series: Bool, omdbKey: String?) async -> RatingCache.R? {
        let key = (series ? "s:" : "m:") + name
        keyChanged(omdbKey)
        let want = !(omdbKey ?? "").isEmpty && omdbError == nil   // przy odrzuconym kluczu nie pytamy w kółko
        if let c = RatingCache.shared.get(key, wantImdb: want) { return c }
        await acquire()
        if Task.isCancelled { release(); return nil }
        if let c = RatingCache.shared.get(key, wantImdb: want) { release(); return c }
        _ = await lookup(name: name, series: series, omdbKey: omdbKey, full: false)
        release()
        return RatingCache.shared.get(key, wantImdb: want)
    }

    /// Okładka i numer IMDb z OMDb – przy okazji ocen, więc zwykle bez żadnego nowego zapytania.
    func artInfo(name: String, series: Bool, omdbKey: String?) async -> (poster: String?, imdbId: String?) {
        let key = (series ? "s:" : "m:") + name
        keyChanged(omdbKey)
        if let r = RatingCache.shared.raw(key), r.pc == true, Date().timeIntervalSince1970 - r.at < 30 * 86400 { return (r.poster, r.iid) }
        guard !MetaService.omdbClean(omdbKey ?? "").isEmpty, omdbError == nil else { return (nil, nil) }
        await acquire()
        if Task.isCancelled { release(); return (nil, nil) }
        if let r = RatingCache.shared.raw(key), r.pc == true { release(); return (r.poster, r.iid) }
        _ = await lookup(name: name, series: series, omdbKey: omdbKey, full: false)
        release()
        let r = RatingCache.shared.raw(key)
        return (r?.poster, r?.iid)
    }

    func get(name: String, series: Bool, omdbKey: String?) async -> ExtMeta {
        keyChanged(omdbKey)
        let key = (series ? "s:" : "m:") + name
        if let c = cache[key] { return c }
        var m = await lookup(name: name, series: series, omdbKey: omdbKey, full: true)
        // oceny, których tym razem nie udało się pobrać, bierzemy z pamięci (tej samej, z której korzystają okładki)
        if let r = RatingCache.shared.raw(key) {
            if m.imdb == nil { m.imdb = r.imdb }
            if m.filmweb == nil { m.filmweb = r.fw }
        }
        if Task.isCancelled { return m }
        cache[key] = m
        if cache.count > 400 { cache.removeAll() }
        return m
    }

    /// Opisy z Filmwebu mają znaczniki typu [person=140][/person] (odnośnik do osoby bez wpisanego nazwiska) albo [b]…[/b].
    /// Puste odnośniki uzupełniamy nazwiskiem / tytułem, resztę znaczników usuwamy.
    private func cleanPlot(_ raw: String) async -> String {
        var s = raw
        if let re = try? NSRegularExpression(pattern: #"\[(person|film|serial|title)=(\d+)\]\s*\[/\1\]"#) {
            let ns = s as NSString
            var done = 0
            for mt in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() where done < 8 {
                done += 1
                let kind = ns.substring(with: mt.range(at: 1)), id = ns.substring(with: mt.range(at: 2))
                let o = await json("https://www.filmweb.pl/api/v1/\(kind == "person" ? "person" : "title")/\(id)/info") as? [String: Any]
                let name = (o?[kind == "person" ? "name" : "title"] as? String) ?? ""
                s = (s as NSString).replacingCharacters(in: mt.range, with: name)
            }
        }
        s = s.replacingOccurrences(of: #"\[/?[a-zA-Z]+(=[^\]]*)?\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression).replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func lookup(name: String, series: Bool, omdbKey: String?, full: Bool) async -> ExtMeta {
        let key = (series ? "s:" : "m:") + name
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
                        pick = id; m.title = info["title"] as? String; m.original = info["originalTitle"] as? String; break
                    }
                } else { pick = id; break }
            }
            if pick == nil, year != nil, cand.count == 1 { pick = cand.first?["id"] as? Int }
            // tytuł oryginalny jest potrzebny do oceny IMDb (nazwy od dostawcy bywają polskie)
            if let id = pick, m.original == nil, !MetaService.omdbClean(omdbKey ?? "").isEmpty,
               let info = await json("https://www.filmweb.pl/api/v1/title/\(id)/info") as? [String: Any] {
                m.title = m.title ?? info["title"] as? String; m.original = info["originalTitle"] as? String
            }
            if let id = pick {
                if full {
                    async let r = json("https://www.filmweb.pl/api/v1/film/\(id)/rating")
                    async let d = json("https://www.filmweb.pl/api/v1/film/\(id)/description")
                    if let rr = await r as? [String: Any] { m.filmweb = rr["rate"] as? Double; m.filmwebVotes = rr["count"] as? Int }
                    var syn = (await d as? [String: Any])?["synopsis"] as? String ?? ""
                    // Krótki opis główny (zdarza się 1–2 zdania): Filmweb ma zwykle kilka opisów – bierzemy najdłuższy polski,
                    // ale nie dłuższy niż ok. 1500 znaków (dłuższe bywają streszczeniem całej fabuły).
                    if syn.count < 350, let all = await json("https://www.filmweb.pl/api/v1/film/\(id)/descriptions") as? [[String: Any]] {
                        let longer = all.filter { ($0["locale"] as? String ?? "pl_PL").hasPrefix("pl") }
                            .compactMap { $0["synopsis"] as? String }.filter { $0.count > syn.count && $0.count <= 1500 }
                            .max { $0.count < $1.count }
                        if let l = longer { syn = l }
                    }
                    if !syn.isEmpty { m.plot = await cleanPlot(syn) }
                } else if let rr = await json("https://www.filmweb.pl/api/v1/film/\(id)/rating") as? [String: Any] {
                    m.filmweb = rr["rate"] as? Double; m.filmwebVotes = rr["count"] as? Int
                }
            }
        }
        var omdbAnswered = false
        var poster: String?, iid: String?
        let k = MetaService.omdbClean(omdbKey ?? "")
        if !k.isEmpty, omdbError == nil {
            // tytuł oryginalny (z Filmwebu) trafia w IMDb częściej niż nazwa od dostawcy
            var names: [String] = []
            for t in [m.original, title, m.title].compactMap({ $0 }) where !names.contains(t) { names.append(t) }
            search: for t in names {
                let years: [Int?] = year != nil ? [year, nil] : [nil]
                for y in years {
                    let r = await omdb(k, t, y, series)
                    if let e = r.error {
                        // trwała odmowa (zły klucz, wyczerpany limit dzienny) wstrzymuje pytania na godzinę; chwilowy brak połączenia – nie
                        if !e.hasPrefix("brak połączenia") { omdbError = e; omdbErrorAt = Date() }
                        if omdbLogged != e { omdbLogged = e; dlog("opisy", "OMDb (oceny IMDb): \(e)") }
                        break search
                    }
                    omdbAnswered = true
                    if poster == nil { poster = r.poster }
                    if iid == nil { iid = r.id }
                    if let v = r.rating { m.imdb = v; break search }
                }
            }
        }
        // przerwane wczytywanie (np. pilot przeskoczył na inny tytuł) nie może nadpisać zapamiętanych ocen pustymi
        if Task.isCancelled { return m }
        RatingCache.shared.put(key, RatingCache.R(fw: m.filmweb, imdb: m.imdb, at: Date().timeIntervalSince1970, hadKey: omdbAnswered,
                                                  poster: poster, iid: iid, pc: omdbAnswered ? true : nil))
        if full { dlog("opisy", "„\(title)”\(year.map { " (\($0))" } ?? ""): Filmweb \(m.filmweb.map { String(format: "%.1f", $0) } ?? "brak"), IMDb \(m.imdb ?? "brak"), polski opis: \(m.plot != nil)") }
        return m
    }
}

/// Oceny zapamiętane na urządzeniu (14 dni; brak oceny – 2 dni), żeby okładki nie pytały serwisów za każdym razem.
final class RatingCache {
    static let shared = RatingCache()
    struct R: Codable {
        var fw: Double?; var imdb: String?; var at: Double; var hadKey: Bool?
        /// okładka i numer IMDb z OMDb (pc = już sprawdzone)
        var poster: String? = nil; var iid: String? = nil; var pc: Bool? = nil
        var chips: [(String, String)] {
            var out: [(String, String)] = []
            if let i = imdb { out.append(("IMDb", i.replacingOccurrences(of: ".", with: ","))) }
            if let f = fw, f > 0 { out.append(("Filmweb", String(format: "%.1f", f).replacingOccurrences(of: ".", with: ","))) }
            return out
        }
    }
    private var d: [String: R] = [:]
    private let lock = NSLock()
    private var saveQueued = false
    private var file: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("oceny2.json") }
    init() { if let x = try? Data(contentsOf: file), let v = try? JSONDecoder().decode([String: R].self, from: x) { d = v } }

    func get(_ k: String, wantImdb: Bool) -> R? {
        lock.lock(); defer { lock.unlock() }
        guard let r = d[k] else { return nil }
        let age = Date().timeIntervalSince1970 - r.at
        if age > 14 * 86400 || (r.fw == nil && r.imdb == nil && age > 2 * 86400) { return nil }
        if wantImdb && r.imdb == nil && (r.hadKey != true || age > 2 * 86400) { return nil }   // klucz OMDb wpisano później – pytamy jeszcze raz
        return r
    }
    /// wpis bez warunków ważności ocen (do okładek)
    func raw(_ k: String) -> R? { lock.lock(); defer { lock.unlock() }; return d[k] }
    func put(_ k: String, _ r: R) {
        lock.lock()
        if d.count > 6000 { d.removeAll() }
        d[k] = r
        let queue = !saveQueued; saveQueued = true
        lock.unlock()
        if queue {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8) { [self] in
                lock.lock(); let copy = d; saveQueued = false; lock.unlock()
                if let x = try? JSONEncoder().encode(copy) { try? x.write(to: file) }
            }
        }
    }
}

// MARK: - Napisy z OpenSubtitles (wymaga własnego klucza API; konto zwiększa dzienny limit pobrań)

struct SubResult { let cues: [Cue]; let release: String; let how: String; let sure: Bool }

actor SubsService {
    static let shared = SubsService()
    private var token: String?
    private var tokenFor = ""
    private var loginFailed = ""          // dane, dla których logowanie się nie powiodło – nie ponawiamy (limit prób po stronie serwisu)
    private var hashes: [URL: String] = [:]
    private var hashTried: Set<URL> = []
    private var tried: [String: Set<Int>] = [:]
    private let base = "https://api.opensubtitles.com/api/v1"

    private var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("napisy", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func req(_ path: String, key: String, method: String = "GET", body: [String: Any]? = nil, auth: Bool = false) async -> [String: Any]? {
        guard let u = URL(string: base + path) else { return nil }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "Api-Key")
        r.setValue("BynioTV v\(appVersion)", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let b = body { r.httpBody = try? JSONSerialization.data(withJSONObject: b); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if auth, let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { dlog("napisy", "brak połączenia z OpenSubtitles"); return nil }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        if code >= 300 { dlog("napisy", "OpenSubtitles \(path.prefix(20)): HTTP \(code) \(o?["message"] ?? "")"); return nil }
        return o
    }

    /// Skrót pliku wg OpenSubtitles: rozmiar + suma 64 KB z początku i końca. Liczony PRZED startem filmu,
    /// osobnym połączeniem zamykanym od razu – żeby nie zajmować limitu połączeń u dostawcy w trakcie odtwarzania.
    func prepareHash(_ url: URL) async {
        if hashes[url] != nil || hashTried.contains(url) { return }
        hashTried.insert(url)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4; cfg.timeoutIntervalForResource = 6
        let ses = URLSession(configuration: cfg)
        defer { ses.invalidateAndCancel() }
        func part(_ range: String) async -> (Data, Int64)? {
            var r = URLRequest(url: url)
            r.setValue(range, forHTTPHeaderField: "Range"); r.setValue(playerUserAgent, forHTTPHeaderField: "User-Agent"); r.setValue("close", forHTTPHeaderField: "Connection")
            guard let (d, resp) = try? await ses.data(for: r), let h = resp as? HTTPURLResponse, h.statusCode == 206 else { return nil }
            let total = (h.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap { Int64($0) } ?? 0
            return (d, total)
        }
        guard let (a, size) = await part("bytes=0-65535"), size > 131072, a.count == 65536,
              let (b, _) = await part("bytes=\(size - 65536)-\(size - 1)"), b.count == 65536 else {
            dlog("napisy", "nie udało się policzyć skrótu pliku (serwer nie podał fragmentów) – dobór napisów po tytule"); return
        }
        var h = UInt64(bitPattern: size)
        for d in [a, b] { d.withUnsafeBytes { p in for i in 0..<8192 { h = h &+ UInt64(littleEndian: p.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) } } }
        hashes[url] = String(format: "%016llx", h)
        dlog("napisy", "skrót pliku policzony (rozmiar \(size / 1_048_576) MB)")
    }

    private struct Cand { let fid: Int; let release: String; let hash: Bool; let dl: Int; let ai: Bool; let titles: [String]; let lang: String }

    private func cands(_ o: [String: Any]?) -> [Cand] {
        guard let data = o?["data"] as? [[String: Any]] else { return [] }
        return data.compactMap { x in
            let a = x["attributes"] as? [String: Any] ?? [:]
            guard let fid = (a["files"] as? [[String: Any]])?.first?["file_id"] as? Int else { return nil }
            let fd = a["feature_details"] as? [String: Any] ?? [:]
            return Cand(fid: fid, release: a["release"] as? String ?? "", hash: a["moviehash_match"] as? Bool ?? false, dl: a["download_count"] as? Int ?? 0,
                        ai: (a["ai_translated"] as? Bool ?? false) || (a["machine_translated"] as? Bool ?? false),
                        titles: ["title", "movie_name", "parent_title"].compactMap { fd[$0] as? String }, lang: a["language"] as? String ?? "")
        }
    }

    private func norm(_ s: String) -> String { fold(s).lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Czy kandydat dotyczy tego samego tytułu (serwis wyszukuje „podobne”, więc bez tej kontroli trafiały się napisy do innego filmu).
    private func titleOK(_ c: Cand, _ wanted: [String]) -> Bool {
        if c.titles.isEmpty { return true }   // serwis nie podał tytułu – nie mamy jak sprawdzić
        let cs = c.titles.map(norm)
        for w in wanted.map(norm) where !w.isEmpty {
            for t in cs { if t == w || (w.count >= 5 && t.contains(w)) || (t.count >= 5 && w.contains(t)) { return true } }
        }
        return false
    }

    private func download(_ fid: Int, key: String, user: String, pass: String) async -> Data? {
        let cred = user + "\n" + pass
        if !user.isEmpty, token == nil || tokenFor != cred, loginFailed != cred {
            if let l = await req("/login", key: key, method: "POST", body: ["username": user, "password": pass]), let t = l["token"] as? String {
                token = t; tokenFor = cred
            } else {
                loginFailed = cred; token = nil
                dlog("napisy", "logowanie do OpenSubtitles nieudane – pobieram bez konta (mniejszy dzienny limit). W ustawieniach wpisz NAZWĘ UŻYTKOWNIKA z opensubtitles.com (nie adres e-mail) i hasło.")
            }
        }
        guard let dl = await req("/download", key: key, method: "POST", body: ["file_id": fid, "sub_format": "srt"], auth: token != nil), let link = dl["link"] as? String, let lu = URL(string: link),
              let (srt, _) = try? await URLSession.shared.data(from: lu), srt.count > 50 else { return nil }
        dlog("napisy", "pobrano plik napisów (pozostało pobrań dziś: \(dl["remaining"] ?? "?"))")
        return srt
    }

    /// Próba logowania z ustawień w przeglądarce: zwraca odpowiedź serwisu słowami (bez hasła).
    func testLogin(key: String, user: String, pass: String) async -> String {
        guard !key.isEmpty else { return "Brak klucza API OpenSubtitles." }
        guard !user.isEmpty else { return "Brak nazwy użytkownika." }
        guard let u = URL(string: base + "/login") else { return "błąd adresu" }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"; r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "Api-Key")
        r.setValue("BynioTV v\(appVersion)", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["username": user, "password": pass])
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return "Brak połączenia Apple TV z api.opensubtitles.com." }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        let seen = "Aplikacja wysłała: nazwa użytkownika \(user.count) zn., hasło \(pass.count) zn., klucz API \(key.count) zn."
        if code == 200, let t = o?["token"] as? String {
            token = t; tokenFor = user + "\n" + pass; loginFailed = ""
            let ui = o?["user"] as? [String: Any] ?? [:]
            dlog("napisy", "logowanie do OpenSubtitles udane")
            return "Zalogowano. Dzienny limit pobrań: \(ui["allowed_downloads"] ?? "?"), poziom konta: \(ui["level"] ?? "?")."
        }
        dlog("napisy", "test logowania do OpenSubtitles: HTTP \(code) \(o?["message"] ?? "")")
        return "Serwis odmówił: HTTP \(code) – \(o?["message"] ?? String(data: d.prefix(200), encoding: .utf8) ?? "brak treści"). \(seen)"
    }

    /// `next` = użytkownik prosi o inne napisy niż dotychczas dobrane.
    func fetch(cacheKey: String, name: String, alt: [String], url: URL, season: Int?, episode: Int?, duration: Double,
               key: String, user: String, pass: String, next: Bool, force: Bool) async -> SubResult? {
        let file = dir.appendingPathComponent(cacheKey + ".srt"), note = dir.appendingPathComponent(cacheKey + ".txt")
        if !next, let d = try? Data(contentsOf: file) {
            let c = Srt.parse(d)
            if c.count > 5 {
                let n = (try? String(contentsOf: note, encoding: .utf8))?.split(separator: "\n", maxSplits: 1).map(String.init) ?? []
                dlog("napisy", "napisy z pamięci urządzenia (dobrane wcześniej)")
                return SubResult(cues: c, release: n.count > 1 ? n[1] : "", how: n.first ?? "dobrane wcześniej", sure: true)
            }
        }
        guard !key.isEmpty else { return nil }
        let (title, year) = cleanTitle(name)
        let wanted = [title] + alt
        let hash = hashes[url]
        var q = "/subtitles?languages=pl"
        if let h = hash { q += "&moviehash=\(h)" }
        q += "&query=" + (title.lowercased().addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        if let s = season { q += "&season_number=\(s)" }
        if let e = episode { q += "&episode_number=\(e)" }
        if let y = year, season == nil { q += "&year=\(y)" }
        let all = cands(await req(q, key: key))
        let skip = tried[cacheKey] ?? []
        var list = all.filter { !skip.contains($0.fid) && ($0.hash || titleOK($0, wanted)) }
        var unsure = false
        if list.isEmpty, force {   // ręczne żądanie: bierzemy najlepsze trafienie, ale oznaczamy jako niepewne
            list = all.filter { !skip.contains($0.fid) }; unsure = true
        }
        list.sort { a, b in
            if a.hash != b.hash { return a.hash }
            if a.ai != b.ai { return !a.ai }
            return a.dl > b.dl
        }
        guard let best = list.first else {
            dlog("napisy", "brak pewnych polskich napisów dla „\(title)” (trafień w serwisie: \(all.count)\(all.first.map { ", pierwsze dotyczy: \($0.titles.first ?? "?")" } ?? ""))")
            return nil
        }
        tried[cacheKey, default: []].insert(best.fid)
        guard let raw = await download(best.fid, key: key, user: user, pass: pass) else { return nil }
        var cues = Srt.parse(raw)
        guard cues.count > 5 else { dlog("napisy", "pobrany plik napisów jest pusty lub w nieznanym formacie"); return nil }
        var how = "", sure = false
        if best.hash {
            how = "dokładnie do tego pliku"; sure = true
        } else {
            // automatyczne dopasowanie: wzorcem są napisy w innym języku pasujące dokładnie do tego pliku
            var fix: SubSync.Fix?
            if let h = hash {
                let refs = cands(await req("/subtitles?languages=en&moviehash=\(h)", key: key)).filter { $0.hash }.sorted { $0.dl > $1.dl }
                if let r = refs.first, let rd = await download(r.fid, key: key, user: user, pass: pass) {
                    let rc = Srt.parse(rd)
                    fix = SubSync.align(ref: rc, target: cues)
                    if let f = fix {
                        dlog("napisy", String(format: "dopasowanie do wzorca (napisy EN zgodne z plikiem): przesunięcie %+.1f s, tempo ×%.4f, zgodność %.0f%%, pewność ×%.2f – %@", f.offset, f.scale, f.overlap * 100, f.ratio, f.confident ? "zastosowano" : "za słaba, pominięto"))
                    }
                } else { dlog("napisy", "brak wzorca do automatycznego dopasowania (serwis nie zna napisów pasujących dokładnie do tego pliku)") }
            }
            if let f = fix, f.confident {
                cues = SubSync.apply(cues, scale: f.scale, offset: f.offset)
                how = String(format: "dopasowane automatycznie (%+.1f s)", f.offset); sure = true
            } else {
                let r = SubSync.fitToDuration(cues, duration: duration)
                cues = r.cues
                how = unsure ? "niepewne – inny tytuł w serwisie" : (r.scale != 1 ? "po tytule, poprawione tempo" : "po tytule")
                if r.scale != 1 { dlog("napisy", String(format: "napisy dłuższe niż film – poprawiono tempo ×%.4f", r.scale)) }
            }
        }
        try? Srt.write(cues).write(to: file)
        try? (how + "\n" + best.release).write(to: note, atomically: true, encoding: .utf8)
        dlog("napisy", "polskie napisy „\(best.release)” – \(how); kwestii: \(cues.count)")
        return SubResult(cues: cues, release: best.release, how: how, sure: sure)
    }
}
