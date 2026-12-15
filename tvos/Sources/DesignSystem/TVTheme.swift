#if os(tvOS)
import SwiftUI

// MARK: - BynioTV na Apple TV: tokeny wyglądu („dekoder premium”)
// Wspólny katalog tvos/Sources jest też kompilowany w aplikacji macOS – dlatego cały plik działa tylko na tvOS.

enum TV {
    // kolory
    static let bg = Color(hex: "#0A0C12")
    static let bg2 = Color(hex: "#10131B")
    static let card = Color(hex: "#1B1E27")
    static let panel = Color(hex: "#171B26")
    static let active = Color(hex: "#303440")
    static let border = Color.white.opacity(0.12)
    static let borderSoft = Color.white.opacity(0.08)
    static let text = Color(hex: "#FAFAFC")
    static let text2 = Color(hex: "#BCBFCA")
    static let text3 = Color(hex: "#9095A4")
    static let gold = Color(hex: "#F0C482")
    static let goldBase = Color(hex: "#C8A672")
    static let goldDeep = Color(hex: "#B98A45")
    static let live = Color(hex: "#E83E49")
    static let focus = Color(hex: "#F8F8FA")
    static let focusText = Color(hex: "#0F121B")
    static let track = Color.white.opacity(0.16)
    /// tło wysuwanych paneli odtwarzacza
    static let sheet = Color(hex: "#10131B")

    // geometria (plansza 1920 × 1080 punktów)
    static let marginH: CGFloat = 84
    static let marginV: CGFloat = 55
    static let cardRadius: CGFloat = 18
    static let rowRadius: CGFloat = 16
    static let osdRadius: CGFloat = 30
    static let cardGap: CGFloat = 24
    static let sectionGap: CGFloat = 40
    /// szerokość wysuwanych paneli (lista kanałów, opcje, odcinki, napisy)
    static let sideWidth: CGFloat = 764
    /// górna krawędź treści pod paskiem nawigacji
    static let contentTop: CGFloat = 150

    // animacje (z uwzględnieniem „Ogranicz ruch”)
    static func focusAnim(_ reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.18) }
    static func panelAnim(_ reduce: Bool) -> Animation { reduce ? .linear(duration: 0.01) : .easeOut(duration: 0.26) }
}

/// Typografia: systemowy SF Pro w rozmiarach dla oglądania z kanapy.
enum TVFont {
    static let hero = Font.system(size: 74, weight: .bold)
    static let vodTitle = Font.system(size: 66, weight: .bold)
    static let liveTitle = Font.system(size: 50, weight: .bold)
    static let screen = Font.system(size: 50, weight: .bold)
    static let panelTitle = Font.system(size: 50, weight: .bold)
    static let section = Font.system(size: 34, weight: .semibold)
    static let channel = Font.system(size: 26, weight: .semibold)
    static let body = Font.system(size: 24)
    static let meta = Font.system(size: 24)
    static let hint = Font.system(size: 22, weight: .medium)
    static let clock = Font.system(size: 38, weight: .semibold).monospacedDigit()
    static let eyebrow = Font.system(size: 22, weight: .bold)
    static let small = Font.system(size: 20)
}

// MARK: - Drobne elementy

/// Zegar HH:mm (odświeżany co 20 s, jedna instancja na ekran).
struct TVClock: View {
    var font: Font = TVFont.clock
    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { c in
            Text(hm(c.date)).font(font).monospacedDigit().foregroundStyle(TV.text)
        }
    }
}

/// Złota etykieta nad tytułem, np. „LISTA KANAŁÓW”.
struct TVEyebrow: View {
    let t: String
    var color: Color = TV.gold
    init(_ t: String, color: Color = TV.gold) { self.t = t; self.color = color }
    var body: some View {
        Text(t.uppercased()).font(TVFont.eyebrow).tracking(2.2).foregroundStyle(color).lineLimit(1)
    }
}

/// Nagłówek wysuwanego panelu: złota etykieta i duży tytuł.
struct TVPanelHeader: View {
    let eyebrow: String
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !eyebrow.isEmpty { TVEyebrow(eyebrow) }
            Text(title).font(TVFont.panelTitle).foregroundStyle(TV.text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Znacznik „NA ŻYWO” (czerwony) albo „PAUZA” (złoty).
struct TVLiveBadge: View {
    var text = "NA ŻYWO"
    var color: Color = TV.live
    var size: CGFloat = 22
    var body: some View {
        HStack(spacing: size * 0.4) {
            Circle().fill(Color.white).frame(width: size * 0.36, height: size * 0.36)
            Text(text).font(.system(size: size, weight: .bold)).tracking(1.6)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, size * 0.7).padding(.vertical, size * 0.36)
        .background(RoundedRectangle(cornerRadius: size * 0.42, style: .continuous).fill(color))
    }
}

/// Obramowana plakietka parametru (np. „4K”, „HEVC”).
struct TVTag: View {
    let t: String
    var size: CGFloat = 22
    init(_ t: String, size: CGFloat = 22) { self.t = t; self.size = size }
    var body: some View {
        Text(t).font(.system(size: size, weight: .semibold)).foregroundStyle(TV.text)
            .padding(.horizontal, size * 0.5).padding(.vertical, size * 0.2)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.45), lineWidth: 1.5))
            .lineLimit(1)
    }
}

/// Cienki złoty pasek postępu z okrągłym znacznikiem (wartość liczona raz – bez osobnych zegarów na każdą kartę).
struct TVProgressBar: View {
    let value: Double
    var height: CGFloat = 6
    var knob = false
    var track: Color = TV.track
    var fill: Color = TV.gold
    var body: some View {
        GeometryReader { g in
            let v = CGFloat(max(0, min(1, value.isFinite ? value : 0)))
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(fill).frame(width: max(v > 0 ? height : 0, g.size.width * v))
                if knob && v > 0 {
                    Circle().fill(fill).frame(width: height * 2.4, height: height * 2.4)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .offset(x: g.size.width * v - height * 1.2)
                }
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
        }
        .frame(height: knob ? height * 2.4 : height)
    }
}

/// Postęp audycji EPG względem bieżącego czasu (jedna instancja w odtwarzaczu / podglądzie).
struct TVTimeProgress: View {
    let start: Date
    let end: Date
    var height: CGFloat = 8
    var knob = true
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { c in
            TVProgressBar(value: c.date.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)), height: height, knob: knob)
        }
    }
}

func tvProgress(_ e: EpgItem?, now: Date = Date()) -> Double {
    guard let e = e else { return 0 }
    return now.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))
}

/// Klasa jakości z rzeczywistej wysokości obrazu odtwarzacza (SD / HD / FHD / 4K).
func tvQuality(_ s: CGSize) -> String? {
    let h = Int(s.height)
    if h <= 0 { return nil }
    return h >= 2000 ? "4K" : h >= 1000 ? "FHD" : h >= 700 ? "HD" : "SD"
}

/// Polska odmiana: 1 źródło, 2 źródła, 5 źródeł.
func plSources(_ n: Int) -> String {
    let m10 = n % 10, m100 = n % 100
    if n == 1 { return "1 źródło" }
    if (2...4).contains(m10) && !(12...14).contains(m100) { return "\(n) źródła" }
    return "\(n) źródeł"
}

// MARK: - Podpowiedzi pilota

enum TVKey {
    case up, down, left, right, upDown, leftRight, ok, back, play, pause, text(String)
}

/// Klawisz pilota: strzałki jako złote symbole, przyciski jako złota obramowana plakietka.
struct TVKeyGlyph: View {
    let key: TVKey
    var size: CGFloat = 22
    var body: some View {
        switch key {
        case .up: arrow("chevron.up")
        case .down: arrow("chevron.down")
        case .left: arrow("chevron.left")
        case .right: arrow("chevron.right")
        case .upDown: HStack(spacing: 5) { arrow("chevron.up"); arrow("chevron.down") }
        case .leftRight: HStack(spacing: 5) { arrow("chevron.left"); arrow("chevron.right") }
        case .play: arrow("play")
        case .pause: arrow("pause")
        case .ok: chip("OK")
        case .back: chip("Wstecz")
        case .text(let t): chip(t)
        }
    }
    private func arrow(_ s: String) -> some View {
        Image(systemName: s).font(.system(size: size, weight: .bold)).foregroundStyle(TV.gold)
    }
    private func chip(_ t: String) -> some View {
        Text(t).font(.system(size: size * 0.92, weight: .bold)).foregroundStyle(TV.gold)
            .padding(.horizontal, size * 0.42).padding(.vertical, size * 0.12)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(TV.gold.opacity(0.85), lineWidth: 1.5))
    }
}

/// Jedna podpowiedź: klawisz i opis (element informacyjny – nie przejmuje fokusu).
struct TVHint: View {
    let key: TVKey
    let label: String
    init(_ key: TVKey, _ label: String) { self.key = key; self.label = label }
    var body: some View {
        HStack(spacing: 12) {
            TVKeyGlyph(key: key)
            Text(label).font(TVFont.hint).foregroundStyle(TV.text).lineLimit(1)
        }
        .fixedSize()
    }
}

/// Rząd podpowiedzi pilota.
struct TVHintBar: View {
    let items: [(TVKey, String)]
    var spacing: CGFloat = 40
    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, i in TVHint(i.0, i.1) }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Powierzchnie

extension View {
    /// Ciemna powierzchnia karty z subtelnym obramowaniem.
    func tvSurface(_ radius: CGFloat = TV.cardRadius, fill: Color = TV.card, border: Color = TV.borderSoft) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: 1))
    }
}

/// Tło wysuwanego panelu odtwarzacza (bez rozmywania obrazu – lekki gradient).
struct TVSheetBackground: View {
    var edge: Edge = .leading
    var body: some View {
        ZStack {
            LinearGradient(colors: [TV.sheet.opacity(0.98), TV.bg.opacity(0.97)], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: edge == .leading ? .trailing : .leading) { Rectangle().fill(TV.borderSoft).frame(width: 1) }
        .shadow(color: .black.opacity(0.45), radius: 30, x: edge == .leading ? 10 : -10)
    }
}

/// Selektor „◀  Nazwa  ▶” (kategoria, sezon) – informacyjny, zmiana strzałkami w bok.
struct TVSelectorBar: View {
    let title: String
    var enabled = true
    var body: some View {
        HStack {
            Image(systemName: "chevron.left").opacity(enabled ? 1 : 0.25)
            Spacer()
            Text(title).font(.system(size: 28, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Image(systemName: "chevron.right").opacity(enabled ? 1 : 0.25)
        }
        .font(.system(size: 26, weight: .semibold))
        .foregroundStyle(TV.gold)
        .padding(.horizontal, 26).frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .allowsHitTesting(false)
    }
}

/// Tło aplikacji: głęboki grafit z lekkim rozjaśnieniem u góry.
struct TVBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(hex: "#121621"), TV.bg, TV.bg], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
    }
}

/// Logo BynioTV: oryginalny byk i biało-złoty napis.
struct TVBrand: View {
    var logo: CGFloat = 68
    var text: CGFloat = 38
    var showName = true
    var body: some View {
        HStack(spacing: 14) {
            Image("Logo").resizable().scaledToFit().frame(width: logo, height: logo)
            if showName {
                (Text("Bynio").foregroundColor(TV.text) + Text("TV").foregroundColor(TV.gold))
                    .font(.system(size: text, weight: .heavy)).tracking(-0.8)
            }
        }
    }
}
#endif
