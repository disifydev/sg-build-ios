import SwiftUI
import UIKit

// Чат v1 (эталон: sguardo-apps-design/sguardo-messenger, HANDOFF-MOBILE.md).
// Токены 1:1 из tokens.css, пузырь с хвостиком Telegram, меню долгого нажатия, панель выбора.

/// Токены экрана чата (светлая / тёмная).
enum CPal {
    static let chatBg = dyn(0xE8E4DC, 0x0A1112)
    static let bubOut = dyn(0xD4EFE9, 0x1F4A4D)
    static let bubOutText = dyn(0x0C2528, 0xEEF8F6)
    static let bubOutMeta = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(red: 203 / 255, green: 237 / 255, blue: 232 / 255, alpha: 0.68)
                                      : UIColor(red: 19 / 255, green: 74 / 255, blue: 79 / 255, alpha: 0.68)
    })
    static let bubIn = dyn(0xFFFFFF, 0x182326)
    static let bubInText = dyn(0x14191A, 0xF0ECE4)
    static let bubInMeta = dyn(0x14191A, 0xF0ECE4, 0.46, 0.46)
    static let text = dyn(0x141717, 0xF0ECE4)
    static let text2 = dyn(0x5D6462, 0x98A3A1)
    static let text3 = dyn(0x8A908E, 0x677473)
    static let separator = dyn(0x141414, 0xEDE5D8, 0.095, 0.10)
    static let separatorStrong = dyn(0x141414, 0xEDE5D8, 0.16, 0.18)
    static let accentSoft = dyn(0x134A4F, 0x8FD3C9, 0.11, 0.15)
    static let elevated = dyn(0xFFFFFF, 0x141D1F)
    static let input = dyn(0x134A4F, 0x8FD3C9, 0.08, 0.10)
    static let scrim = dyn(0x0F1C1E, 0x000000, 0.28, 0.54)
    static let warning = dyn(0x9E6300, 0xFFB340)
    static let warningBg = dyn(0xE59500, 0xFFB340, 0.16, 0.16)
    static let success = dyn(0x116D43, 0x30D158)
    static let successBg = dyn(0x1E9E63, 0x30D158, 0.15, 0.16)
    static let glassStrong = dyn(0xFFFFFF, 0x1C2426, 0.82, 0.80)
}

extension Typo {
    /// Текст чата: Onest (как в эталоне), запасной — системный.
    static func chat(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "Onest-Bold"
        case .semibold: name = "Onest-SemiBold"
        case .medium: name = "Onest-Medium"
        default: name = "Onest-Regular"
        }
        return UIFont(name: name, size: size) != nil ? .custom(name, size: size) : .system(size: size, weight: weight)
    }
}

/// Пружины эталона (springs.ts): быстрый отклик без «желе».
enum Springs {
    static let ios = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let bounce = Animation.spring(response: 0.3, dampingFraction: 0.68)
    static let sheet = Animation.spring(response: 0.38, dampingFraction: 0.88)
}

// MARK: - пузырь

/// Хвостик Telegram (SVG 12×18 из эталона), снизу сбоку пузыря.
struct BubbleTail: Shape {
    let out: Bool
    func path(in r: CGRect) -> Path {
        // r — прямоугольник пузыря; хвост выступает на 5.5 за край
        let oy = r.maxY - 18
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            out ? CGPoint(x: r.maxX - 6.5 + x, y: oy + y) : CGPoint(x: r.minX + 6.5 - x, y: oy + y)
        }
        var path = Path()
        path.move(to: p(0, 0))
        path.addLine(to: p(5.5, 0))
        path.addLine(to: p(5.5, 6.5))
        path.addCurve(to: p(11.5, 17.5), control1: p(5.5, 11.4), control2: p(7.2, 15.2))
        path.addCurve(to: p(0, 14.5), control1: p(6.8, 17.8), control2: p(2.8, 16.5))
        path.closeSubpath()
        return path
    }
}

/// Углы пузыря по группе: 18, на стыке 6, у хвоста 16.
struct BubbleCorners {
    let tl, tr, br, bl: CGFloat
    static func of(out: Bool, first: Bool, last: Bool, tail: Bool) -> BubbleCorners {
        let tailCorner: CGFloat = tail ? 16 : (last ? 18 : 6)
        return out
            ? BubbleCorners(tl: 18, tr: first ? 18 : 6, br: tailCorner, bl: 18)
            : BubbleCorners(tl: first ? 18 : 6, tr: 18, br: 18, bl: tailCorner)
    }
    var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: tl, bottomLeadingRadius: bl, bottomTrailingRadius: br, topTrailingRadius: tr, style: .continuous)
    }
}

/// Фон пузыря: заливка, хвостик, тонкая тень; подсветка — кольцо и свечение только вокруг пузыря.
struct BubbleBackground: View {
    let out: Bool
    let corners: BubbleCorners
    let tail: Bool
    var highlighted = false

    var body: some View {
        let color: Color = out ? CPal.bubOut : CPal.bubIn
        GeometryReader { g in
            let rect = CGRect(origin: .zero, size: g.size)
            ZStack {
                corners.shape.fill(color)
                if tail { BubbleTail(out: out).path(in: rect).fill(color) }
            }
            .shadow(color: Color.black.opacity(0.08), radius: 1, y: 1)
            .overlay {
                corners.shape
                    .stroke(Pal.acc, lineWidth: 2)
                    .shadow(color: Pal.acc.opacity(0.3), radius: 12, y: 4)
                    .opacity(highlighted ? 1 : 0)
            }
        }
        .animation(.easeOut(duration: 0.28), value: highlighted)
    }
}

/// Сердце, вылетающее при двойном тапе.
struct HeartBurst: View {
    let key: Int
    @State private var t: CGFloat = 0

    var body: some View {
        Text("❤️").font(.system(size: 28))
            .scaleEffect(t < 0.25 ? 0.3 + t * 4.2 : (t < 0.6 ? 1.35 - (t - 0.25) * 0.85 : 1.05 - (t - 0.6) * 0.37))
            .offset(y: 6 - 52 * t)
            .opacity(t < 0.15 ? Double(t / 0.15) : (t > 0.75 ? Double(max(0, 1 - (t - 0.75) / 0.25)) : 1))
            .shadow(color: .black.opacity(0.22), radius: 5, y: 4)
            .allowsHitTesting(false)
            .onAppear {
                t = 0
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.72)) { t = 1 }
            }
            .id(key)
    }
}

/// Реакции под пузырём: пилюли 26, своя залита акцентом.
struct ReactionPills: View {
    let reactions: [Reaction]
    let out: Bool
    let onTap: (Reaction) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(reactions.enumerated()), id: \.offset) { _, r in
                Button { haptic(); onTap(r) } label: {
                    Text(r.emoji).font(.system(size: 13))
                        .padding(.horizontal, 8.5).frame(height: 26)
                        .background(Capsule().fill(r.mine ? Pal.acc : CPal.elevated))
                        .overlay(Capsule().stroke(r.mine ? Pal.acc : CPal.separatorStrong, lineWidth: r.mine ? 1 : 0.5))
                        .shadow(color: .black.opacity(0.08), radius: 2.5, y: 1.5)
                }
                .buttonStyle(PressStyle())
                .transition(.scale(scale: 0.65).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: out ? .trailing : .leading)
        .animation(Springs.bounce, value: reactions)
    }
}

// MARK: - меню долгого нажатия

struct MessageMenuAction: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    var destructive = false
    /// черта перед пунктом
    var separatorBefore = false
    let run: () -> Void
}

/// Как в Telegram iOS 26: фон размыт, сверху капсула реакций с «облачком» из двух точек,
/// поднятый настоящий пузырь, под ним стеклянное меню 248 × строки 44.
struct MessageMenuOverlay<Lifted: View>: View {
    let out: Bool
    let myReactions: Set<String>
    let canReact: Bool
    let actions: [MessageMenuAction]
    let onReact: (String) -> Void
    let onClose: () -> Void
    @ViewBuilder let lifted: () -> Lifted

    static var primary: [String] { ["❤️", "👍", "👎", "🔥", "🥰", "👏", "😂"] }
    static var extra: [String] { ["🙏", "🤩", "🎉", "🤯", "🫡", "💯", "⚡"] }

    @State private var shown = false
    @State private var expand = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(CPal.scrim)
                .ignoresSafeArea()
                .opacity(shown ? 1 : 0)
                .onTapGesture { close() }
            ScrollView(showsIndicators: false) {
                VStack(alignment: out ? .trailing : .leading, spacing: 12) {
                    if canReact { reactionsPill }
                    lifted()
                        .scaleEffect(shown ? 1.02 : 0.95, anchor: out ? .trailing : .leading)
                        .shadow(color: .black.opacity(0.34), radius: 19, y: 18)
                        .allowsHitTesting(false)
                    menu
                }
                .frame(maxWidth: .infinity, alignment: out ? .trailing : .leading)
                .padding(.horizontal, 14)
                .padding(.top, 60).padding(.bottom, 36)
                .frame(minHeight: UIScreen.main.bounds.height - 40)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { withAnimation(Springs.ios) { shown = true } }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.16)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { onClose() }
    }

    private var reactionsPill: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(Self.primary, id: \.self) { e in emojiButton(e) }
                Button {
                    haptic()
                    withAnimation(Springs.ios) { expand.toggle() }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CPal.text2)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(CPal.input))
                        .rotationEffect(.degrees(expand ? 180 : 0))
                }
                .buttonStyle(PressStyle())
                .padding(.leading, 2)
                .accessibilityLabel("Ещё реакции")
            }
            if expand {
                HStack(spacing: 2) {
                    ForEach(Self.extra, id: \.self) { e in emojiButton(e) }
                    Spacer(minLength: 0)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .glass(.light, in: RoundedRectangle(cornerRadius: expand ? 24 : 26, style: .continuous))
        .overlay(alignment: out ? .bottomTrailing : .bottomLeading) {
            // «облачко мысли»: две точки к пузырю
            ZStack(alignment: out ? .topTrailing : .topLeading) {
                Circle().fill(CPal.glassStrong).frame(width: 11, height: 11)
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                    .offset(x: out ? -20 : 20, y: 0)
                Circle().fill(CPal.glassStrong).frame(width: 6, height: 6)
                    .shadow(color: .black.opacity(0.16), radius: 2, y: 2)
                    .offset(x: out ? -14 : 14, y: 10)
            }
            .offset(y: 6)
            .allowsHitTesting(false)
        }
        .scaleEffect(shown ? 1 : 0.72, anchor: out ? .bottomTrailing : .bottomLeading)
        .opacity(shown ? 1 : 0)
        .animation(Springs.bounce, value: shown)
    }

    private func emojiButton(_ e: String) -> some View {
        Button {
            haptic()
            onReact(e)
            close()
        } label: {
            Text(e).font(.system(size: 22))
                .frame(width: 36, height: 36)
                .background(Circle().fill(myReactions.contains(e) ? CPal.accentSoft : .clear))
        }
        .buttonStyle(PressStyle())
    }

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(actions) { a in
                if a.separatorBefore {
                    Rectangle().fill(CPal.separatorStrong).frame(height: 0.75).padding(.horizontal, 16).padding(.vertical, 4)
                }
                Button {
                    haptic(a.destructive ? .medium : .light)
                    a.run()
                    close()
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: a.icon).font(.system(size: 18, weight: .regular)).frame(width: 22)
                        Text(a.title).font(Typo.chat(16.5, a.destructive ? .medium : .regular))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(a.destructive ? Pal.danger : CPal.text)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
            }
        }
        .padding(.vertical, 6)
        .frame(width: 248)
        .glass(.light, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .scaleEffect(shown ? 1 : 0.88, anchor: out ? .topTrailing : .topLeading)
        .opacity(shown ? 1 : 0)
    }
}

// MARK: - выбор нескольких сообщений

/// Нижняя панель выбора сообщений в чате: «Удалить (N)» и «Переслать».
struct MessageSelectionBar: View {
    let count: Int
    let canDelete: Bool
    let onDelete: () -> Void
    let onForward: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onDelete) {
                Label("Удалить (\(count))", systemImage: "trash")
                    .font(Typo.chat(15, .semibold))
                    .foregroundStyle(canDelete ? Pal.danger : CPal.text3)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .contentShape(Capsule())
            }
            .disabled(!canDelete || count == 0)
            .glassCapsule(interactive: true)
            Button(action: onForward) {
                Label("Переслать", systemImage: "arrowshape.turn.up.right")
                    .font(Typo.chat(15, .semibold))
                    .foregroundStyle(count == 0 ? CPal.text3 : Pal.acc)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .contentShape(Capsule())
            }
            .disabled(count == 0)
            .glassCapsule(interactive: true)
        }
        .buttonStyle(PressStyle())
    }
}

/// Кружок выбора слева от сообщения.
struct SelectCheck: View {
    let on: Bool
    var body: some View {
        ZStack {
            Circle().fill(on ? Pal.acc : CPal.glassStrong)
            if on {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Pal.onAcc)
            } else {
                Circle().stroke(CPal.text3, lineWidth: 1.75)
            }
        }
        .frame(width: 22, height: 22)
        .animation(Springs.ios, value: on)
    }
}

// MARK: - верх и низ экрана

/// Прогрессивный скрим под шапкой (статус-бар и Dynamic Island) и под полем ввода.
struct ChatScrim: View {
    let top: Bool
    var height: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top))
                .opacity(top ? 1 : 0)
            LinearGradient(colors: top ? [CPal.chatBg.opacity(0.72), CPal.chatBg.opacity(0.3), CPal.chatBg.opacity(0)]
                                       : [CPal.chatBg.opacity(0.86), CPal.chatBg.opacity(0.46), CPal.chatBg.opacity(0)],
                           startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top)
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

/// Тост под шапкой/закрепом (подтверждения: «Скопировано», «Переслано: …»).
struct ChatToast: View {
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Pal.acc)
            Text(text).font(Typo.chat(13.5, .medium)).foregroundStyle(CPal.text).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 36)
        .glassCapsule()
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
