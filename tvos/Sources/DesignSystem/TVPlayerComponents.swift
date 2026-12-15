#if os(tvOS)
import SwiftUI

// MARK: - Elementy odtwarzacza (Live TV i VOD)

/// Przyciemnienie górnej i dolnej części obrazu pod OSD – lekkie gradienty zamiast rozmywania transmisji.
struct TVScrim: View {
    var top: CGFloat = 230
    var bottom: CGFloat = 560
    var bottomOpacity: Double = 0.82
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(0.62), Color.black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: top)
            Spacer(minLength: 0)
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0),
                                   .init(color: .black.opacity(bottomOpacity * 0.55), location: 0.45),
                                   .init(color: .black.opacity(bottomOpacity), location: 1)],
                           startPoint: .top, endPoint: .bottom).frame(height: bottom)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Komunikat odtwarzacza (np. „Przełączam na zapasowe źródło”) u góry ekranu.
struct TVNotice: View {
    let text: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "info.circle.fill").foregroundStyle(TV.gold)
            Text(text).multilineTextAlignment(.leading)
        }
        .font(.system(size: 25, weight: .medium)).foregroundStyle(TV.text)
        .padding(.horizontal, 30).padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(TV.sheet.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(TV.border, lineWidth: 1))
        .frame(maxWidth: 1300)
        .frame(maxHeight: .infinity, alignment: .top).padding(.top, 132)
        .allowsHitTesting(false)
    }
}

/// Kanał się włącza: logo stacji i subtelny wskaźnik zamiast pustego czarnego ekranu.
struct TVStarting: View {
    let ch: Channel
    var body: some View {
        VStack(spacing: 30) {
            Logo(url: ch.icon, name: ch.name, inset: 0.1, radius: 18).frame(width: 320, height: 180).id(ch.id)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
            HStack(spacing: 16) {
                ProgressView()
                Text(ch.name).font(.system(size: 26, weight: .medium)).foregroundStyle(TV.text2).lineLimit(1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Plansza braku sygnału (aplikacja ponawia sama, pilot działa jak zwykle).
struct TVNoSignal: View {
    let why: String
    var channel: Channel? = nil
    var body: some View {
        VStack(spacing: 18) {
            if let c = channel { Logo(url: c.icon, name: c.name, inset: 0.1, radius: 14).frame(width: 220, height: 124).opacity(0.85).padding(.bottom, 6) }
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 50, weight: .light)).foregroundStyle(TV.text2)
            Text("Brak sygnału").font(.system(size: 42, weight: .bold)).foregroundStyle(TV.text)
            Text(why).font(.system(size: 25)).foregroundStyle(TV.text2).multilineTextAlignment(.center).lineLimit(3)
            HStack(spacing: 34) {
                TVHint(.upDown, "Inny kanał")
                TVHint(.right, "Opcje i zapasowe źródło")
            }
            .padding(.top, 8)
            Text("Ponawiam automatycznie").font(.system(size: 21)).foregroundStyle(TV.text3)
        }
        .padding(.horizontal, 56).padding(.vertical, 40).frame(maxWidth: 940)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(TV.sheet.opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(TV.border, lineWidth: 1))
        .allowsHitTesting(false)
    }
}

/// Ciemny panel OSD: grafitowy gradient, cienkie obramowanie, cień.
extension View {
    func tvOSDPanel(radius: CGFloat = TV.osdRadius) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: "#1A1E2A").opacity(0.94), Color(hex: "#10131B").opacity(0.96)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 34, y: 16)
    }
}
#endif
