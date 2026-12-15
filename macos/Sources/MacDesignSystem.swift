import SwiftUI
import AppKit

// System stylów BynioTV na macOS: paleta, typografia i wspólne komponenty.
// Wyłącznie warstwa wizualna – żaden komponent nie zawiera logiki aplikacji.

/// Paleta. Stare nazwy (bg, side, panel, row, line, line2, soft, dim, light, dark, gold) zostają, bo używają ich wszystkie ekrany.
enum M {
    // tła
    static let bg = Color(hex: "#0B0B0F")
    static let side = Color(hex: "#101116")
    static let surface = Color(hex: "#18191F")
    static let active = Color(hex: "#24252D")
    static let panel = surface
    static let row = Color(hex: "#1E1F26")
    // linie
    static let border = Color(hex: "#292A32")
    static let line = border
    static let line2 = Color(hex: "#34353E")
    // tekst
    static let text = Color(hex: "#F5F5F7")
    static let text2 = Color(hex: "#A4A4AE")
    static let text3 = Color(hex: "#81818D")
    static let soft = text2
    static let dim = text3
    // akcenty
    static let gold = Color(hex: "#C8A672")
    static let goldHi = Color(hex: "#E4BD80")
    static let live = Color(hex: "#E44349")
    static let light = Color(hex: "#F2EEE6")
    static let dark = Color(hex: "#15130E")
    /// złoty przycisk: gradient z dwóch odcieni marki
    static let goldFill = LinearGradient(colors: [goldHi, gold], startPoint: .top, endPoint: .bottom)
    /// tło zaznaczenia (aktywna zakładka, kategoria, kanał)
    static let goldTint = gold.opacity(0.14)
    static let hover = Color.white.opacity(0.06)
}

/// Rozmiary pisma (systemowe SF Pro – SwiftUI samo wybiera wersję Display/Text).
enum MFont {
    static let hero = Font.system(size: 44, weight: .bold)
    static let screen = Font.system(size: 28, weight: .bold)
    static let section = Font.system(size: 21, weight: .semibold)
    static let cardTitle = Font.system(size: 15, weight: .semibold)
    static let nav = Font.system(size: 14, weight: .medium)
    static let meta = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let caps = Font.system(size: 11, weight: .semibold)
}

/// Długość animacji stanów (najechanie, wciśnięcie, zaznaczenie).
enum MMotion {
    static func ease(_ reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.18) }
}

struct MacPreviewKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

// MARK: - Napisy pomocnicze

/// Mała etykieta wielkimi literami (nad grupą elementów). Szara – złoto zostaje dla zaznaczeń i akcji.
struct MLabel: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View { Text(t.uppercased()).font(MFont.caps).tracking(1.4).foregroundStyle(M.text3) }
}

/// Nagłówek sekcji z opcjonalnym łączem po prawej („Zobacz wszystko”).
struct MSectionHeader: View {
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(MFont.section).foregroundStyle(M.text)
            Spacer(minLength: 12)
            if let a = action, let f = onAction {
                Button(action: f) { Text(a).font(.system(size: 13, weight: .medium)) }.buttonStyle(MLink())
            }
        }
    }
}

/// Znacznik „NA ŻYWO” (czerwony) albo stanu (szary).
struct MLiveBadge: View {
    var text = "NA ŻYWO"
    var red = true
    var body: some View {
        HStack(spacing: 5) {
            if red { Circle().fill(Color.white).frame(width: 5, height: 5) }
            Text(text).font(.system(size: 10.5, weight: .bold)).tracking(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).frame(height: 21)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(red ? M.live : Color.white.opacity(0.16)))
    }
}

/// Cienki pasek postępu ze złotym wypełnieniem.
struct MProgress: View {
    let value: Double
    var height: CGFloat = 3
    var track = Color.white.opacity(0.16)
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(M.gold).frame(width: g.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: height)
    }
}

/// Postęp audycji od `start` do `end` odświeżany co 20 s (jeden TimelineView na pasek, bez dodatkowych timerów).
struct MTimeProgress: View {
    let start: Date
    let end: Date
    var height: CGFloat = 3
    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { c in
            MProgress(value: c.date.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)), height: height)
        }
    }
}

// MARK: - Przyciski

/// Przycisk tekstowy: główny (złoty, ciemny tekst), zwykły (ciemna powierzchnia) albo cichy (bez tła).
struct MButton: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    var kind: Kind = .secondary
    var large = false
    init(primary: Bool = false, large: Bool = false) { kind = primary ? .primary : .secondary; self.large = large }
    init(_ kind: Kind, large: Bool = false) { self.kind = kind; self.large = large }
    func makeBody(configuration: Configuration) -> some View { ButtonBody(configuration: configuration, kind: kind, large: large) }

    struct ButtonBody: View {
        let configuration: Configuration
        let kind: Kind
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        private var fg: Color { kind == .primary ? M.dark : M.text }
        @ViewBuilder private var fill: some View {
            switch kind {
            case .primary: RoundedRectangle(cornerRadius: 11, style: .continuous).fill(M.goldFill).brightness(hover ? 0.04 : 0)
            case .secondary: RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? M.active : M.row)
            case .quiet: RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? M.hover : Color.clear)
            }
        }
        var body: some View {
            configuration.label
                .font(.system(size: large ? 15 : 13, weight: kind == .primary ? .semibold : .medium))
                .foregroundStyle(fg)
                .padding(.horizontal, large ? 22 : 15).frame(height: large ? 46 : 34)
                .background(fill)
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(kind == .secondary ? M.line2 : Color.clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .scaleEffect(configuration.isPressed && !reduce ? 0.97 : 1)
                .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .onHover { h in hover = h && enabled }
                .animation(MMotion.ease(reduce), value: hover)
                .animation(MMotion.ease(reduce), value: configuration.isPressed)
        }
    }
}

/// Okrągły przycisk z ikoną (sterowanie odtwarzaniem, ulubione, zamknięcie).
struct MIconButton: ButtonStyle {
    var size: CGFloat = 38
    /// złote wypełnienie (główny przycisk play/pauza)
    var gold = false
    /// półprzezroczyste tło na obrazie zamiast powierzchni aplikacji
    var onVideo = false
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View { IconBody(configuration: configuration, size: size, gold: gold, onVideo: onVideo, tint: tint) }

    struct IconBody: View {
        let configuration: Configuration
        let size: CGFloat
        let gold: Bool
        let onVideo: Bool
        let tint: Color?
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        private var base: Color { onVideo ? Color.black.opacity(0.35) : Color.clear }
        var body: some View {
            configuration.label
                .font(.system(size: gold ? size * 0.34 : size * 0.36, weight: .semibold))
                .foregroundStyle(gold ? M.dark : (tint ?? M.text))
                .frame(width: size, height: size)
                .background {
                    if gold { Circle().fill(M.goldFill).brightness(hover ? 0.05 : 0) }
                    else { Circle().fill(hover ? Color.white.opacity(onVideo ? 0.18 : 0.08) : base) }
                }
                .overlay { if !gold && !onVideo { Circle().strokeBorder(M.line2, lineWidth: 1) } }
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed && !reduce ? 0.94 : 1)
                .opacity(enabled ? 1 : 0.35)
                .onHover { h in hover = h && enabled }
                .animation(MMotion.ease(reduce), value: hover)
                .animation(MMotion.ease(reduce), value: configuration.isPressed)
        }
    }
}

/// Przycisk z ikoną i podpisem na obrazie (Lista kanałów, Program, Opcje) – bez obramowania, z podświetleniem.
struct MGlass: ButtonStyle {
    var primary = false
    var selected = false
    func makeBody(configuration: Configuration) -> some View { GlassBody(configuration: configuration, primary: primary, selected: selected) }
    struct GlassBody: View {
        let configuration: Configuration
        let primary: Bool
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(primary ? M.dark : (selected ? M.goldHi : M.text))
                .padding(.horizontal, 12).frame(minWidth: 40, minHeight: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(primary ? AnyShapeStyle(M.goldFill) : AnyShapeStyle(selected ? M.gold.opacity(0.18) : (hover ? Color.white.opacity(0.14) : Color.clear))))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .scaleEffect(configuration.isPressed && !reduce ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.35)
                .onHover { h in hover = h && enabled }
                .animation(MMotion.ease(reduce), value: hover)
        }
    }
}

/// Przycisk-pigułka (wybór źródła, dźwięk w pasku odtwarzania).
struct MPill: ButtonStyle {
    var gold = false
    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration, gold: gold) }
    struct PillBody: View {
        let configuration: Configuration
        let gold: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: gold ? .semibold : .medium))
                .foregroundStyle(gold ? M.dark : M.text)
                .padding(.horizontal, 12).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(gold ? AnyShapeStyle(M.goldFill) : AnyShapeStyle(hover ? M.active : Color.clear)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(gold ? Color.clear : M.line2, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .onHover { h in hover = h && enabled }
                .animation(MMotion.ease(reduce), value: hover)
        }
    }
}

/// Łącze tekstowe w kolorze akcentu („Zobacz wszystko”).
struct MLink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LinkBody(configuration: configuration) }
    struct LinkBody: View {
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(hover ? M.goldHi : M.gold)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

/// Wiersz listy. Zaznaczenie: złote tło i złota kreska (`accent`) albo jasne wypełnienie (stary styl list z ciemnym tekstem).
struct MRow: ButtonStyle {
    var selected = false
    var radius: CGFloat = 10
    var accent = false
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, selected: selected, radius: radius, accent: accent) }
    struct RowBody: View {
        let configuration: Configuration
        let selected: Bool
        let radius: CGFloat
        let accent: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        private var fill: Color {
            if selected { return accent ? M.goldTint : W.focusFill }
            return hover ? M.hover : Color.clear
        }
        var body: some View {
            configuration.label
                .foregroundStyle(selected && !accent ? M.bg : (selected ? M.goldHi : M.text))
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
                .overlay(alignment: .leading) { if selected && accent { Capsule().fill(M.gold).frame(width: 3).padding(.vertical, 8) } }
                .contentShape(Rectangle())
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .onHover { h in hover = h && enabled }
                .animation(MMotion.ease(reduce), value: hover)
        }
    }
}

/// Pozycja paska bocznego: ikona i nazwa (szeroki) albo sama ikona z podpowiedzią (kompaktowy).
struct MRail: ButtonStyle {
    var selected = false
    var compact = false
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View { RailBody(configuration: configuration, selected: selected, compact: compact, tint: tint) }
    struct RailBody: View {
        let configuration: Configuration
        let selected: Bool
        let compact: Bool
        let tint: Color?
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(tint ?? (selected ? M.goldHi : (hover ? M.text : Color(hex: "#C4C4CC"))))
                .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
                .frame(width: compact ? 48 : nil, height: 44)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(selected ? M.goldTint : (hover ? M.hover : Color.clear)))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hover = $0 }
                .animation(MMotion.ease(reduce), value: hover)
        }
    }
}

/// Karta-przycisk: jednolita powierzchnia, po najechaniu jaśniejsza z delikatną obwódką.
struct MCardButton: ButtonStyle {
    var radius: CGFloat = 14
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration, radius: radius) }
    struct CardBody: View {
        let configuration: Configuration
        let radius: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? M.active : M.surface))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(hover ? Color.white.opacity(0.14) : Color.white.opacity(0.04), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .scaleEffect(configuration.isPressed && !reduce ? 0.985 : 1)
                .onHover { hover = $0 }
                .animation(MMotion.ease(reduce), value: hover)
        }
    }
}

/// Przycisk bez własnego tła, który tylko lekko się podświetla (plakaty, miniatury).
struct MPlain: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1).contentShape(Rectangle())
    }
}

// MARK: - Powierzchnie i pola

/// Karta (powierzchnia z zaokrąglonymi rogami), bez obramowania.
struct MCard: ViewModifier {
    var pad: CGFloat = 18
    var radius: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(pad)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(M.surface))
    }
}
extension View {
    func mCard(_ pad: CGFloat = 16, radius: CGFloat = 16) -> some View { modifier(MCard(pad: pad, radius: radius)) }
}

/// Pole tekstowe (filtry list): ciemna powierzchnia, subtelna obwódka, opcjonalna lupa.
struct MField: ViewModifier {
    var width: CGFloat? = nil
    var icon = true
    func body(content: Content) -> some View {
        HStack(spacing: 8) {
            if icon { Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(M.text3) }
            content.textFieldStyle(.plain).font(.system(size: 13))
        }
        .padding(.horizontal, 12).frame(width: width, height: 34)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(M.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(M.border, lineWidth: 1))
    }
}

/// Grupa ustawień w stylu macOS: zaokrąglona powierzchnia, wiersze rozdzielone cienką linią.
struct MGroup<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = title { Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(M.text2).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(M.surface))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.05), lineWidth: 1))
            if let f = footer { Text(f).font(.system(size: 11.5)).foregroundStyle(M.text3).padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// Wiersz grupy ustawień: treść z marginesami i linia oddzielająca od następnego wiersza.
struct MGroupRow<Content: View>: View {
    var divider = true
    let content: Content
    init(divider: Bool = true, @ViewBuilder content: () -> Content) { self.divider = divider; self.content = content() }
    var body: some View {
        VStack(spacing: 0) {
            content.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            if divider { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.leading, 14) }
        }
    }
}

/// Złota poświata za logo i ciemne przejścia – tło banerów, gdy nie ma grafiki.
struct MStageBackground: View {
    var glowAt = UnitPoint(x: 0.76, y: 0.45)
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "#17151A"), Color(hex: "#0E0E12")], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [M.gold.opacity(0.30), M.gold.opacity(0.08), .clear], center: glowAt, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Color(hex: "#3A2A1A").opacity(0.55), .clear], center: UnitPoint(x: 0.95, y: 1.0), startRadius: 0, endRadius: 360)
        }
    }
}
