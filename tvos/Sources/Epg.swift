import Foundation

/// Zewnętrzny program TV (XMLTV z epg.ovh – polskie kanały, darmowy) dla kanałów, którym dostawca nie daje programu.
/// Plik jest pobierany najwyżej raz na 12 godzin, w tle, dopiero gdy jest potrzebny; zostaje z niego najbliższa doba.
actor ExtEpg {
    static let shared = ExtEpg()
    private var map: [String: [EpgItem]] = [:]
    private var loadedAt = Date.distantPast
    private var loading: Task<Void, Never>?
    private var failedAt = Date.distantPast
    static let source = URL(string: "https://epg.ovh/pl.xml")!
    private var cacheFile: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("epg-zewn.json") }

    var ready: Bool { !map.isEmpty && Date().timeIntervalSince(loadedAt) < 12 * 3600 }

    /// Program z pamięci (bez pobierania). `load: true` – w razie potrzeby pobiera plik.
    func lookup(_ name: String, load: Bool) async -> [EpgItem] {
        if !ready && load { await ensure() }
        let now = Date()
        return (map[altKey(name)] ?? []).filter { $0.end > now }
    }

    /// Cały zewnętrzny program (klucz = nazwa kanału sprowadzona przez altKey) – dla Centrum wydarzeń.
    func all() async -> [String: [EpgItem]] {
        if !ready { await ensure() }
        return map
    }

    private func ensure() async {
        if ready || Date().timeIntervalSince(failedAt) < 900 { return }
        if let t = loading { await t.value; return }
        let t = Task { await self.reload() }
        loading = t
        await t.value
        loading = nil
    }

    private struct Stored: Codable { var at: Date; var items: [String: [[String]]] }

    private func reload() async {
        // 1. kopia na dysku
        if map.isEmpty, let d = try? Data(contentsOf: cacheFile), let s = try? JSONDecoder().decode(Stored.self, from: d), Date().timeIntervalSince(s.at) < 12 * 3600 {
            map = s.items.mapValues { $0.compactMap { r in
                guard r.count == 3, let a = Double(r[1]), let b = Double(r[2]) else { return nil }
                return EpgItem(title: r[0], start: Date(timeIntervalSince1970: a), end: Date(timeIntervalSince1970: b))
            } }
            loadedAt = s.at
            dlog("epg", "zewnętrzny program TV z pamięci urządzenia: \(map.count) kanałów")
            return
        }
        // 2. pobranie i rozbiór w tle
        dlog("epg", "pobieram zewnętrzny program TV (epg.ovh)…")
        let t0 = Date()
        guard let (file, resp) = try? await URLSession.shared.download(from: ExtEpg.source), (resp as? HTTPURLResponse)?.statusCode == 200 else {
            failedAt = Date(); dlog("epg", "nie udało się pobrać zewnętrznego programu TV"); return
        }
        let parsed: [String: [EpgItem]] = await Task.detached(priority: .utility) {
            let p = XmltvParser()
            guard let xp = XMLParser(contentsOf: file) else { return [:] }
            xp.delegate = p
            xp.parse()
            try? FileManager.default.removeItem(at: file)
            return p.result()
        }.value
        guard !parsed.isEmpty else { failedAt = Date(); dlog("epg", "zewnętrzny program TV: nie udało się odczytać pliku"); return }
        map = parsed; loadedAt = Date()
        dlog("epg", "zewnętrzny program TV: \(parsed.count) kanałów, \(Int(Date().timeIntervalSince(t0))) s")
        let st = Stored(at: loadedAt, items: parsed.mapValues { $0.map { [$0.title, String($0.start.timeIntervalSince1970), String($0.end.timeIntervalSince1970)] } })
        if let d = try? JSONEncoder().encode(st) { try? d.write(to: cacheFile) }
    }
}

/// Strumieniowy rozbiór XMLTV: nazwy kanałów i audycje z najbliższych 24 godzin.
final class XmltvParser: NSObject, XMLParserDelegate {
    private var names: [String: [String]] = [:]       // id kanału → nazwy
    private var progs: [String: [EpgItem]] = [:]      // id kanału → audycje
    private var el = "", text = ""
    private var chId: String?
    private var pCh: String?, pStart: Date?, pEnd: Date?, pTitle: String?
    private let from = Date(), to = Date().addingTimeInterval(50 * 3600)
    /// Szybki odczyt czasu XMLTV („20261130183000 +0100”) – bez DateFormatter, który przy setkach tysięcy audycji zajmował większość czasu.
    private func date(_ s: String) -> Date? {
        let u = Array(s.utf8)
        guard u.count >= 14 else { return nil }
        func n(_ i: Int, _ c: Int) -> Int? { var v = 0; for k in i..<(i + c) { let x = Int(u[k]) - 48; if x < 0 || x > 9 { return nil }; v = v * 10 + x }; return v }
        guard let y = n(0, 4), let mo = n(4, 2), let d = n(6, 2), let h = n(8, 2), let mi = n(10, 2), let se = n(12, 2), mo >= 1, mo <= 12 else { return nil }
        let yy = mo <= 2 ? y - 1 : y
        let era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        var t = Double((era * 146097 + doe - 719468) * 86400 + h * 3600 + mi * 60 + se)
        if u.count >= 20, let oh = n(16, 2), let om = n(18, 2) { t -= (u[15] == 45 ? -1.0 : 1.0) * Double(oh * 3600 + om * 60) }
        return Date(timeIntervalSince1970: t)
    }

    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        el = e; text = ""
        if e == "channel" { chId = a["id"] }
        else if e == "programme" {
            pCh = a["channel"]; pTitle = nil
            pStart = a["start"].flatMap { date($0) }; pEnd = a["stop"].flatMap { date($0) }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if el == "display-name" || (el == "title" && pTitle == nil) { text += s } }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "display-name", let id = chId { names[id, default: []].append(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        else if e == "title", pTitle == nil { pTitle = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        else if e == "channel" { chId = nil }
        else if e == "programme" {
            if let c = pCh, let s = pStart, let en = pEnd, let t = pTitle, en > from, s < to { progs[c, default: []].append(EpgItem(title: t, start: s, end: en)) }
            pCh = nil
        }
        el = ""
    }
    func result() -> [String: [EpgItem]] {
        var out: [String: [EpgItem]] = [:]
        for (id, items) in progs {
            let sorted = items.sorted { $0.start < $1.start }
            for n in names[id] ?? [id] { let k = altKey(n); if !k.isEmpty, out[k] == nil { out[k] = sorted } }
        }
        return out
    }
}

/// Program dla kanału: 1) dostawca, 2) ten sam kanał w innej jakości u dostawcy, 3) zewnętrzny program TV.
enum EpgService {
    static func epg(for ch: Channel, limit: Int, allowDownload: Bool) async -> [EpgItem] {
        guard let p = Store.shared.profile else { return [] }
        let api = Xtream(p: p)
        let own = await api.shortEpg(ch.id, limit: limit)
        if !own.isEmpty { return own }
        let sibs = await MainActor.run { Library.shared.siblings(of: ch).filter { $0.epgId != nil }.prefix(2) }
        for s in sibs {
            let e = await api.shortEpg(s.id, limit: limit)
            if !e.isEmpty { return e }
        }
        if Store.shared.settings.extEpg {
            return Array(await ExtEpg.shared.lookup(ch.name, load: allowDownload).prefix(limit))
        }
        return []
    }
}
