import Foundation

/// Zewnętrzny program TV (pliki XMLTV) dla kanałów, którym dostawca nie daje programu.
/// Polska: epg.ovh. Inne kraje: zbiory epgshare01 – pobierane dopiero wtedy, gdy włączony zostanie kanał z danego kraju
/// bez programu od dostawcy. Każdy zbiór jest pobierany najwyżej raz na 12 godzin, w tle; zostaje z niego najbliższa doba.
/// Kanał jest dopasowywany po identyfikatorze programu od dostawcy (np. „Sky.Sports.F1.uk”), po nazwie i po nazwie
/// zapisanej luźniej („TVP 1” = „TVP1”).
actor ExtEpg {
    static let shared = ExtEpg()
    static let sources: [String: [String]] = [
        "pl": ["https://epg.ovh/pl.xml"],
        "uk": ["https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz"],
        "us": ["https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz", "https://epgshare01.online/epgshare01/epg_ripper_US_SPORTS1.xml.gz"],
        "ca": ["https://epgshare01.online/epgshare01/epg_ripper_CA2.xml.gz"],
        "de": ["https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz"],
        "fr": ["https://epgshare01.online/epgshare01/epg_ripper_FR1.xml.gz"],
        "es": ["https://epgshare01.online/epgshare01/epg_ripper_ES1.xml.gz"],
        "it": ["https://epgshare01.online/epgshare01/epg_ripper_IT1.xml.gz"],
    ]
    private struct Pack { var guide = XmltvGuide(); var loadedAt = Date.distantPast; var failedAt = Date.distantPast }
    private var packs: [String: Pack] = [:]
    private var loading: [String: Task<Void, Never>] = [:]
    private func cacheFile(_ cc: String) -> URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("epg-zewn-\(cc).json") }

    private func ready(_ cc: String) -> Bool { packs[cc].map { !$0.guide.isEmpty && Date().timeIntervalSince($0.loadedAt) < 12 * 3600 } ?? false }

    /// Program kanału. `load: true` – w razie potrzeby pobiera zbiór dla kraju kanału (pozostałe zbiory tylko z pamięci).
    func lookup(name: String, epgId: String?, load: Bool) async -> [EpgItem] {
        let cc = epgCountry(name: name, epgId: epgId).flatMap { ExtEpg.sources[$0] != nil ? $0 : nil }
        let own = cc ?? "pl"
        if load && !ready(own) { await ensure(own) }
        let now = Date()
        var order = [own]
        if own != "pl" { order.append("pl") }
        if cc == nil { order.append(contentsOf: packs.keys.filter { !order.contains($0) }.sorted()) }
        for c in order {
            if let items = packs[c]?.guide.find(name: name, epgId: epgId)?.filter({ $0.end > now }), !items.isEmpty { return items }
        }
        return []
    }

    /// Program wielu kanałów naraz, wyłącznie z pamięci (niczego nie pobiera) – do szukania źródeł meczów w Centrum wydarzeń.
    /// Zwraca: numer kanału na liście → audycje nachodzące na podany przedział.
    func batch(_ chans: [(String, String?)], from: Date, to: Date) -> [Int: [EpgItem]] {
        var out: [Int: [EpgItem]] = [:]
        let loaded = packs.filter { !$0.value.guide.isEmpty }.keys.sorted()
        guard !loaded.isEmpty else { return out }
        for (i, c) in chans.enumerated() {
            let cc = epgCountry(name: c.0, epgId: c.1).flatMap { ExtEpg.sources[$0] != nil ? $0 : nil }
            var order = [cc ?? "pl"]
            if cc != nil && cc != "pl" { order.append("pl") }
            if cc == nil { order.append(contentsOf: loaded.filter { $0 != "pl" }) }
            for k in order {
                if let items = packs[k]?.guide.find(name: c.0, epgId: c.1)?.filter({ $0.start < to && $0.end > from }), !items.isEmpty { out[i] = items; break }
            }
        }
        return out
    }

    /// Polski program (nazwa kanału sprowadzona przez altKey → audycje) – dla Centrum wydarzeń.
    func all() async -> [String: [EpgItem]] {
        if !ready("pl") { await ensure("pl") }
        guard let g = packs["pl"]?.guide else { return [:] }
        var out: [String: [EpgItem]] = [:]
        for (k, i) in g.keys where !k.hasPrefix("id:") && !k.hasPrefix("~") { out[k] = g.chans[i] }
        return out
    }

    private func ensure(_ cc: String) async {
        if ready(cc) || Date().timeIntervalSince(packs[cc]?.failedAt ?? .distantPast) < 900 { return }
        if let t = loading[cc] { await t.value; return }
        let t = Task { await self.reload(cc) }
        loading[cc] = t
        await t.value
        loading[cc] = nil
    }

    private struct Stored: Codable { var at: Date; var chans: [[[String]]]; var keys: [String: Int] }

    private func reload(_ cc: String) async {
        let file = cacheFile(cc)
        // 1. kopia na dysku
        if packs[cc]?.guide.isEmpty ?? true {
            let fromDisk: (Date, XmltvGuide)? = await Task.detached(priority: .utility) {
                guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Stored.self, from: d), Date().timeIntervalSince(s.at) < 12 * 3600 else { return nil }
                var g = XmltvGuide()
                g.chans = s.chans.map { $0.compactMap { r in
                    guard r.count == 3, let a = Double(r[1]), let b = Double(r[2]) else { return nil }
                    return EpgItem(title: r[0], start: Date(timeIntervalSince1970: a), end: Date(timeIntervalSince1970: b))
                } }
                g.keys = s.keys.filter { $0.value >= 0 && $0.value < g.chans.count }
                return (s.at, g)
            }.value
            if let (at, g) = fromDisk, !g.isEmpty {
                packs[cc] = Pack(guide: g, loadedAt: at)
                dlog("epg", "zewnętrzny program TV (\(cc.uppercased())) z pamięci urządzenia: \(g.chans.count) kanałów")
                return
            }
        }
        // 2. pobranie i rozbiór w tle
        let urls = (ExtEpg.sources[cc] ?? []).compactMap { URL(string: $0) }
        dlog("epg", "pobieram zewnętrzny program TV (\(cc.uppercased()), \(urls.first?.host ?? "?"))…")
        let t0 = Date()
        var guide = XmltvGuide()
        for u in urls {
            guard let (tmp, resp) = try? await URLSession.shared.download(from: u), (resp as? HTTPURLResponse)?.statusCode == 200 else {
                dlog("epg", "nie udało się pobrać: \(u.lastPathComponent)"); continue
            }
            let hours: Double = cc == "pl" ? 50 : 30
            let g: XmltvGuide = await Task.detached(priority: .utility) {
                var xml = tmp
                var unpacked: URL?
                if Gunzip.isGzip(tmp) {
                    let out = tmp.deletingLastPathComponent().appendingPathComponent("epg-\(UUID().uuidString).xml")
                    guard Gunzip.file(tmp, to: out) else { try? FileManager.default.removeItem(at: tmp); try? FileManager.default.removeItem(at: out); return XmltvGuide() }
                    xml = out; unpacked = out
                }
                let g = XmltvParser.parse(file: xml, hours: hours)
                try? FileManager.default.removeItem(at: tmp)
                if let o = unpacked { try? FileManager.default.removeItem(at: o) }
                return g
            }.value
            if g.isEmpty { dlog("epg", "nie udało się odczytać: \(u.lastPathComponent)") } else { guide.merge(g) }
        }
        guard !guide.isEmpty else {
            var p = packs[cc] ?? Pack(); p.failedAt = Date(); packs[cc] = p
            dlog("epg", "zewnętrzny program TV (\(cc.uppercased())): niedostępny – kolejna próba za 15 min")
            return
        }
        let at = Date()
        packs[cc] = Pack(guide: guide, loadedAt: at)
        dlog("epg", "zewnętrzny program TV (\(cc.uppercased())): \(guide.chans.count) kanałów, \(Int(Date().timeIntervalSince(t0))) s")
        let snapshot = guide
        Task.detached(priority: .background) {
            let st = Stored(at: at, chans: snapshot.chans.map { $0.map { [$0.title, String($0.start.timeIntervalSince1970), String($0.end.timeIntervalSince1970)] } }, keys: snapshot.keys)
            if let d = try? JSONEncoder().encode(st) { try? d.write(to: file, options: .atomic) }
            // plik starszej wersji aplikacji
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("epg-zewn.json"))
        }
    }
}

/// Liczniki do raportu: skąd wziął się program TV kanału (raz na kanał w danym uruchomieniu).
final class EpgStats {
    static let shared = EpgStats()
    private let lock = NSLock()
    private var seen: [String: String] = [:]
    func note(_ key: String, _ src: String) {
        lock.lock(); defer { lock.unlock() }
        if seen.count > 20000 { seen.removeAll() }
        // „brak” nie nadpisuje wcześniejszego trafienia (lista pyta bez pobierania plików, odtwarzacz – z pobieraniem)
        if src == "brak", let old = seen[key], old != "brak" { return }
        seen[key] = src
    }
    var report: String {
        lock.lock(); defer { lock.unlock() }
        guard !seen.isEmpty else { return "" }
        var n: [String: Int] = [:]
        for v in seen.values { n[v, default: 0] += 1 }
        func c(_ k: String) -> Int { n[k] ?? 0 }
        return "Program TV (kanały sprawdzone w tym uruchomieniu): od dostawcy \(c("dostawca")), zewnętrzny \(c("zewnętrzny")), z innej jakości kanału \(c("inna jakość")), z innego konta \(c("inne konto")), brak \(c("brak"))\n"
    }
}

/// Program dla kanału – kolejno: 1) dostawca, 2) zewnętrzny program TV z pamięci, 3) ten sam kanał w innej jakości u dostawcy,
/// 4) ten sam kanał na innym koncie, 5) zewnętrzny program TV z pobraniem zbioru dla kraju kanału.
enum EpgService {
    /// `profile` – konto, do którego należy kanał (domyślnie bieżące).
    static func epg(for ch: Channel, limit: Int, allowDownload: Bool, profile: Profile? = nil) async -> [EpgItem] {
        guard let p = profile ?? Store.shared.profile else { return [] }
        let api = Xtream(p: p)
        let key = "\(p.id):\(ch.id)"
        let hasId = !(ch.epgId ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        // Kanał bez identyfikatora programu prawie nigdy nie ma programu u dostawcy – przy przewijaniu list nie pytamy o niego
        // serwera (pytamy dopiero po włączeniu kanału); to większość zapytań, które kończyły się pustą odpowiedzią.
        if hasId || allowDownload {
            let own = await api.shortEpg(ch.id, limit: limit)
            if !own.isEmpty { EpgStats.shared.note(key, "dostawca"); return own }
        }
        let ext = Store.shared.settings.extEpg
        if ext {
            let e = await ExtEpg.shared.lookup(name: ch.name, epgId: ch.epgId, load: false)
            if !e.isEmpty { EpgStats.shared.note(key, "zewnętrzny"); return Array(e.prefix(limit)) }
        }
        let cur = Store.shared.currentId
        if p.id == cur {
            let sibs = await MainActor.run { Array(Library.shared.siblings(of: ch).filter { !($0.epgId ?? "").isEmpty }.prefix(2)) }
            for s in sibs {
                let e = await api.shortEpg(s.id, limit: limit)
                if !e.isEmpty { EpgStats.shared.note(key, "inna jakość"); return e }
            }
        }
        let donors = await MainActor.run { Library.shared.epgDonors(for: ch.name, except: p.id) }
        for (dp, dc) in donors {
            let e = await Xtream(p: dp).shortEpg(dc.id, limit: limit)
            if !e.isEmpty { EpgStats.shared.note(key, "inne konto"); return e }
        }
        if ext && allowDownload {
            let e = await ExtEpg.shared.lookup(name: ch.name, epgId: ch.epgId, load: true)
            if !e.isEmpty { EpgStats.shared.note(key, "zewnętrzny"); return Array(e.prefix(limit)) }
        }
        EpgStats.shared.note(key, "brak")
        return []
    }
}
