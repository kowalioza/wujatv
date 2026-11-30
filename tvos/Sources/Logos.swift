import SwiftUI
import UIKit

/// Jednolite loga kanałów dla wszystkich kont.
/// 1. Dobór: nazwa kanału (bez przedrostka kraju i dopisków jakości) jest szukana w spisie otwartego zbioru logotypów
///    przygotowanych pod ciemne tło (github.com/tv-logo/tv-logos; spis – same nazwy plików – jest w aplikacji).
///    Ten sam kanał na każdym koncie dostaje więc to samo logo, niezależnie od tego, co przysłał dostawca.
/// 2. Gdy kanału nie ma w spisie – logo od dostawcy, ale po obróbce: obcięte puste marginesy, zachowane proporcje
///    (bez rozciągania), a kolor kafelka dobrany do logo (jasny pod ciemne logo, kolor tła logo pod logo z tłem).
/// 3. Każde logo jest po pierwszym użyciu zapisywane na urządzeniu jako mały obrazek – kolejne wyświetlenia nie
///    pobierają niczego i nie przetwarzają obrazu od nowa.
enum ChannelLogos {
    private static var byCountry: [String: [String: String]] = [:]   // kod kraju → klucz nazwy → ścieżka pliku
    private static var anyCountry: [String: String] = [:]
    private static var sha = ""
    private static let lock = NSLock()
    private static var loaded = false
    private static let drop: Set<String> = ["hd", "fhd", "uhd", "4k", "sd", "hevc", "raw", "vip", "backup", "tv", "h265", "50fps"]
    private static let alias: [String: String] = ["usa": "us", "gb": "uk", "en": "uk", "eng": "uk", "pol": "pl", "ger": "de", "can": "ca", "fra": "fr", "ita": "it", "esp": "es", "sky": "pl", "play": "pl"]

    static func key(_ s: String) -> String {
        let f = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "+", with: " plus ").replacingOccurrences(of: "&", with: " and ")
        var out: [String] = []
        var cur = ""
        for ch in f.unicodeScalars {
            if (ch.value >= 97 && ch.value <= 122) || (ch.value >= 48 && ch.value <= 57) { cur.unicodeScalars.append(ch) }
            else if !cur.isEmpty { if !drop.contains(cur) { out.append(cur) }; cur = "" }
        }
        if !cur.isEmpty, !drop.contains(cur) { out.append(cur) }
        return out.joined(separator: " ")
    }

    /// Wczytanie spisu (raz, w tle, przy starcie aplikacji).
    static func load() {
        DispatchQueue.global(qos: .utility).async {
            guard let u = Bundle.main.url(forResource: "logos", withExtension: "json"), let d = try? Data(contentsOf: u),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let c = o["c"] as? [String: [String]] else { return }
            var by: [String: [String: String]] = [:], any: [String: String] = [:]
            // kolejność krajów przy szukaniu „gdziekolwiek”: najpierw najczęściej potrzebne
            let order = ["poland", "international", "united-kingdom", "united-states"] + c.keys.sorted()
            var seen = Set<String>()
            for country in order where seen.insert(country).inserted {
                for stem in (c[country] ?? []).sorted(by: { $0.count < $1.count }) {   // krótsza nazwa pliku = wariant podstawowy (bez „-hd”)
                    guard let dash = stem.lastIndex(of: "-") else { continue }
                    let cc = String(stem[stem.index(after: dash)...])
                    let k = key(String(stem[..<dash]))
                    if k.isEmpty { continue }
                    let path = "countries/\(country)/\(stem).png"
                    if by[cc]?[k] == nil { by[cc, default: [:]][k] = path }
                    if any[k] == nil { any[k] = path }
                }
            }
            lock.lock(); byCountry = by; anyCountry = any; sha = o["sha"] as? String ?? "main"; loaded = true; lock.unlock()
        }
    }

    static var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded }

    /// Adres wspólnego logo dla kanału o tej nazwie (nil = nie ma w spisie).
    static func canonical(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard loaded else { return nil }
        var cc = "pl"
        var body = name
        // przedrostek kraju („PL:”, „UK |”) zdejmujemy tylko wtedy, gdy to naprawdę kod kraju ze spisu
        if let r = name.range(of: #"^\s*[A-Za-z]{2,4}\s*[|:\-]\s*"#, options: .regularExpression) {
            let p = name[r].lowercased().filter { $0.isLetter }
            let c = alias[p] ?? p
            if byCountry[c] != nil { cc = c; body = String(name[r.upperBound...]) }
        }
        body = body.replacingOccurrences(of: #"[\(\[].*?[\)\]]"#, with: " ", options: .regularExpression)
        let k = key(body)
        guard k.count >= 3 else { return nil }
        let multi = k.contains(" ") || k.count >= 6
        guard let path = byCountry[cc]?[k] ?? byCountry["pl"]?[k] ?? byCountry["int"]?[k] ?? (multi ? anyCountry[k] : nil) else { return nil }
        return "https://raw.githubusercontent.com/tv-logo/tv-logos/\(sha)/" + path
    }
}

/// Gotowe logo: obrazek po obróbce + kolor kafelka.
final class LogoItem { let image: UIImage; let plate: UInt32; init(_ i: UIImage, _ p: UInt32) { image = i; plate = p } }

final class LogoStore {
    static let shared = LogoStore()
    static let darkPlate: UInt32 = 0x23242B, lightPlate: UInt32 = 0xE7E7EC
    private let mem = NSCache<NSString, LogoItem>()
    private let missing = NSCache<NSString, NSNumber>()
    private var inflight: [String: [(LogoItem?) -> Void]] = [:]
    private let lock = NSLock()
    private let work = DispatchQueue(label: "wujatv.loga", qos: .utility, attributes: .concurrent)
    private let session: URLSession
    private let dir: URL

    init() {
        mem.countLimit = 500
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        c.httpMaximumConnectionsPerHost = 4
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent]
        session = URLSession(configuration: c)
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("loga", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func cached(_ url: String) -> LogoItem? { mem.object(forKey: url as NSString) }
    func isMissing(_ url: String) -> Bool { missing.object(forKey: url as NSString) != nil }

    private func file(_ url: String) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in url.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return dir.appendingPathComponent(String(h, radix: 16))
    }

    func load(_ url: String, done: @escaping (LogoItem?) -> Void) {
        if let c = cached(url) { done(c); return }
        if isMissing(url) { done(nil); return }
        lock.lock()
        if inflight[url] != nil { inflight[url]!.append(done); lock.unlock(); return }
        inflight[url] = [done]; lock.unlock()
        let finish: (LogoItem?) -> Void = { [weak self] item in
            guard let self = self else { return }
            if let i = item { self.mem.setObject(i, forKey: url as NSString) } else { self.missing.setObject(1, forKey: url as NSString) }
            self.lock.lock(); let cbs = self.inflight.removeValue(forKey: url) ?? []; self.lock.unlock()
            DispatchQueue.main.async { cbs.forEach { $0(item) } }
        }
        work.async {
            let f = self.file(url)
            // 1) gotowy obrazek z urządzenia
            if let d = try? Data(contentsOf: f.appendingPathExtension("png")), let img = UIImage(data: d) {
                let p = (try? String(contentsOf: f.appendingPathExtension("txt"), encoding: .utf8)).flatMap { UInt32($0, radix: 16) } ?? LogoStore.darkPlate
                finish(LogoItem(img, p)); return
            }
            // 2) pobranie i jednorazowa obróbka
            guard let u = URL(string: url) else { finish(nil); return }
            self.session.dataTask(with: u) { d, resp, _ in
                guard let d = d, (resp as? HTTPURLResponse)?.statusCode == 200, let item = LogoStore.process(d) else { finish(nil); return }
                if let png = item.image.pngData() {
                    try? png.write(to: f.appendingPathExtension("png"))
                    try? String(item.plate, radix: 16).write(to: f.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
                }
                finish(item)
            }.resume()
        }
    }

    /// Obróbka: zmniejszenie do 256 px, obcięcie pustych marginesów, dobór koloru kafelka.
    static func process(_ data: Data) -> LogoItem? {
        guard let src = UIImage(data: data)?.cgImage, src.width > 1, src.height > 1 else { return nil }
        let scale = min(1, 256 / CGFloat(max(src.width, src.height)))
        let w = max(2, Int(CGFloat(src.width) * scale)), h = max(2, Int(CGFloat(src.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return nil }
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var transparent = 0
        for i in 0..<(w * h) where px[i * 4 + 3] < 250 { transparent += 1 }
        var minX = w, minY = h, maxX = -1, maxY = -1
        var plate = darkPlate
        if transparent * 50 > w * h {
            // logo z przezroczystym tłem: ramka wokół widocznych pikseli + średnia jasność
            var lum = 0.0, n = 0.0
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4, a = Double(px[i + 3])
                if a > 24 {
                    if x < minX { minX = x }; if x > maxX { maxX = x }; if y < minY { minY = y }; if y > maxY { maxY = y }
                    lum += (0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])) / 255; n += a / 255
                }
            } }
            if n > 0, lum / n < 0.2 { plate = lightPlate }   // ciemne logo na ciemnym kafelku byłoby niewidoczne
        } else {
            // logo z pełnym tłem: jeśli rogi mają ten sam kolor, to jest tło – obcinamy je do treści, a kafelek dostaje ten kolor
            func c(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * w + x) * 4; return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) }
            let cs = [c(0, 0), c(w - 1, 0), c(0, h - 1), c(w - 1, h - 1)]
            let same = cs.allSatisfy { abs($0.0 - cs[0].0) < 20 && abs($0.1 - cs[0].1) < 20 && abs($0.2 - cs[0].2) < 20 }
            if same {
                let b = cs[0]
                for y in 0..<h { for x in 0..<w {
                    let p = c(x, y)
                    if abs(p.0 - b.0) > 28 || abs(p.1 - b.1) > 28 || abs(p.2 - b.2) > 28 {
                        if x < minX { minX = x }; if x > maxX { maxX = x }; if y < minY { minY = y }; if y > maxY { maxY = y }
                    }
                } }
                plate = UInt32(b.0) << 16 | UInt32(b.1) << 8 | UInt32(b.2)
            }
        }
        guard let full = ctx.makeImage() else { return nil }
        var out = full
        if maxX > minX, maxY > minY, (maxX - minX + 1) < w || (maxY - minY + 1) < h {
            // CGImage ma początek układu u góry – tak samo jak nasze przeglądanie pamięci obrazu
            if let cr = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) { out = cr }
        }
        return LogoItem(UIImage(cgImage: out), plate)
    }
}

/// Logo kanału na jednolitym kafelku: zawsze w całości i w proporcjach, nigdy rozciągnięte.
struct Logo: View {
    let url: String?
    let name: String
    /// margines wokół logo jako część krótszego boku kafelka
    var inset: CGFloat = 0.12
    var radius: CGFloat = 10
    @State private var item: LogoItem?

    var body: some View {
        GeometryReader { g in
            let pad = min(g.size.width, g.size.height) * inset
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(hexValue: item?.plate ?? LogoStore.darkPlate))
                if let i = item {
                    Image(uiImage: i.image).resizable().interpolation(.high).scaledToFit().padding(pad)
                } else {
                    Text(String(name.filter { $0.isLetter || $0.isNumber }.prefix(2)).uppercased())
                        .font(.system(size: max(14, g.size.height * 0.36), weight: .bold)).foregroundStyle(W.textSecondary)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: name + "|" + (url ?? "")) {
            var waited = 0
            while !ChannelLogos.isLoaded, waited < 40 { try? await Task.sleep(nanoseconds: 50_000_000); waited += 1 }   // spis wczytuje się przy starcie (ułamek sekundy)
            let canon = ChannelLogos.canonical(name)
            let order = [canon, url].compactMap { $0 }.filter { !$0.isEmpty }
            if let hit = order.lazy.compactMap({ LogoStore.shared.cached($0) }).first { item = hit; return }
            item = nil
            for u in order {
                if let got = await withCheckedContinuation({ (c: CheckedContinuation<LogoItem?, Never>) in LogoStore.shared.load(u) { c.resume(returning: $0) } }) {
                    if !Task.isCancelled { item = got }
                    return
                }
            }
        }
    }
}

extension Color {
    init(hexValue v: UInt32) { self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255) }
}
