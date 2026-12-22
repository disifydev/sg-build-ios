import SwiftUI

/// Живой глаз Sguardo. Сам водит взглядом и моргает; `look` (−1…1, y вниз) — смотреть туда, `closed` — закрыть веки.
struct EyeView: View {
    var size: CGFloat
    var look: CGPoint? = nil
    var closed = false
    /// 0 — кольцо свёрнуто за глазом, 1 — на орбите
    var ring: CGFloat = 1
    var shadow = true
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        EyeCanvas(size: size, aim: look ?? .zero, aimed: look == nil ? 0 : 1, lid: closed ? 0 : 1, ring: ring, shadow: shadow, still: still || Self.frozen)
            .animation(.spring(response: 0.32, dampingFraction: 0.9), value: look)
            .animation(.easeInOut(duration: 0.24), value: closed)
            .accessibilityHidden(true)
    }

    /// на снимках экранов глаз стоит в одной позе
    private static let frozen = ProcessInfo.processInfo.arguments.contains("-fixture")
}

private struct EyeCanvas: View, Animatable {
    let size: CGFloat
    var aim: CGPoint
    var aimed: CGFloat
    var lid: CGFloat
    var ring: CGFloat
    let shadow: Bool
    let still: Bool
    @Environment(\.displayScale) private var scale

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { .init(.init(aim.x, aim.y), .init(aimed, .init(lid, ring))) }
        set {
            aim = CGPoint(x: newValue.first.first, y: newValue.first.second)
            aimed = newValue.second.first
            lid = newValue.second.second.first
            ring = newValue.second.second.second
        }
    }

    private static let start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { ctx in
            let t: Double = still ? 0 : ctx.date.timeIntervalSince(Self.start)
            let free = still ? CGPoint(x: -0.42, y: -0.28) : Self.wander(t)
            let x = free.x + (aim.x - free.x) * aimed, y = free.y + (aim.y - free.y) * aimed
            let open: CGFloat = lid * CGFloat(still ? 1 : Self.blink(t))
            let wave: Double = still ? 0 : sin(t * 1.5)
            let bob: CGFloat = CGFloat(wave) * size * 0.018
            let glow: Double = 0.22 - wave * 0.036
            let pupil: Double = still ? 0.30 : 0.30 + sin(t * 0.9) * 0.025
            ZStack {
                if shadow {
                    Ellipse().fill(Color(hex: 0x3A2466).opacity(glow))
                        .frame(width: size * 0.5, height: size * 0.07)
                        .blur(radius: size * 0.035)
                        .offset(y: size * 0.43)
                }
                Rectangle().fill(.white)
                    .colorEffect(ShaderLibrary.sguardoEye(.float2(size, size), .float(t), .float2(x, -y), .float(open),
                                                          .float(pupil), .float(ring), .float(scale)))
                    .frame(width: size, height: size)
                    .offset(y: bob)
            }
            .frame(width: size, height: size)
        }
    }

    private static func rnd(_ n: Double) -> Double { let v: Double = sin(n * 12.9898 + 4.1) * 43758.5453; return v - v.rounded(.down) }

    /// Взгляд скачками, как у живого глаза: быстро перевёл и замер, рассматривает.
    private static func wander(_ t: Double) -> CGPoint {
        let step = 1.7
        let n = (t / step).rounded(.down)
        func target(_ i: Double) -> CGPoint {
            let near = rnd(i + 0.5) < 0.45 ? 0.35 : 1.0
            return CGPoint(x: (rnd(i) * 2 - 1) * 0.8 * near, y: (rnd(i + 70) * 2 - 1) * 0.6 * near)
        }
        let k = min(1, (t - n * step) / 0.2), e = k * k * (3 - 2 * k)
        let a = target(n - 1), b = target(n)
        return CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
    }

    private static func blink(_ t: Double) -> Double {
        let step = 3.6
        let n = (t / step).rounded(.down)
        let k = t - n * step - 0.6 - rnd(n + 31) * 2.4
        if k < 0 || k > 0.26 { return 1 }
        return k < 0.1 ? 1 - k / 0.1 : (k - 0.1) / 0.16
    }
}

/// Заставка: глаз просыпается, кольцо выходит на орбиту; когда кабинет готов — камера влетает в зрачок.
struct SplashView: View {
    let ready: Bool
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var awake = false
    @State private var shown = false
    @State private var held = true
    @State private var leaving = false

    static let isShot = ProcessInfo.processInfo.arguments.contains("splash")
    /// на снимках заставка нужна только на своём экране
    static let wanted = isShot || !ProcessInfo.processInfo.arguments.contains("-fixture")

    var body: some View {
        ZStack {
            Aurora(wall: .lavender).opacity(leaving ? 0 : (shown ? 1 : 0))
                .background(Pal.page.opacity(leaving ? 0 : 1).ignoresSafeArea())
            VStack(spacing: 14) {
                EyeView(size: 260, look: awake && !leaving ? nil : .zero, closed: !awake, ring: awake ? 1 : 0, shadow: !leaving)
                    .scaleEffect(leaving && !still ? 9 : (shown ? 1 : 0.82))
                    .opacity(leaving ? 0 : 1)
                Text("Sguardo").font(Typo.display(32)).tracking(-0.8).foregroundStyle(Pal.fg)
                    .opacity(awake && !leaving ? 1 : 0)
                    .offset(y: awake ? 0 : 10)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sguardo открывается")
        .task {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.75)) { shown = true }
            try? await Task.sleep(nanoseconds: 260_000_000)
            withAnimation(.spring(response: 0.75, dampingFraction: 0.72)) { awake = true }
            guard !Self.isShot else { return }
            try? await Task.sleep(nanoseconds: 950_000_000)
            held = false
        }
        .onChange(of: ready && !held, initial: true) { _, go in
            guard go, !leaving else { return }
            withAnimation(.easeIn(duration: still ? 0.2 : 0.42)) { leaving = true } completion: { onDone() }
        }
    }
}
