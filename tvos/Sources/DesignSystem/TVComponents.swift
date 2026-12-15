#if os(tvOS)
import SwiftUI

// MARK: - Wspólne komponenty ekranów tvOS

/// Nagłówek sekcji z opcjonalnym przyciskiem „Wszystkie ›”.
struct TVSectionHeader: View {
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .center) {
            Text(title).font(TVFont.section).foregroundStyle(TV.text).lineLimit(1)
            Spacer()
            if let a = action, let f = onAction {
                Button(action: f) {
                    HStack(spacing: 10) { Text(a); Image(systemName: "chevron.right").font(.system(size: 20, weight: .bold)) }
                }
                .buttonStyle(TVPillLinkStyle())
            }
        }
        .padding(.horizontal, TV.marginH)
    }
}

/// Mały przycisk „Wszystkie ›”: złoty tekst na grafitowym tle, fokus – białe tło.
struct TVPillLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LinkBody(configuration: configuration) }
    struct LinkBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            configuration.label
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(focused ? TV.focusText : TV.gold)
                .padding(.horizontal, 22).padding(.vertical, 10)
                .background(Capsule().fill(focused ? TV.focus : Color.white.opacity(0.07)))
                .scaleEffect(focused && !reduce ? 1.05 : 1)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Półka pozioma (karty nie są obcinane przy powiększeniu).
struct TVShelf<C: View>: View {
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    var spacing: CGFloat = TV.cardGap
    @ViewBuilder var content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TVSectionHeader(title: title, action: action, onAction: onAction)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) { content() }
                    .padding(.horizontal, TV.marginH).padding(.vertical, 26)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// Pusty stan / brak wyników.
struct TVEmpty: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: icon).font(.system(size: 56, weight: .light)).foregroundStyle(TV.text3)
            Text(text).font(.system(size: 26)).foregroundStyle(TV.text2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(48)
    }
}

// MARK: - Kanały

/// Treść wiersza kanału: numer, logo, nazwa, bieżąca audycja, pasek postępu i znacznik odtwarzania.
struct TVChannelLine: View {
    let ch: Channel
    var num: Int? = nil
    var name: String? = nil
    var playing = false
    var logoW: CGFloat = 104
    var logoH: CGFloat = 60
    var dim = false
    @State private var now: EpgItem?
    var body: some View {
        HStack(spacing: 18) {
            if let n = num {
                Text(String(format: "%02d", n)).font(.system(size: 24, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.secondary).frame(minWidth: 40, alignment: .leading)
            }
            Logo(url: ch.icon, name: ch.name, inset: 0.1).frame(width: logoW, height: logoH)
            VStack(alignment: .leading, spacing: 5) {
                Text(name ?? ch.name).font(.system(size: 27, weight: .semibold)).lineLimit(1).opacity(dim ? 0.45 : 1)
                Text(now?.title ?? " ").font(.system(size: 22)).foregroundStyle(.secondary).lineLimit(1)
                TVProgressBar(value: tvProgress(now), height: 4).opacity(now == nil ? 0 : 1).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if playing {
                Image(systemName: "waveform").font(.system(size: 28, weight: .semibold)).symbolRenderingMode(.monochrome)
            }
        }
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

/// Kafel kanału (Start, Ulubione, Szukaj): ciemna powierzchnia, wyśrodkowane logo, audycja, godziny i postęp.
struct TVChannelTile: View {
    let ch: Channel
    var width: CGFloat = 276
    @State private var now: EpgItem?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Logo(url: ch.icon, name: ch.name, inset: 0.06, radius: 10)
                .frame(width: width * 0.62, height: 72)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
            Text(now?.title ?? ch.name).font(.system(size: 25, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1)
            Text(now.map { "\(hm($0.start)) – \(hm($0.end))" } ?? " ").font(.system(size: 21)).monospacedDigit().foregroundStyle(TV.text2).lineLimit(1)
            TVProgressBar(value: tvProgress(now), height: 5).opacity(now == nil ? 0.25 : 1).padding(.top, 6)
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .frame(width: width, height: 206, alignment: .topLeading)
        .tvSurface(TV.cardRadius)
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

// MARK: - Filmy i seriale

/// Plakat 2:3: okładka, oceny IMDb / Filmweb (oryginalne logotypy), ulubione, postęp, tytuł i rok.
struct TVPoster: View {
    let title: String
    let icon: String?
    var rating: String? = nil
    var kind: String? = nil
    var fav = false
    var progress: Double = 0
    var width: CGFloat = 236
    @State private var loaded: [(String, String)] = []
    var body: some View {
        let ct = cleanTitle(title)
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottom) {
                ZStack {
                    LinearGradient(colors: [Color(hex: "#262A35"), Color(hex: "#171A22")], startPoint: .top, endPoint: .bottom)
                    Text(ct.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(TV.text2).multilineTextAlignment(.center).padding(16)
                    ArtImage(url: icon, name: title, kind: kind, maxPixel: 500)
                }
                .frame(width: width, height: width * 1.5).clipped()
                if progress > 0 { TVProgressBar(value: progress, height: 5).padding(.horizontal, 14).padding(.bottom, 12) }
            }
            .overlay(alignment: .topLeading) {
                if !loaded.isEmpty {
                    VStack(alignment: .leading, spacing: 6) { ForEach(loaded, id: \.0) { c in RatingChip(source: c.0, value: c.1, compact: true) } }.padding(12)
                } else if let r = rating, let v = Double(r), v > 0 {
                    Text("★ " + String(format: "%.1f", v).replacingOccurrences(of: ".", with: ","))
                        .font(.system(size: 21, weight: .semibold)).monospacedDigit().foregroundStyle(TV.text)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.72)))
                        .padding(12)
                }
            }
            .overlay(alignment: .topTrailing) {
                if fav {
                    Image(systemName: "heart.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(TV.gold)
                        .padding(9).background(Circle().fill(Color.black.opacity(0.65))).padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ct.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1)
                if let y = ct.year { Text(String(y)).font(.system(size: 20)).foregroundStyle(TV.text3).layoutPriority(1) }
            }
            .padding(.horizontal, 4)
            .frame(width: width, alignment: .leading)
        }
        // oceny jak w dotychczasowej okładce: z pamięci albo z serwisów, z opóźnieniem przy szybkim przewijaniu
        .task(id: title) {
            guard let k = kind else { return }
            let omdb = Store.shared.settings.omdbKey
            if let c = RatingCache.shared.get((k == "s" ? "s:" : "m:") + title, wantImdb: !omdb.isEmpty) { loaded = c.chips; return }
            loaded = []
            try? await Task.sleep(nanoseconds: 450_000_000)
            if Task.isCancelled { return }
            if let r = await MetaService.shared.ratings(name: title, series: k == "s", omdbKey: omdb), !Task.isCancelled { loaded = r.chips }
        }
    }
}

/// Karta 16:9 („Kontynuuj oglądanie”): kadr, postęp, tytuł i podpis.
struct TVWideCard: View {
    let title: String
    let image: String?
    var kind: String? = nil
    var subtitle: String? = nil
    var progress: Double = 0
    var width: CGFloat = 408
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                ZStack {
                    LinearGradient(colors: [Color(hex: "#262A35"), Color(hex: "#171A22")], startPoint: .top, endPoint: .bottom)
                    Text(title).font(.system(size: 24, weight: .semibold)).foregroundStyle(TV.text2).multilineTextAlignment(.center).padding(16)
                    ArtImage(url: image, name: title, kind: kind, maxPixel: 700)
                }
                .frame(width: width, height: width * 9 / 16).clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                if progress > 0 { TVProgressBar(value: progress, height: 6).padding(.horizontal, 16).padding(.bottom, 14) }
            }
            .clipShape(RoundedRectangle(cornerRadius: TV.cardRadius, style: .continuous))
            Text(title).font(.system(size: 25, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1).frame(width: width, alignment: .leading)
            if let s = subtitle { Text(s).font(.system(size: 21)).foregroundStyle(TV.text2).lineLimit(1).frame(width: width, alignment: .leading) }
        }
    }
}

/// Opcja w panelu ustawień odtwarzacza: ikona, nazwa, bieżąca wartość.
struct TVOptionLine: View {
    let icon: String
    let title: String
    let value: String
    var chevron = false
    var adjustable = false
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: icon).font(.system(size: 27, weight: .medium)).frame(width: 40)
            Text(title).font(.system(size: 29, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 12)
            if adjustable && focused { Image(systemName: "chevron.left").font(.system(size: 20, weight: .bold)).opacity(0.6) }
            if !value.isEmpty {
                Text(value).font(.system(size: 26, weight: .medium)).lineLimit(1)
                    .foregroundStyle(focused ? TV.focusText.opacity(0.75) : TV.gold)
            }
            if adjustable && focused { Image(systemName: "chevron.right").font(.system(size: 20, weight: .bold)).opacity(0.6) }
            if chevron { Image(systemName: "chevron.right").font(.system(size: 24, weight: .semibold)).foregroundStyle(focused ? TV.focusText : TV.gold) }
        }
        .frame(minHeight: 50)
    }
}
#endif
