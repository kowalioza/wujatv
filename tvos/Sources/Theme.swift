import SwiftUI
import UIKit

/// Motyw „Dark Fiery Neon Glass” – te same kolory co w wersji Windows.
enum T {
    static let bg = Color(red: 0.035, green: 0.035, blue: 0.063)              // #090910
    static let surface = Color(red: 20 / 255, green: 20 / 255, blue: 35 / 255).opacity(0.78)
    static let surfaceHover = Color(red: 32 / 255, green: 32 / 255, blue: 54 / 255).opacity(0.92)
    static let elevated = Color(red: 24 / 255, green: 24 / 255, blue: 40 / 255)
    static let border = Color.white.opacity(0.08)
    static let fireStart = Color(red: 1.0, green: 0.118, blue: 0.22)            // #FF1E38
    static let fireEnd = Color(red: 1.0, green: 0.42, blue: 0.0)                // #FF6B00
    static let focus = Color(red: 1.0, green: 0.333, blue: 0.102)               // #FF551A
    static let text = Color(red: 0.973, green: 0.976, blue: 0.98)
    static let text2 = Color(red: 0.612, green: 0.639, blue: 0.686)
    static let muted = Color(red: 0.42, green: 0.447, blue: 0.502)
    static let ok = Color(red: 0.224, green: 0.851, blue: 0.541)
    static let warn = Color(red: 1.0, green: 0.706, blue: 0.329)
    static let bad = Color(red: 1.0, green: 0.357, blue: 0.431)
    static let fire = LinearGradient(colors: [fireStart, fireEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let fireH = LinearGradient(colors: [fireStart, fireEnd], startPoint: .leading, endPoint: .trailing)
}

let accent = T.focus

func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL")) }

/// Tło z fioletową i czerwoną poświatą (jak w Windows).
struct Backdrop: View {
    var body: some View {
        ZStack {
            T.bg
            RadialGradient(colors: [Color(red: 0.54, green: 0.17, blue: 0.89).opacity(0.22), .clear], center: UnitPoint(x: -0.05, y: -0.1), startRadius: 0, endRadius: 1300)
            RadialGradient(colors: [T.fireStart.opacity(0.13), .clear], center: UnitPoint(x: 1.05, y: 1.1), startRadius: 0, endRadius: 1100)
        }
        .ignoresSafeArea()
    }
}

/// Karta/przycisk z pomarańczową ramką i poświatą przy zaznaczeniu pilotem (zamiast białego podświetlenia tvOS).
struct CardStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 14
    var padH: CGFloat = 18
    var padV: CGFloat = 12
    var fireWhenSelected = true
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration, s: self) }

    struct CardBody: View {
        let configuration: Configuration
        let s: CardStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .padding(.horizontal, s.padH).padding(.vertical, s.padV)
                .background(
                    RoundedRectangle(cornerRadius: s.radius)
                        .fill(s.selected && s.fireWhenSelected ? AnyShapeStyle(T.fire) : AnyShapeStyle(focused ? T.surfaceHover : T.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: s.radius)
                        .stroke(focused ? T.focus : (s.selected && !s.fireWhenSelected ? T.focus.opacity(0.7) : T.border), lineWidth: focused ? 3 : 1.5)
                )
                .shadow(color: focused ? T.fireStart.opacity(0.45) : .clear, radius: 16)
                .scaleEffect(configuration.isPressed ? 0.97 : (focused ? 1.04 : 1))
                .animation(.easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Przycisk akcji (jak „ODTWÓRZ”, „ULUBIONE” w Windows).
struct PillStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration, primary: primary) }
    struct PillBody: View {
        let configuration: Configuration
        let primary: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 26, weight: .bold))
                .padding(.horizontal, 30).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 12).fill(primary ? AnyShapeStyle(T.fire) : AnyShapeStyle(focused ? T.surfaceHover : T.surface)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(focused ? Color.white : T.border, lineWidth: focused ? 3 : 1.5))
                .shadow(color: focused ? T.fireStart.opacity(0.5) : .clear, radius: 16)
                .scaleEffect(focused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Przycisk bez wyglądu – łapie pilota na pełnym ekranie.
struct InvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct Badge: View {
    let t: String
    var fire = false
    init(_ t: String, fire: Bool = false) { self.t = t; self.fire = fire }
    var body: some View {
        Text(t).font(.system(size: 20, weight: .bold))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(fire ? AnyShapeStyle(T.fire) : AnyShapeStyle(Color.white.opacity(0.14)), in: Capsule())
    }
}

struct QualityDot: View {
    let level: Int
    var body: some View {
        if level > 0 {
            Circle().fill(level == 1 ? T.ok : level == 2 ? T.warn : T.bad).frame(width: 14, height: 14)
        }
    }
}

/// Logo kanału albo inicjały (gdy brak obrazka).
struct Logo: View {
    let url: String?
    let name: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color(red: 0.29, green: 0.12, blue: 0.27).opacity(0.9))
            if let u = url, !u.isEmpty {
                initials
                CachedImage(url: u, maxPixel: 200).padding(6).background(Color(red: 0.29, green: 0.12, blue: 0.27))
            } else { initials }
        }
    }
    private var initials: some View {
        Text(String(name.filter { $0.isLetter || $0.isNumber }.prefix(2)).uppercased())
            .font(.system(size: 22, weight: .heavy)).foregroundStyle(T.text)
    }
}

/// Plakat filmu/serialu z oceną.
struct Poster: View {
    let title: String
    let icon: String?
    var rating: String?
    var fav = false
    var progress: Double = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.45, green: 0.1, blue: 0.3), Color(red: 0.25, green: 0.1, blue: 0.45)], startPoint: .top, endPoint: .bottom)
                    Text(String(title.prefix(2)).uppercased()).font(.system(size: 44, weight: .heavy)).foregroundStyle(.white.opacity(0.8))
                    if let u = icon, !u.isEmpty { CachedImage(url: u, maxPixel: 500, fill: true) }
                }
                .frame(width: 240, height: 356).clipped()
                HStack(spacing: 6) {
                    if fav { Text("♥").foregroundStyle(T.fireEnd) }
                    if let r = rating, let v = Double(r), v > 0 { Badge("★ " + String(format: "%.1f", v)) }
                }
                .padding(10)
                if progress > 0 {
                    VStack { Spacer(); GeometryReader { g in Rectangle().fill(T.fireH).frame(width: g.size.width * progress, height: 6) }.frame(height: 6) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(title).font(.system(size: 22, weight: .semibold)).lineLimit(2).frame(width: 240, alignment: .leading)
        }
    }
}

// MARK: - Pamięć podręczna obrazków (logotypy, plakaty) – AsyncImage nie przechowuje ich między przewinięciami

final class ImageCache {
    static let shared = ImageCache()
    private let mem = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private var inflight: [URL: [(UIImage?) -> Void]] = [:]
    private let lock = NSLock()
    init() {
        mem.countLimit = 600
        mem.totalCostLimit = 120 << 20
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 300 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 4
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent]
        session = URLSession(configuration: c)
    }
    func cached(_ u: URL) -> UIImage? { mem.object(forKey: u as NSURL) }
    func load(_ u: URL, maxPixel: CGFloat, done: @escaping (UIImage?) -> Void) {
        if let i = cached(u) { done(i); return }
        lock.lock()
        if inflight[u] != nil { inflight[u]!.append(done); lock.unlock(); return }
        inflight[u] = [done]; lock.unlock()
        session.dataTask(with: u) { [weak self] d, _, _ in
            var img: UIImage?
            if let d = d, let i = UIImage(data: d) {
                // zmniejszenie do rozmiaru wyświetlania – mniej pamięci i szybsze przewijanie
                let scale = min(1, maxPixel / max(i.size.width, i.size.height, 1))
                if scale < 1 {
                    let sz = CGSize(width: i.size.width * scale, height: i.size.height * scale)
                    img = UIGraphicsImageRenderer(size: sz).image { _ in i.draw(in: CGRect(origin: .zero, size: sz)) }
                } else { img = i }
                if let im = img { self?.mem.setObject(im, forKey: u as NSURL, cost: Int(im.size.width * im.size.height * 4)) }
            }
            guard let self = self else { return }
            self.lock.lock(); let cbs = self.inflight.removeValue(forKey: u) ?? []; self.lock.unlock()
            DispatchQueue.main.async { cbs.forEach { $0(img) } }
        }.resume()
    }
}

struct CachedImage: View {
    let url: String?
    var maxPixel: CGFloat = 400
    var fill = false
    @State private var img: UIImage?
    var body: some View {
        Group {
            if let i = img {
                if fill { Image(uiImage: i).resizable().scaledToFill() } else { Image(uiImage: i).resizable().scaledToFit() }
            } else { Color.clear }
        }
        .task(id: url) {
            guard let s = url, !s.isEmpty, let u = URL(string: s) else { img = nil; return }
            if let c = ImageCache.shared.cached(u) { img = c; return }
            img = nil
            img = await withCheckedContinuation { cont in ImageCache.shared.load(u, maxPixel: maxPixel) { cont.resume(returning: $0) } }
        }
    }
}
