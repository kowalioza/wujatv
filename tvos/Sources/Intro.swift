import SwiftUI

/// Intro przy zimnym starcie aplikacji (3 s) w stylu oprawy kanału telewizyjnego: ukośne złote plansze przelatują przez ekran,
/// zza nich obraca się logo, obok wysuwa się napis „Bynio” ze złotą plakietką „TV” i podpisem, na końcu plansza zmiata kadr i odsłania aplikację.
/// Wspólne dla Apple TV i macOS. Cała animacja jest funkcją czasu (jedna oś 0…3 s), więc wygląda tak samo na obu systemach.
struct IntroView: View {
    static let length: Double = 3.0
    let done: () -> Void
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(start)
            GeometryReader { g in
                IntroFrame(t: t, size: g.size)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(nanoseconds: UInt64(IntroView.length * 1_000_000_000))
            done()
        }
    }
}

/// Nakłada intro na widok i zdejmuje je po zakończeniu (albo wcześniej – `IntroGate.skip()`).
struct IntroOverlay: ViewModifier {
    @ObservedObject var gate = IntroGate.shared
    func body(content: Content) -> some View {
        ZStack {
            content
            if gate.on { IntroView { gate.on = false } }
        }
    }
}

final class IntroGate: ObservableObject {
    static let shared = IntroGate()
    @Published var on = true
    func skip() { if on { on = false } }
}

/// Jedna klatka intro dla chwili `t` (sekundy od startu).
private struct IntroFrame: View {
    let t: Double
    let size: CGSize

    private static let gold = Color(hex: "#C8A672")
    private static let gold2 = Color(hex: "#F1DDB4")
    private static let goldDark = Color(hex: "#B08E5C")
    private static let bg = Color(hex: "#0C0C10")
    private static let slabFill = LinearGradient(stops: [.init(color: Color(hex: "#B08E5C"), location: 0), .init(color: Color(hex: "#C8A672"), location: 0.4), .init(color: Color(hex: "#F1DDB4"), location: 1)],
                                                 startPoint: .leading, endPoint: .trailing)

    // postęp 0…1 między chwilami a i b
    private func seg(_ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
    private func easeOut(_ p: Double) -> Double { 1 - pow(1 - p, 3) }
    private func easeInOut(_ p: Double) -> Double { p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2 }
    private func backOut(_ p: Double) -> Double { let c = 1.70158; return 1 + (c + 1) * pow(p - 1, 3) + c * pow(p - 1, 2) }
    private func mix(_ a: Double, _ b: Double, _ p: Double) -> CGFloat { CGFloat(a + (b - a) * p) }
    /// połowa poziomego przesunięcia ukośnej krawędzi (nachylenie 18°) na wysokości kadru
    private var k: CGFloat { size.height * 0.5 * 0.3249 }

    var body: some View {
        let u = size.width / 100                       // jednostka: 1% szerokości kadru
        let mid = CGPoint(x: size.width / 2, y: size.height * 0.47)
        let out = easeInOut(seg(2.52, 3.0))
        let edge = mix(-20, 140, out) * u              // górny punkt krawędzi, która na końcu zmiata kadr
        ZStack {
            ZStack {
                IntroFrame.bg
                stripes(u)
                floor(u)
                ticks(u)
                lockup(u).position(mid)
                flare(u).position(mid)
                star(u).position(mid)
                slab(u, delay: 0.18).fill(Color(hex: "#1B1B22"))
                slab(u, delay: 0.09).fill(Color(hex: "#8F7448"))
                slab(u, delay: 0).fill(IntroFrame.slabFill)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .mask(wipeMask(edge))
            if out > 0 { para(left: edge - k - 12 * u, width: 24 * u).fill(IntroFrame.slabFill) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// równoległobok na całą wysokość kadru (ukośne plansze)
    private func para(left: CGFloat, width: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: left + k, y: -1))
        p.addLine(to: CGPoint(x: left + width + k, y: -1))
        p.addLine(to: CGPoint(x: left + width - k, y: size.height + 1))
        p.addLine(to: CGPoint(x: left - k, y: size.height + 1))
        p.closeSubpath()
        return p
    }

    /// widoczna część kadru: na prawo od ukośnej krawędzi (na końcu krawędź przesuwa się w prawo i odsłania aplikację)
    private func wipeMask(_ edge: CGFloat) -> Path {
        var p = Path()
        let far = size.width * 2
        p.move(to: CGPoint(x: edge, y: -1))
        p.addLine(to: CGPoint(x: far, y: -1))
        p.addLine(to: CGPoint(x: far, y: size.height + 1))
        p.addLine(to: CGPoint(x: edge - 2 * k, y: size.height + 1))
        p.closeSubpath()
        return p
    }

    // MARK: tło
    private func stripes(_ u: CGFloat) -> some View {
        let shift = CGFloat(seg(0, 3)) * 3.2 * u
        let lean = size.height * 0.4663              // pasy pochylone o 25° od pionu
        var p = Path()
        var x = -lean - 3.2 * u
        while x < size.width + 3.2 * u {
            p.move(to: CGPoint(x: x + shift, y: size.height))
            p.addLine(to: CGPoint(x: x + shift + lean, y: 0))
            x += 3.2 * u
        }
        return p.stroke(IntroFrame.gold.opacity(0.045), lineWidth: 0.5 * u).opacity(seg(0, 0.45))
    }

    private func floor(_ u: CGFloat) -> some View {
        let d = 80 * u
        return Circle()
            .fill(RadialGradient(colors: [IntroFrame.gold.opacity(0.22), IntroFrame.gold.opacity(0)], center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
            .scaleEffect(x: 1, y: 26.0 / 80.0)
            .opacity(seg(0.42, 1.02))
            .position(x: size.width / 2, y: size.height * 0.64 + 13 * u)
    }

    private func ticks(_ u: CGFloat) -> some View {
        let p = easeOut(seg(0.66, 1.08))
        let m = 4 * u, l = 3 * u
        let w = size.width, h = size.height
        var path = Path()
        // cztery narożniki kadru
        path.move(to: CGPoint(x: m, y: m + l)); path.addLine(to: CGPoint(x: m, y: m)); path.addLine(to: CGPoint(x: m + l, y: m))
        path.move(to: CGPoint(x: w - m - l, y: m)); path.addLine(to: CGPoint(x: w - m, y: m)); path.addLine(to: CGPoint(x: w - m, y: m + l))
        path.move(to: CGPoint(x: m, y: h - m - l)); path.addLine(to: CGPoint(x: m, y: h - m)); path.addLine(to: CGPoint(x: m + l, y: h - m))
        path.move(to: CGPoint(x: w - m - l, y: h - m)); path.addLine(to: CGPoint(x: w - m, y: h - m)); path.addLine(to: CGPoint(x: w - m, y: h - m - l))
        return path.stroke(IntroFrame.gold.opacity(0.6), lineWidth: max(1, 0.2 * u))
            .scaleEffect(mix(1.04, 1, p))
            .opacity(p)
    }

    private func slab(_ u: CGFloat, delay: Double) -> Path {
        let p = easeInOut(seg(0.06 + delay, 0.81 + delay))
        return para(left: mix(-75, 135, p) * u, width: 46 * u)
    }

    // MARK: znak: logo | Bynio TV + podpis
    private func lockup(_ u: CGFloat) -> some View {
        let slide = easeInOut(seg(0.84, 1.32))
        return HStack(alignment: .center, spacing: 2.4 * u) {
            logo(u).offset(x: mix(16.2, 0, slide) * u)
            Capsule()
                .fill(LinearGradient(colors: [IntroFrame.gold2, IntroFrame.gold], startPoint: .top, endPoint: .bottom))
                .frame(width: max(1, 0.3 * u), height: 11.5 * u)
                .scaleEffect(x: 1, y: CGFloat(easeOut(seg(0.9, 1.26))))
            wordmark(u)
        }
        .fixedSize()
    }

    private func logo(_ u: CGFloat) -> some View {
        let w = 17 * u
        let turn = easeOut(seg(0.33, 0.96))
        let sc: CGFloat = t < 0.96 ? mix(0.78, 1, turn) : mix(1, 1.035, seg(0.96, 3))
        return Image("Logo").resizable().scaledToFit()
            .frame(width: w, height: w)
            .shadow(color: .black.opacity(0.65), radius: 1.4 * u, y: 1 * u)
            .overlay(alignment: .top) {
                // odbicie w „podłodze studia”
                Image("Logo").resizable().scaledToFit()
                    .frame(width: w, height: w)
                    .scaleEffect(x: 1, y: -1)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.55)], startPoint: .top, endPoint: .bottom))
                    .opacity(0.16)
                    .offset(y: w * 0.96)
            }
            .scaleEffect(sc)
            .rotation3DEffect(.degrees(Double(mix(-62, 0, turn))), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .opacity(seg(0.33, 0.45))
    }

    private func wordmark(_ u: CGFloat) -> some View {
        let reveal = easeOut(seg(0.99, 1.44))
        let badge = backOut(seg(1.29, 1.59))
        let strapP = easeOut(seg(1.5, 1.98))
        let fs = 6.4 * u
        return HStack(alignment: .center, spacing: 0.9 * u) {
            Text("Bynio")
                .font(.system(size: fs, weight: .heavy)).tracking(-0.02 * fs)
                .foregroundStyle(W.textPrimary)
                .mask(Rectangle().padding(.vertical, -fs * 0.2).scaleEffect(x: CGFloat(reveal), y: 1, anchor: .leading))
                .offset(x: mix(-2.4, 0, reveal) * u)
            Text("TV")
                .font(.system(size: fs, weight: .heavy)).tracking(-0.02 * fs)
                .foregroundStyle(Color(hex: "#15130E"))
                .padding(.horizontal, 1 * u).padding(.vertical, 0.1 * u)
                .background(RoundedRectangle(cornerRadius: 0.7 * u, style: .continuous).fill(LinearGradient(colors: [IntroFrame.gold2, IntroFrame.gold], startPoint: .top, endPoint: .bottom)))
                .scaleEffect(seg(1.29, 1.59) > 0 ? CGFloat(badge) : 0)
        }
        .fixedSize()
        .overlay(alignment: .bottomLeading) {
            Text("TELEWIZJA · FILMY · SERIALE")
                .font(.system(size: 1.22 * u, weight: .semibold))
                .tracking(mix(0.9, 0.42, strapP) * 1.22 * u)
                .foregroundStyle(Color(hex: "#D2D2D7"))
                .fixedSize()
                .opacity(strapP)
                .alignmentGuide(.bottom) { _ in -1.4 * u }
                .padding(.leading, 0.2 * u)
        }
    }

    // MARK: światło
    private func flare(_ u: CGFloat) -> some View {
        let a = seg(1.2, 1.5), b = seg(1.5, 1.86)
        let x: CGFloat = b > 0 ? mix(0, 10, b) : mix(-12, 0, a)
        let sx: CGFloat = b > 0 ? mix(1, 0.3, b) : mix(0.1, 1, a)
        return Capsule()
            .fill(LinearGradient(stops: [.init(color: IntroFrame.gold.opacity(0), location: 0), .init(color: IntroFrame.gold2.opacity(0.75), location: 0.35), .init(color: .white, location: 0.5),
                                         .init(color: IntroFrame.gold2.opacity(0.75), location: 0.65), .init(color: IntroFrame.gold.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing))
            .frame(width: 70 * u, height: max(1, 0.5 * u))
            .blur(radius: 0.12 * u)
            .scaleEffect(x: sx, y: 1)
            .offset(x: x * u)
            .opacity(b > 0 ? 1 - b : a)
    }

    private func star(_ u: CGFloat) -> some View {
        let a = seg(1.26, 1.5), b = seg(1.5, 1.8)
        let x: CGFloat = b > 0 ? mix(2, 12, b) : mix(-12, 2, a)
        let sc: CGFloat = b > 0 ? mix(1, 0.3, b) : mix(0.3, 1, a)
        let d = 5 * u
        return Circle()
            .fill(RadialGradient(stops: [.init(color: .white.opacity(0.95), location: 0), .init(color: IntroFrame.gold2.opacity(0.5), location: 0.3), .init(color: IntroFrame.gold.opacity(0), location: 1)],
                                 center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
            .scaleEffect(sc)
            .offset(x: x * u)
            .opacity(b > 0 ? 1 - b : a)
    }
}
