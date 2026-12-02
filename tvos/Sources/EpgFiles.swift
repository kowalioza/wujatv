import Foundation
import Compression

/// Rozpakowanie pliku .gz (program TV bywa udostępniany tylko w tej postaci) – strumieniowo, bez wczytywania całości do pamięci.
enum Gunzip {
    static func isGzip(_ url: URL) -> Bool {
        guard let h = FileHandle(forReadingAtPath: url.path) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 2), d.count == 2 else { return false }
        return d[d.startIndex] == 0x1f && d[d.startIndex + 1] == 0x8b
    }

    /// Zwraca false, gdy plik nie jest poprawnym gzipem.
    static func file(_ src: URL, to dst: URL) -> Bool {
        guard let inp = FileHandle(forReadingAtPath: src.path) else { return false }
        defer { try? inp.close() }
        func bytes(_ n: Int) -> [UInt8]? { guard let d = try? inp.read(upToCount: n), d.count == n else { return nil }; return [UInt8](d) }
        // nagłówek gzip: 10 bajtów + pola opcjonalne
        guard let head = bytes(10), head[0] == 0x1f, head[1] == 0x8b, head[2] == 8 else { return false }
        let flg = head[3]
        if flg & 4 != 0 { guard let l = bytes(2), bytes(Int(l[0]) | Int(l[1]) << 8) != nil else { return false } }
        if flg & 8 != 0 { while let b = bytes(1), b[0] != 0 {} }
        if flg & 16 != 0 { while let b = bytes(1), b[0] != 0 {} }
        if flg & 2 != 0 { guard bytes(2) != nil else { return false } }
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        guard let out = FileHandle(forWritingAtPath: dst.path) else { return false }
        defer { try? out.close() }
        let cap = 1 << 16
        let srcBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap); defer { srcBuf.deallocate() }
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap); defer { dstBuf.deallocate() }
        let st = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1); defer { st.deallocate() }
        guard compression_stream_init(st, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return false }
        defer { compression_stream_destroy(st) }
        st.pointee.src_ptr = UnsafePointer(srcBuf); st.pointee.src_size = 0
        st.pointee.dst_ptr = dstBuf; st.pointee.dst_size = cap
        var eof = false, wrote = false
        while true {
            if st.pointee.src_size == 0 && !eof {
                let d = (try? inp.read(upToCount: cap)) ?? Data()
                if d.isEmpty { eof = true } else {
                    d.copyBytes(to: srcBuf, count: d.count)
                    st.pointee.src_ptr = UnsafePointer(srcBuf); st.pointee.src_size = d.count
                }
            }
            let r = compression_stream_process(st, eof ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
            let produced = cap - st.pointee.dst_size
            if produced > 0 {
                do { try out.write(contentsOf: Data(bytes: dstBuf, count: produced)) } catch { return false }
                wrote = true
                st.pointee.dst_ptr = dstBuf; st.pointee.dst_size = cap
            }
            if r == COMPRESSION_STATUS_END { return wrote }
            if r == COMPRESSION_STATUS_ERROR { return false }
            if eof && produced == 0 && st.pointee.src_size == 0 { return false }   // plik urwany przed końcem
        }
    }
}

/// Program TV z pliku XMLTV: lista kanałów z audycjami + klucze, po których kanał można znaleźć.
struct XmltvGuide {
    var chans: [[EpgItem]] = []
    /// klucz → numer kanału. Rodzaje kluczy: „id:<identyfikator małymi literami>”, nazwa sprowadzona przez altKey, „~<klucz luźny>”.
    var keys: [String: Int] = [:]
    var isEmpty: Bool { chans.isEmpty }

    func find(name: String, epgId: String?) -> [EpgItem]? {
        if let e = epgId?.trimmingCharacters(in: .whitespaces).lowercased(), !e.isEmpty, let i = keys["id:" + e] { return chans[i] }
        let k = altKey(name)
        guard !k.isEmpty else { return nil }
        if let i = keys[k] { return chans[i] }
        if let i = keys["~" + looseKey(k)] { return chans[i] }
        return nil
    }

    mutating func merge(_ o: XmltvGuide) {
        let base = chans.count
        chans.append(contentsOf: o.chans)
        for (k, i) in o.keys where keys[k] == nil { keys[k] = base + i }
    }
}

/// Strumieniowy rozbiór XMLTV: nazwy kanałów i audycje z najbliższych godzin.
final class XmltvParser: NSObject, XMLParserDelegate {
    private var names: [String: [String]] = [:]       // id kanału → nazwy
    private var progs: [String: [EpgItem]] = [:]      // id kanału → audycje
    private var el = "", text = ""
    private var chId: String?
    private var pCh: String?, pStart: Date?, pEnd: Date?, pTitle: String?
    private let from: Date, to: Date
    init(hours: Double, now: Date = Date()) { from = now; to = now.addingTimeInterval(hours * 3600) }

    /// Szybki odczyt czasu XMLTV („20261130183000 +0100”) – bez DateFormatter, który przy setkach tysięcy audycji zajmował większość czasu.
    static func date(_ s: String) -> Date? {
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

    static func parse(file: URL, hours: Double, now: Date = Date()) -> XmltvGuide {
        guard let st = InputStream(url: file) else { return XmltvGuide() }
        let p = XmltvParser(hours: hours, now: now)
        let xp = XMLParser(stream: st)
        xp.delegate = p
        xp.parse()
        return p.result()
    }

    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        el = e; text = ""
        if e == "channel" { chId = a["id"] }
        else if e == "programme" {
            pCh = a["channel"]; pTitle = nil
            pStart = a["start"].flatMap { XmltvParser.date($0) }; pEnd = a["stop"].flatMap { XmltvParser.date($0) }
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

    /// Nazwa z identyfikatora: „Sky.Sports.Football.HD.uk” → „Sky Sports Football HD”.
    static func idName(_ id: String) -> String {
        var s = id
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) == 3, s[s.index(after: dot)...].allSatisfy({ $0.isLetter }) { s = String(s[..<dot]) }
        return s.replacingOccurrences(of: ".", with: " ")
    }

    func result() -> XmltvGuide {
        var g = XmltvGuide()
        let ids = progs.keys.sorted()
        var exact: [(String, Int)] = [], loose: [(String, Int)] = []
        for id in ids {
            guard let items = progs[id], !items.isEmpty else { continue }
            let i = g.chans.count
            g.chans.append(items.sorted { $0.start < $1.start })
            g.keys["id:" + id.lowercased()] = i
            var seen = Set<String>()
            for n in (names[id] ?? []) + [XmltvParser.idName(id)] {
                let k = altKey(n)
                if k.isEmpty || !seen.insert(k).inserted { continue }
                exact.append((k, i)); loose.append(("~" + looseKey(k), i))
            }
        }
        // najpierw wszystkie dokładne nazwy, potem luźne – luźny klucz nigdy nie zasłoni dokładnego trafienia
        for (k, i) in exact where g.keys[k] == nil { g.keys[k] = i }
        for (k, i) in loose where g.keys[k] == nil { g.keys[k] = i }
        return g
    }
}
