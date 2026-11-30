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
            else if !cur.isEmpty { if !drop.contains(cur) { out.append(cur == "sports" ? "sport" : cur) }; cur = "" }
        }
        if !cur.isEmpty, !drop.contains(cur) { out.append(cur == "sports" ? "sport" : cur) }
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
                    // zapis bez odstępów: „TVP 1” = „tvp1”, „TVN 24” = „tvn24”
                    let compact = "#" + k.replacingOccurrences(of: " ", with: "")
                    if by[cc]?[compact] == nil { by[cc, default: [:]][compact] = path }
                }
            }
            lock.lock(); byCountry = by; anyCountry = any; sha = o["sha"] as? String ?? "main"; loaded = true; lock.unlock()
        }
    }

    static var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded }

    /// Wspólne logo dla kanału o tej nazwie.
    /// Najpierw dokładne trafienie w spisie. Gdy go nie ma – logo „rodziny” (najdłuższy początek nazwy, który jest w spisie,
    /// np. „polsat sport” dla „Polsat Sport Premium 6 PPV”) i reszta nazwy jako podpis pod logo. Dzięki temu kanały znanych
    /// stacji nie korzystają z często zniekształconych obrazków od dostawcy.
    static func resolve(_ name: String) -> (url: String, caption: String?)? {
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
        func find(_ key: String, anywhere: Bool = true) -> String? {
            let multi = key.contains(" ") || key.count >= 6
            let compact = "#" + key.replacingOccurrences(of: " ", with: "")
            if let own = byCountry[cc] { if let p = own[key] { return p }; if let p = own[compact] { return p } }
            if let pl = byCountry["pl"] { if let p = pl[key] { return p }; if let p = pl[compact] { return p } }
            if let p = byCountry["int"]?[key] { return p }
            if anywhere && multi, let p = anyCountry[key] { return p }
            return nil
        }
        let base = "https://raw.githubusercontent.com/tv-logo/tv-logos/\(sha)/"
        if let p = find(k) { return (base + p, nil) }
        let toks = k.split(separator: " ").map(String.init)
        if toks.count >= 2 {
            for n in stride(from: toks.count - 1, through: 1, by: -1) {
                let prefix = toks[0..<n].joined(separator: " ")
                if n == 1 && prefix.count < 5 { break }
                if let p = find(prefix, anywhere: false) {   // logo rodziny tylko z kraju kanału, Polski lub zbioru międzynarodowego
                    let rest = toks[n...].joined(separator: " ").replacingOccurrences(of: " plus", with: "+").uppercased()
                    return (base + p, rest.count <= 22 ? rest : String(rest.prefix(22)))
                }
            }
        }
        return nil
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
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("loga2", isDirectory: true)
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
        func isBg(_ i: Int, _ b: (Int, Int, Int), _ tol: Int) -> Bool {
            abs(Int(px[i]) - b.0) <= tol && abs(Int(px[i + 1]) - b.1) <= tol && abs(Int(px[i + 2]) - b.2) <= tol
        }
        var transparent = 0
        for i in 0..<(w * h) where px[i * 4 + 3] < 250 { transparent += 1 }
        if transparent * 50 <= w * h {
            // Logo z pełnym tłem (najczęściej białym): jeśli rogi mają ten sam kolor, usuwamy tło – wszystko w tym kolorze,
            // co łączy się z brzegiem obrazka, staje się przezroczyste. Białe prostokąty znikają, a logo trafia na wspólny kafelek.
            func c(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * w + x) * 4; return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) }
            let cs = [c(0, 0), c(w - 1, 0), c(0, h - 1), c(w - 1, h - 1)]
            if cs.allSatisfy({ abs($0.0 - cs[0].0) < 20 && abs($0.1 - cs[0].1) < 20 && abs($0.2 - cs[0].2) < 20 }) {
                let b = cs[0]
                var stack: [Int] = []
                var seen = [Bool](repeating: false, count: w * h)
                func push(_ x: Int, _ y: Int) {
                    let p = y * w + x
                    if !seen[p], isBg(p * 4, b, 30) { seen[p] = true; stack.append(p) }
                }
                for x in 0..<w { push(x, 0); push(x, h - 1) }
                for y in 0..<h { push(0, y); push(w - 1, y) }
                var removed = 0
                while let p = stack.popLast() {
                    let i = p * 4
                    px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0
                    removed += 1
                    let x = p % w, y = p / w
                    if x > 0 { push(x - 1, y) }; if x < w - 1 { push(x + 1, y) }
                    if y > 0 { push(x, y - 1) }; if y < h - 1 { push(x, y + 1) }
                }
                // gdyby tło okazało się całym obrazkiem (np. jednolita plansza) – zostawiamy oryginał
                if removed > w * h * 97 / 100 { ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h)) }
            }
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        var plate = darkPlate
        // ramka wokół widocznych pikseli + średnia jasność i nasycenie barw
        var lum = 0.0, sat = 0.0, n = 0.0
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, a = Double(px[i + 3])
            if a > 24 {
                if x < minX { minX = x }; if x > maxX { maxX = x }; if y < minY { minY = y }; if y > maxY { maxY = y }
                let r = Double(px[i]), g = Double(px[i + 1]), bl = Double(px[i + 2])
                lum += (0.299 * r + 0.587 * g + 0.114 * bl) / 255
                sat += (max(r, g, bl) - min(r, g, bl)) / 255
                n += a / 255
            }
        } }
        if n > 0, lum / n < 0.22 {
            if sat / n < 0.12 {
                // ciemne, jednobarwne logo (czarny napis): na ciemnym kafelku byłoby niewidoczne – rysujemy je na biało
                for i in 0..<(w * h) { let a = px[i * 4 + 3]; px[i * 4] = a; px[i * 4 + 1] = a; px[i * 4 + 2] = a }
            } else { plate = lightPlate }   // ciemne, ale kolorowe – jasny kafelek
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
/// Dla kanału bez własnego logo w spisie: logo stacji + podpis z resztą nazwy (np. logo Polsat Sport i „PREMIUM 6 PPV”).
struct Logo: View {
    let url: String?
    let name: String
    /// margines wokół logo jako część krótszego boku kafelka
    var inset: CGFloat = 0.12
    var radius: CGFloat = 10
    @State private var item: LogoItem?
    @State private var caption: String?

    var body: some View {
        GeometryReader { g in
            let pad = min(g.size.width, g.size.height) * inset
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(hexValue: item?.plate ?? LogoStore.darkPlate))
                if let i = item {
                    VStack(spacing: g.size.height * 0.04) {
                        Image(uiImage: i.image).resizable().interpolation(.high).scaledToFit()
                        if let c = caption {
                            Text(c).font(.system(size: max(10, g.size.height * 0.2), weight: .heavy)).lineLimit(1).minimumScaleFactor(0.5)
                                .foregroundStyle(i.plate == LogoStore.lightPlate ? Color.black.opacity(0.8) : Color.white.opacity(0.92))
                        }
                    }
                    .padding(pad)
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
            let canon = ChannelLogos.resolve(name)
            var order: [(String, String?)] = []
            if let c = canon { order.append((c.url, c.caption)) }
            if let u = url, !u.isEmpty { order.append((u, nil)) }
            if let hit = order.first(where: { LogoStore.shared.cached($0.0) != nil }), order.first.map({ $0.0 == hit.0 || LogoStore.shared.isMissing($0.0) }) == true {
                item = LogoStore.shared.cached(hit.0); caption = hit.1; return
            }
            item = nil; caption = nil
            for (u, cap) in order {
                if let got = await withCheckedContinuation({ (c: CheckedContinuation<LogoItem?, Never>) in LogoStore.shared.load(u) { c.resume(returning: $0) } }) {
                    if !Task.isCancelled { item = got; caption = cap }
                    return
                }
            }
        }
    }
}

extension Color {
    init(hexValue v: UInt32) { self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255) }
}
