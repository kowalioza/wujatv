#if os(tvOS)
import SwiftUI

// MARK: - Style fokusu
// Trzy rozróżnialne stany:
//  • FOCUSED – element wskazywany pilotem: białe tło i ciemny tekst (wiersze) albo biała ramka (karty, plakaty),
//  • SELECTED – wybrana kategoria / zakładka: złoty tekst (bez tła),
//  • PLAYING – odtwarzany kanał / odcinek: złoty pasek z lewej i złota ikona w treści.

/// Wiersz listy (kanał, opcja, odcinek, kategoria). Bez powiększenia – lista się nie przesuwa.
/// Teksty w środku używają stylów .primary / .secondary, więc przy fokusie same robią się ciemne.
struct TVRowStyle: ButtonStyle {
    var selected = false
    var playing = false
    var radius: CGFloat = TV.rowRadius
    var padH: CGFloat = 20
    var padV: CGFloat = 12
    /// cienka linia pod wierszem, gdy nie ma fokusu (jak w projektach list)
    var separator = true
    /// tło wiersza bez fokusu
    var idleFill: Color = .clear
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, s: self) }

    struct RowBody: View {
        let configuration: Configuration
        let s: TVRowStyle
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: s.radius, style: .continuous)
            configuration.label
                .padding(.horizontal, s.padH).padding(.vertical, s.padV)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(focused ? TV.focusText : (s.selected ? TV.gold : TV.text))
                .background(shape.fill(focused ? TV.focus : (s.playing ? TV.gold.opacity(0.10) : s.idleFill)))
                .overlay(alignment: .leading) {
                    if s.playing && !focused { Capsule().fill(TV.gold).frame(width: 5).padding(.vertical, 12).padding(.leading, 2) }
                }
                .overlay(alignment: .bottom) {
                    if s.separator && !focused { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 4) }
                }
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 8)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Plakat / karta / kafel: biała ramka 4 pt i delikatne powiększenie.
struct TVCardStyle: ButtonStyle {
    var radius: CGFloat = TV.cardRadius
    var scale: CGFloat = 1.04
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration, radius: radius, scale: scale) }

    struct CardBody: View {
        let configuration: Configuration
        let radius: CGFloat
        let scale: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            configuration.label
                .overlay(
                    RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
                        .strokeBorder(TV.focus, lineWidth: 4.5)
                        .padding(-6)
                        .opacity(focused ? 1 : 0)
                )
                .scaleEffect(configuration.isPressed ? 0.98 : (focused && !reduce ? scale : 1))
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 14)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Przycisk: główny – jasnozłoty, zwykły – grafitowy; przy fokusie biały z ciemnym tekstem.
struct TVButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, light }
    var kind: Kind = .secondary
    var size: CGFloat = 28
    func makeBody(configuration: Configuration) -> some View { ButtonBody(configuration: configuration, kind: kind, size: size) }

    struct ButtonBody: View {
        let configuration: Configuration
        let kind: Kind
        let size: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            let fill: Color = focused ? TV.focus : (kind == .primary ? TV.gold : (kind == .light ? TV.focus.opacity(0.92) : Color.white.opacity(0.10)))
            let fg: Color = focused || kind != .secondary ? TV.focusText : TV.text
            configuration.label
                .font(.system(size: size, weight: .semibold))
                .labelStyle(TVLabelStyle())
                .foregroundStyle(fg)
                .padding(.horizontal, size * 1.1).padding(.vertical, size * 0.55)
                .background(Capsule().fill(fill))
                .overlay(Capsule().strokeBorder(kind == .secondary && !focused ? TV.border : Color.clear, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : (focused && !reduce ? 1.05 : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 10)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Ikona i tekst etykiety z równym odstępem.
struct TVLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) { configuration.icon; configuration.title }
    }
}

/// Zakładka górnej nawigacji: otwarta sekcja – złoty tekst i kreska, wskazana pilotem – białe tło.
struct TVTabStyle: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View { TabBody(configuration: configuration, active: active) }

    struct TabBody: View {
        let configuration: Configuration
        let active: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: active ? .semibold : .medium))
                .foregroundStyle(focused ? TV.focusText : (active ? TV.gold : TV.text.opacity(0.86)))
                .padding(.horizontal, 24).padding(.vertical, 13)
                .background(Capsule().fill(focused ? TV.focus : Color.clear))
                .overlay(alignment: .bottom) {
                    if active && !focused { Capsule().fill(TV.gold).frame(height: 3.5).padding(.horizontal, 26).offset(y: 4) }
                }
                .scaleEffect(focused && !reduce ? 1.04 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 16, y: 8)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Kategoria w kolumnie: wybrana – złoty tekst, fokus – białe tło.
struct TVCategoryStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        TVRowStyle(selected: selected, radius: 14, padH: 20, padV: 15).makeBody(configuration: configuration)
    }
}
#endif
