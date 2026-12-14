import SwiftUI

/// Intro przy zimnym starcie aplikacji (3 s): logo wyostrza się na tle złotych promieni, rozchodzą się pierścienie,
/// po logo przebiega błysk, napis pojawia się litera po literze, na końcu kadr „przelatuje” na widza i odsłania aplikację.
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
    private static let bg = Color(hex: "#0C0C10")

    // postęp 0…1 między chwilami a i b
    private func seg(_ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
    private func easeOut(_ p: Double) -> Double { 1 - pow(1 - p, 3) }
    private func easeInOut(_ p: Double) -> Double { p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2 }
    private func mix(_ a: Double, _ b: Double, _ p: Double) -> CGFloat { CGFloat(a + (b - a) * p) }

    var body: some View {
        let u = size.width / 100                       // jednostka: 1% szerokości kadru
        let c = CGPoint(x: size.width / 2, y: size.height * 0.43)
        let out = easeInOut(seg(2.58, 3.0))
        ZStack {
            IntroFrame.bg
            rays(u).position(c)
            glow(u).position(c)
            ring(u, delay: 0).position(c)
            ring(u, delay: 0.22).position(c)
            dots(u)
            vignette
            logo(u).position(c)
            word(u).position(x: size.width / 2, y: size.height * 0.635 + 3.1 * u)
            rule(u).position(x: size.width / 2, y: size.height * 0.775)
            spark(u)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .scaleEffect(mix(1, 1.14, out))
        .blur(radius: mix(0, 0.9, out) * u)
        .opacity(1 - out)
    }

    // MARK: tło
    private func rays(_ u: CGFloat) -> some View {
        let appear = seg(0, 0.66), whole = seg(0, 3)
        var stops: [Gradient.Stop] = []
        let n = 15
        for i in 0..<n {
            let b = Double(i) / Double(n), w = 1.0 / Double(n)
            stops.append(.init(color: IntroFrame.gold.opacity(0.20), location: b))
            stops.append(.init(color: IntroFrame.gold.opacity(0.20), location: b + w * 5 / 24))
            stops.append(.init(color: IntroFrame.gold.opacity(0), location: b + w * 9 / 24))
            stops.append(.init(color: IntroFrame.gold.opacity(0), location: b + w * 0.999))
        }
        let d = 90 * u
        return Circle()
            .fill(AngularGradient(gradient: Gradient(stops: stops), center: .center))
            .frame(width: d, height: d)
            .mask(RadialGradient(stops: [.init(color: .black, location: 0.08), .init(color: .black.opacity(0.55), location: 0.30), .init(color: .clear, location: 0.72)],
                                 center: .center, startRadius: 0, endRadius: d / 2))
            .rotationEffect(.degrees(-14 + 30 * whole))
            .scaleEffect(mix(0.7, 1.08, whole))
            .opacity(appear < 1 ? 0.9 * appear : Double(mix(0.9, 0.75, seg(0.66, 3))))
    }

    private func glow(_ u: CGFloat) -> some View {
        let d = 52 * u
        let op: Double = t < 0.6 ? seg(0, 0.6) : (t < 1.35 ? Double(mix(1, 0.8, seg(0.6, 1.35))) : Double(mix(0.8, 0.9, seg(1.35, 3))))
        let sc: CGFloat = t < 0.6 ? mix(0.5, 1.1, easeOut(seg(0, 0.6))) : (t < 1.35 ? mix(1.1, 1, seg(0.6, 1.35)) : mix(1, 1.06, seg(1.35, 3)))
        return Circle()
            .fill(RadialGradient(stops: [.init(color: IntroFrame.gold.opacity(0.38), location: 0), .init(color: IntroFrame.gold.opacity(0.10), location: 0.45), .init(color: IntroFrame.gold.opacity(0), location: 0.72)],
                                 center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
            .scaleEffect(sc)
            .opacity(op)
    }

    private var vignette: some View {
        Rectangle().fill(RadialGradient(stops: [.init(color: .clear, location: 0.38), .init(color: .black.opacity(0.62), location: 1)],
                                        center: UnitPoint(x: 0.5, y: 0.45), startRadius: 0, endRadius: size.width * 0.62))
    }

    private func ring(_ u: CGFloat, delay: Double) -> some View {
        let p = min(1, max(0, (t - 0.27 - delay) / 0.93))
        let d = 22 * u
        return Circle()
            .strokeBorder(IntroFrame.gold, lineWidth: 0.22 * u)
            .frame(width: d, height: d)
            .scaleEffect(mix(0.55, 2.5, easeOut(p)))
            .opacity(p <= 0 ? 0 : 0.85 * (1 - p))
    }

    /// drobinki światła – stały układ (ten sam generator liczb co w zatwierdzonym podglądzie)
    private static let dotSeeds: [(x: Double, y: Double, s: Double, o: Double, d: Double)] = {
        var seed: UInt64 = 7
        func rnd() -> Double { seed = (seed * 16807) % 2147483647; return Double(seed) / 2147483647 }
        var out: [(Double, Double, Double, Double, Double)] = []
        for _ in 0..<26 {
            let a = rnd() * Double.pi * 2, r = 9 + rnd() * 27
            let s = 0.18 + rnd() * 0.34, o = 0.35 + rnd() * 0.6, d = rnd() * 0.7
            out.append((50 + cos(a) * r, 43 + sin(a) * r * 1.25, s, o, d))
        }
        return out.map { (x: $0.0, y: $0.1, s: $0.2, o: $0.3, d: $0.4) }
    }()

    private func dots(_ u: CGFloat) -> some View {
        ZStack {
            ForEach(0..<IntroFrame.dotSeeds.count, id: \.self) { i in
                dot(IntroFrame.dotSeeds[i], u)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func dot(_ k: (x: Double, y: Double, s: Double, o: Double, d: Double), _ u: CGFloat) -> some View {
        let p = min(1, max(0, (t - k.d) / 3))
        let op: Double = p <= 0 ? 0 : (p < 0.3 ? k.o * p / 0.3 : (p < 0.7 ? k.o : k.o * (1 - (p - 0.7) / 0.3)))
        let d = CGFloat(k.s) * u
        return Circle()
            .fill(IntroFrame.gold2)
            .frame(width: d, height: d)
            .shadow(color: IntroFrame.gold.opacity(0.7), radius: 0.5 * u)
            .scaleEffect(mix(0.4, 1, p))
            .opacity(op)
            .position(x: size.width * CGFloat(k.x) / 100, y: size.height * CGFloat(k.y) / 100 + mix(1.5, -3.2, p) * u)
    }

    // MARK: logo
    private func logo(_ u: CGFloat) -> some View {
        let w = 21 * u
        let a = easeOut(seg(0, 0.48))
        let sc: CGFloat = t < 0.48 ? mix(0.55, 1.07, a) : (t < 0.75 ? mix(1.07, 1, easeInOut(seg(0.48, 0.75))) : mix(1, 1.035, seg(0.75, 3)))
        let g = seg(0.57, 1.2)
        return Image("Logo").resizable().scaledToFit()
            .frame(width: w, height: w)
            .overlay {
                // błysk: ukośna smuga światła przesuwana po kształcie logo
                Rectangle()
                    .fill(LinearGradient(colors: [.white.opacity(0), Color(hex: "#FFF6E1").opacity(0.95), .white.opacity(0)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.34, height: w * 1.5)
                    .rotationEffect(.degrees(20))
                    .offset(x: mix(-0.9, 1.0, g) * w)
                    .opacity(g > 0 && g < 1 ? 1 : 0)
                    .frame(width: w, height: w)
                    .clipped()
                    .mask(Image("Logo").resizable().scaledToFit())
            }
            .shadow(color: .black.opacity(0.6), radius: 1.6 * u, y: 1.2 * u)
            .blur(radius: mix(1.4, 0, a) * u)
            .scaleEffect(sc)
            .offset(y: mix(1.5, 0, a) * u)
            .opacity(min(1, a * 1.6))
    }

    // MARK: napis
    private func word(_ u: CGFloat) -> some View {
        let shine = easeInOut(seg(1.44, 2.16))
        let o = (1 - shine) * 1.6
        let goldFill = LinearGradient(colors: [Color(hex: "#B08E5C"), IntroFrame.gold, Color(hex: "#FFF3D6"), IntroFrame.gold, Color(hex: "#B08E5C")],
                                      startPoint: UnitPoint(x: -o, y: 0.5), endPoint: UnitPoint(x: 2.6 - o, y: 0.5))
        return HStack(spacing: 0) {
            letter("B", 0, u).foregroundStyle(W.textPrimary)
            letter("y", 1, u).foregroundStyle(W.textPrimary)
            letter("n", 2, u).foregroundStyle(W.textPrimary)
            letter("i", 3, u).foregroundStyle(W.textPrimary)
            letter("o", 4, u).foregroundStyle(W.textPrimary)
            letter("T", 5.6, u).foregroundStyle(goldFill)
            letter("V", 6.6, u).foregroundStyle(goldFill)
        }
        .shadow(color: .black.opacity(0.7), radius: 0.8 * u, y: 0.5 * u)
    }

    private func letter(_ s: String, _ i: Double, _ u: CGFloat) -> some View {
        let from = 0.72 + i * 0.055
        let p = easeOut(seg(from, from + 0.39))
        return Text(s)
            .font(.system(size: 6.2 * u, weight: .heavy))
            .tracking(-0.02 * 6.2 * u)
            .scaleEffect(mix(0.9, 1, p))
            .offset(y: mix(2.2, 0, p) * u)
            .blur(radius: mix(0.7, 0, p) * u)
            .opacity(p)
    }

    private func rule(_ u: CGFloat) -> some View {
        let p = easeInOut(seg(1.2, 1.86))
        return Capsule()
            .fill(LinearGradient(stops: [.init(color: IntroFrame.gold.opacity(0), location: 0), .init(color: IntroFrame.gold, location: 0.25), .init(color: IntroFrame.gold2, location: 0.5),
                                         .init(color: IntroFrame.gold, location: 0.75), .init(color: IntroFrame.gold.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing))
            .frame(width: 26 * u, height: max(1, 0.26 * u))
            .scaleEffect(x: CGFloat(p), y: 1)
            .opacity(p > 0 ? 1 : 0)
    }

    private func spark(_ u: CGFloat) -> some View {
        let move = easeInOut(seg(1.44, 1.92))
        let op = t < 1.44 ? seg(1.32, 1.44) : 1 - seg(1.92, 2.1)
        let d = 1.1 * u
        return Circle()
            .fill(RadialGradient(stops: [.init(color: .white, location: 0), .init(color: IntroFrame.gold2.opacity(0.8), location: 0.4), .init(color: IntroFrame.gold.opacity(0), location: 1)],
                                 center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
            .opacity(op)
            .position(x: size.width * mix(0.37, 0.63, move), y: size.height * 0.775)
    }
}
