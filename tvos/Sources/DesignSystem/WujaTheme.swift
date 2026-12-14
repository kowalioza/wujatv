import SwiftUI
import ImageIO
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - Tokeny „BynioTV — tvOS Liquid Glass”

extension Color {
    init(hex: String) {
        var h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        let v = UInt64(h, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

enum W {
    static let canvasTop = Color(hex: "#0C0C10")
    static let canvasBottom = Color(hex: "#131318")
    /// akcent marki BynioTV: złoto z logo (nazwy „ruby” zostały z poprzedniej szaty – używa ich cały kod widoków)
    static let accentRuby = Color(hex: "#C8A672")
    static let accentRubyLight = Color(hex: "#DDBE8A")
    /// czerwień tylko dla znacznika „na żywo”
    static let live = Color(hex: "#E5484D")
    static let textPrimary = Color(hex: "#F5F5F7")
    static let textSecondary = Color(hex: "#A1A1A6")
    static let textTertiary = Color(hex: "#6E6E73")
    static let glassSpecularBorder = Color.white.opacity(0.16)
    static let focusFill = Color(hex: "#F5F5F7")
    static let focusText = Color(hex: "#0A0B0F")
    static let rowFill = Color.white.opacity(0.07)
    static let spring = Animation.spring(response: 0.28, dampingFraction: 0.78)
    /// bezpieczne marginesy 10-foot UI
    static let marginH: CGFloat = 80
    static let marginV: CGFloat = 48
    static let ok = Color(hex: "#34C759")
    static let warn = Color(hex: "#FFD60A")
    static let bad = Color(hex: "#FF453A")
}

/// Zgodność ze starszym kodem widoków (te same nazwy, nowe wartości).
enum T {
    static let bg = W.canvasTop
    static let surface = Color.white.opacity(0.07)
    static let border = W.glassSpecularBorder
    static let fireEnd = W.accentRuby
    static let focus = W.accentRuby
    static let text = W.textPrimary
    static let text2 = W.textSecondary
    static let muted = W.textTertiary
    static let ok = W.ok
    static let warn = W.warn
    static let bad = W.bad
}
let accent = W.accentRuby

func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL")) }

struct Backdrop: View {
    var body: some View {
        LinearGradient(colors: [W.canvasTop, W.canvasBottom], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
    }
}

// MARK: - Liquid Glass

/// Szklana powierzchnia: natywny `.glassEffect` na tvOS 26+ (gdy aplikacja jest budowana nowym Xcode),
/// w pozostałych przypadkach `.ultraThinMaterial` z jasnym obramowaniem.
struct WujaGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var isFocused = false
    var scale: CGFloat = 1.04
    func body(content: Content) -> some View {
        surface(content)
            .overlay(shape.strokeBorder(W.glassSpecularBorder, lineWidth: 1))
            .scaleEffect(isFocused ? scale : 1)
            .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 24, y: 12)
            .animation(W.spring, value: isFocused)
    }
    /// Szkło jest osobną warstwą POD treścią (nie opakowuje jej) – przyciski w środku zachowują normalny focus pilota.
    @ViewBuilder private func surface(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(tvOS 26.0, macOS 26.0, *) {
            content.background { Color.clear.glassEffect(.regular, in: shape).allowsHitTesting(false) }
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

extension View {
    func wujaGlass(cornerRadius: CGFloat = 20, isFocused: Bool = false) -> some View {
        modifier(WujaGlass(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), isFocused: isFocused))
    }
    func wujaGlassCapsule() -> some View { modifier(WujaGlass(shape: Capsule())) }
}

// MARK: - Style przycisków (focus w stylu Apple: jasna, uniesiona karta z ciemnym tekstem)

/// Wiersz listy / karta. Teksty w środku powinny używać stylów .primary / .secondary / .tertiary,
/// żeby przy focusie same zmieniły się na ciemne.
struct CardStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 16
    var padH: CGFloat = 18
    var padV: CGFloat = 12
    var fireWhenSelected = true   // zgodność ze starszym kodem (bez znaczenia)
    var scale: CGFloat = 1.02
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration, s: self) }

    struct CardBody: View {
        let configuration: Configuration
        let s: CardStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: s.radius, style: .continuous)
            configuration.label
                .padding(.horizontal, s.padH).padding(.vertical, s.padV)
                .foregroundStyle(focused ? W.focusText : W.textPrimary)
                .background(shape.fill(focused ? W.focusFill : (s.selected ? Color.white.opacity(0.16) : W.rowFill)))
                .overlay(shape.strokeBorder(focused ? Color.clear : W.glassSpecularBorder.opacity(s.selected ? 1 : 0.5), lineWidth: 1))
                .overlay(alignment: .leading) {
                    if s.selected && !focused { Capsule().fill(W.accentRuby).frame(width: 5).padding(.vertical, 10).padding(.leading, 3) }
                }
                .scaleEffect(configuration.isPressed ? 0.98 : (focused ? s.scale : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 12)
                .animation(W.spring, value: focused)
        }
    }
}

/// Plakat / kafel: samo uniesienie i cień, bez tła.
struct LiftStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LiftBody(configuration: configuration) }
    struct LiftBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.98 : (focused ? 1.06 : 1))
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 14)
                .brightness(focused ? 0.04 : 0)
                .animation(W.spring, value: focused)
        }
    }
}

/// Przycisk kapsułowy: główny – biały z ciemnym tekstem; zwykły – szklany, przy focusie biały.
struct PillStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration, primary: primary) }
    struct PillBody: View {
        let configuration: Configuration
        let primary: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            let light = primary || focused
            configuration.label
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(light ? W.focusText : W.textPrimary)
                .padding(.horizontal, 34).padding(.vertical, 16)
                .background(Capsule().fill(light ? W.focusFill.opacity(primary && !focused ? 0.92 : 1) : Color.white.opacity(0.14)))
                .overlay(Capsule().strokeBorder(light ? Color.clear : W.glassSpecularBorder, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : (focused ? 1.05 : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 12)
                .animation(W.spring, value: focused)
        }
    }
}

/// Okrągły szklany przycisk z ikoną SF Symbols.
struct CircleStyle: ButtonStyle {
    var size: CGFloat = 76
    func makeBody(configuration: Configuration) -> some View { CircleBody(configuration: configuration, size: size) }
    struct CircleBody: View {
        let configuration: Configuration
        let size: CGFloat
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(focused ? W.focusText : W.textPrimary)
                .frame(width: size, height: size)
                .background(Circle().fill(focused ? W.focusFill : Color.white.opacity(0.16)))
                .overlay(Circle().strokeBorder(focused ? Color.clear : W.glassSpecularBorder, lineWidth: 1))
                .scaleEffect(focused ? 1.1 : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 10)
                .animation(W.spring, value: focused)
        }
    }
}

struct InvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// MARK: - Drobne komponenty

/// Monochromatyczna plakietka (np. „1080p”); `fire` = wariant z rubinową kropką (NA ŻYWO).
struct Badge: View {
    let t: String
    var fire = false
    init(_ t: String, fire: Bool = false) { self.t = t; self.fire = fire }
    var body: some View {
        HStack(spacing: 8) {
            if fire { Circle().fill(W.live).frame(width: 10, height: 10) }
            Text(t).font(.system(size: 20, weight: .semibold)).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .foregroundStyle(W.textPrimary)
    }
}

/// Rubinowa etykieta sekcji (np. „OSTATNIO OGLĄDANE”).
struct RubyLabel: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View { Text(t.uppercased()).font(.system(size: 22, weight: .semibold)).tracking(1).foregroundStyle(W.accentRubyLight) }
}

struct ThinProgress: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.35))
                Capsule().fill(W.accentRuby).frame(width: g.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: 3)
    }
}

struct QualityDot: View {
    let level: Int
    var body: some View {
        if level > 0 { Circle().fill(level == 1 ? W.ok : level == 2 ? W.warn : W.bad).frame(width: 12, height: 12) }
    }
}

/// Plakat 2:3 z oceną i paskiem postępu.
struct Poster: View {
    let title: String
    let icon: String?
    var rating: String?
    var fav = false
    var progress: Double = 0
    var width: CGFloat = 240
    /// oceny z nazwą serwisu (ekran szczegółów); gdy puste – sama gwiazdka z oceną od dostawcy
    var chips: [(String, String)] = []
    /// "m" = film, "s" = serial: okładka sama wczytuje oceny IMDb / Filmweb (z pamięci albo z serwisów)
    var kind: String? = nil
    @State private var loaded: [(String, String)] = []
    init(title: String, icon: String?, rating: String? = nil, kind: String? = nil, fav: Bool = false, progress: Double = 0, width: CGFloat = 240, chips: [(String, String)] = []) {
        self.title = title; self.icon = icon; self.rating = rating; self.kind = kind; self.fav = fav; self.progress = progress; self.width = width; self.chips = chips
    }
    private var shown: [(String, String)] { chips.isEmpty ? loaded : chips }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottom) {
                ZStack {
                    LinearGradient(colors: [Color(hex: "#2A2B33"), Color(hex: "#1A1B22")], startPoint: .top, endPoint: .bottom)
                    Text(cleanTitle(title).title).font(.system(size: 22, weight: .semibold)).foregroundStyle(W.textSecondary).multilineTextAlignment(.center).padding(14)
                    ArtImage(url: icon, name: title, kind: kind, maxPixel: 500)   // brak okładki od dostawcy – aplikacja szuka jej sama
                }
                .frame(width: width, height: width * 1.5).clipped()
                if progress > 0 { ThinProgress(value: progress).padding(.horizontal, 12).padding(.bottom, 10) }
            }
            .overlay(alignment: .topTrailing) {
                if fav { Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(W.accentRuby).padding(10) }
            }
            // oceny IMDb i Filmweb w lewym górnym rogu okładki (ocena od dostawcy tylko, gdy nie ma żadnej z nich)
            .overlay(alignment: .topLeading) {
                if !shown.isEmpty {
                    VStack(alignment: .leading, spacing: 6) { ForEach(shown, id: \.0) { c in RatingChip(source: c.0, value: c.1, compact: true) } }.padding(10)
                } else if let r = rating, let v = Double(r), v > 0 { Badge("★ " + String(format: "%.1f", v)).padding(10) }
            }
            .task(id: title) {
                guard let k = kind, chips.isEmpty else { return }
                let omdb = Store.shared.settings.omdbKey
                if let c = RatingCache.shared.get((k == "s" ? "s:" : "m:") + title, wantImdb: !omdb.isEmpty) { loaded = c.chips; return }
                loaded = []
                try? await Task.sleep(nanoseconds: 450_000_000)   // przy szybkim przewijaniu nie pytamy o okładki, które tylko mignęły
                if Task.isCancelled { return }
                if let r = await MetaService.shared.ratings(name: title, series: k == "s", omdbKey: omdb), !Task.isCancelled { loaded = r.chips }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(W.glassSpecularBorder, lineWidth: 1))
            // nazwa bez dopisków dostawcy („TOP - ”, „PL | ”, rok, jakość) – rok osobno, mniejszy
            let ct = cleanTitle(title)
            HStack(spacing: 8) {
                Text(ct.title).font(.system(size: 22, weight: .medium)).lineLimit(1).foregroundStyle(W.textSecondary)
                if let y = ct.year { Text(String(y)).font(.system(size: 19)).foregroundStyle(W.textTertiary).layoutPriority(1) }
            }
            .frame(width: width, alignment: .leading)
        }
    }
}

/// Ocena ze znaczkiem serwisu, z którego pochodzi (znaczek = nazwa serwisu na jego kolorze; nie jest to oryginalny logotyp).
struct RatingChip: View {
    let source: String
    let value: String
    var compact = false
    /// oryginalne logotypy serwisów (pliki od użytkownika, w Assets: LogoIMDb, LogoFilmweb)
    private var logo: String? { source == "IMDb" ? "LogoIMDb" : source == "Filmweb" ? "LogoFilmweb" : nil }
    var body: some View {
        HStack(spacing: compact ? 7 : 9) {
            if let l = logo {
                Image(l).resizable().interpolation(.high).scaledToFit().frame(height: compact ? 20 : 26)
            } else {
                Text(source).font(.system(size: compact ? 15 : 18, weight: .heavy)).foregroundStyle(W.textSecondary)
            }
            Text(value).font(.system(size: compact ? 18 : 22, weight: .bold)).monospacedDigit().foregroundStyle(W.textPrimary)
        }
        .padding(.leading, compact ? 6 : 8).padding(.trailing, compact ? 9 : 12).padding(.vertical, compact ? 5 : 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.78)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
    }
}

// MARK: - Pamięć podręczna obrazków (logotypy, plakaty)

final class ImageCache {
    static let shared = ImageCache()
    private let mem = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private var inflight: [URL: [(UIImage?) -> Void]] = [:]
    /// ostrzeżenie o pamięci: okładki w pamięci wyrzucamy (zostają na dysku i wczytają się ponownie)
    func purgeMemory() { mem.removeAllObjects() }
    private let lock = NSLock()
    init() {
        mem.countLimit = 800
        mem.totalCostLimit = 80 << 20   // limit w bajtach rozpakowanych obrazków (liczonych w pikselach)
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
            // zmniejszanie od razu przy dekodowaniu (ImageIO): duża okładka nie jest najpierw rozpakowywana w pełnym rozmiarze
            if let d = d, let src = CGImageSourceCreateWithData(d as CFData, nil) {
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    img = UIImage(cgImage: cg)
                    self?.mem.setObject(img!, forKey: u as NSURL, cost: cg.width * cg.height * 4)
                }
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
