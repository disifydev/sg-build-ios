import SwiftUI

struct NetInfo {
    let name: String
    let color: Color
    let symbol: String
    /// Ключ сети: telegram, whatsapp, instagram, vk, max, avito, threads, tiktok.
    let net: String

    /// Логотип сети из каталога ресурсов (как в макете); nil — нет картинки, рисуем символ.
    var logo: String? {
        switch net {
        case "telegram", "whatsapp", "instagram", "vk", "max", "avito": return "net-" + net
        default: return nil
        }
    }

    static func of(_ net: String?) -> NetInfo {
        switch net {
        case "whatsapp": return NetInfo(name: "WhatsApp", color: Color(hex: 0x25D366), symbol: "phone.fill", net: "whatsapp")
        case "instagram": return NetInfo(name: "Instagram", color: Color(hex: 0xDD2A7B), symbol: "camera.fill", net: "instagram")
        case "threads": return NetInfo(name: "Threads", color: Color(hex: 0x111111), symbol: "at", net: "threads")
        case "tiktok": return NetInfo(name: "TikTok", color: Color(hex: 0x111111), symbol: "music.note", net: "tiktok")
        case "vk": return NetInfo(name: "ВКонтакте", color: Color(hex: 0x0077FF), symbol: "v.circle.fill", net: "vk")
        case "max": return NetInfo(name: "MAX", color: Color(hex: 0x3D5BFF), symbol: "bubble.fill", net: "max")
        case "avito": return NetInfo(name: "Авито", color: Color(hex: 0x00AAFF), symbol: "bag.fill", net: "avito")
        default: return NetInfo(name: "Telegram", color: Color(hex: 0x2AABEE), symbol: "paperplane.fill", net: "telegram")
        }
    }
}

/// Значок сети: настоящий логотип, если есть, иначе символ на цветном круге.
struct NetLogo: View {
    let net: String?
    var size: CGFloat = 16
    var body: some View {
        let n = NetInfo.of(net)
        if let logo = n.logo {
            Image(logo).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size)
        } else {
            Image(icon: n.symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Circle().fill(n.color))
        }
    }
}

struct Avatar: View {
    let name: String
    let hue: Double
    var url: String? = nil
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            Circle().fill(Color.avatar(hue: hue))
            Text(initials(name))
                .font(Typo.body(size * 0.36, .semibold))
                .foregroundStyle(Pal.ink.opacity(0.85))
            if let url, !url.isEmpty {
                RemoteImage(raw: url, quiet: true)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
    }
}

struct NetBadge: View {
    let net: String
    var size: CGFloat = 20
    var body: some View {
        NetLogo(net: net, size: size - 4)
            .frame(width: size, height: size)
            .background(Circle().fill(Pal.bg))
    }
}

struct FolderTag: View {
    let folder: Folder?
    var body: some View {
        let c = Color(css: folder?.color)
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 6, height: 6)
            Text(folder?.name ?? "Без папки").font(Typo.body(11, .semibold)).lineLimit(1)
        }
        .foregroundStyle(c)
        .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(c.opacity(0.16)))
    }
}

struct Chip: View {
    let text: String
    var dot: Color? = nil
    var count: String? = nil
    var on = false
    var height: CGFloat = 36
    var fontSize: CGFloat = 14
    var textColor: Color? = nil
    var fill: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: { haptic(); action() }) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
                Text(text).font(Typo.body(fontSize, .semibold)).lineLimit(1)
                if let count { Text(count).font(Typo.body(fontSize, .semibold)).opacity(0.65) }
            }
            .foregroundStyle(on ? Pal.onAcc : (fill != nil ? Pal.ink : (textColor ?? Pal.fg)))
            .padding(.horizontal, 14)
            .frame(height: height)
            .background {
                if on { Capsule().fill(Pal.chipOn) } else if let fill { Capsule().fill(fill) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .glassCapsule(interactive: true)
    }
}

/// «Telegram · handle» — без длинных цепочек `+` (их не переваривает проверка типов).
func joinHandle(_ base: String, _ handle: String?) -> String {
    guard let h = handle, !h.isEmpty else { return base }
    return base + " · " + h
}

// MARK: - форматирование

enum Fmt {
    static let months = ["янв", "фев", "мар", "апр", "мая", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"]
    static let weekdays = ["вс", "пн", "вт", "ср", "чт", "пт", "сб"]

    static func hm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func dayLong(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.day, .month], from: d)
        return "\(c.day ?? 1) \(months[max(0, (c.month ?? 1) - 1)])"
    }

    /// Как `when()` в макете: сегодня — время, вчера, день недели, дата.
    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        let day0 = cal.startOfDay(for: Date())
        if d >= day0 { return hm(d) }
        if d >= day0.addingTimeInterval(-86400) { return "вчера" }
        if d >= day0.addingTimeInterval(-6 * 86400) { return weekdays[cal.component(.weekday, from: d) - 1] }
        return dayLong(d)
    }

    static func remShort(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return hm(d) }
        return dayLong(d) + " " + hm(d)
    }

    static func whenFull(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "сегодня, " + hm(d) }
        if cal.isDateInTomorrow(d) { return "завтра, " + hm(d) }
        return dayLong(d) + ", " + hm(d)
    }

    static func money(_ v: Double, currency: String? = "RUB") -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = " "
        f.maximumFractionDigits = 0
        let n = f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))"
        return n + " " + symbol(currency)
    }

    static func symbol(_ c: String?) -> String {
        switch (c ?? "RUB").uppercased() {
        case "USD": return "$"
        case "EUR": return "€"
        case "TRY": return "₺"
        case "KZT": return "₸"
        case "UAH": return "₴"
        case "GEL": return "₾"
        default: return "₽"
        }
    }

    static func duration(_ s: TimeInterval?) -> String {
        guard let s else { return "—" }
        if s < 3600 { return "\(max(1, Int((s / 60).rounded()))) мин" }
        if s < 86400 { return "\(Int((s / 3600).rounded())) ч" }
        return "\(Int((s / 86400).rounded())) дн"
    }

    static func short(_ v: Double) -> String {
        v >= 1_000_000 ? String(format: "%.1f млн ₽", v / 1_000_000).replacingOccurrences(of: ".", with: ",") : "\(Int((v / 1000).rounded())) тыс ₽"
    }
}

/// Лист с высотой по содержимому (как `.sheet` макета).
struct SheetBox<Content: View>: View {
    let title: String?
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content
    @State private var height: CGFloat = 300

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if let title {
                    Text(title).font(Typo.display(18)).tracking(-0.36).foregroundStyle(Pal.fg).padding(.horizontal, 8).padding(.bottom, 2)
                }
                if let subtitle {
                    Text(subtitle).font(Typo.body(13)).foregroundStyle(Pal.fg2).padding(.horizontal, 8).padding(.bottom, 6)
                }
                content()
            }
            .padding(.horizontal, 12)
            .padding(.top, 22)
            .padding(.bottom, 12)
            .background(GeometryReader { g in Color.clear.preference(key: SheetHeightKey.self, value: g.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(SheetHeightKey.self) { h in if h > 0 { height = min(h + 8, 720) } }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .modifier(SheetChrome())
        .sheetNotices()
    }
}

extension View {
    /// Ошибки внутри листа: общая плашка живёт под ним и не видна.
    func sheetNotices() -> some View { modifier(SheetNotices()) }
}

struct SheetNotices: ViewModifier {
    @Environment(Store.self) private var store
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            Group {
                if store.locked {
                    EmptyView()
                } else if store.retryAsk {
                    RetryPanel()
                } else if let t = store.toast, !t.ok {
                    HStack(spacing: 8) {
                        Image(icon: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Pal.danger)
                        Text(t.text).font(Typo.body(14)).foregroundStyle(Pal.fg).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Pal.card).shadow(color: .black.opacity(0.16), radius: 18, y: 6))
                    .onTapGesture { withAnimation { store.toast = nil } }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
            .transition(.opacity)
        }
    }
}

/// На iOS 26 лист — системное стекло; ниже — материал и скругление макета.
struct SheetChrome: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.presentationCornerRadius(34).presentationBackground(.ultraThinMaterial)
        }
    }
}

private struct SheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Пункт листа (`.opt`).
struct SheetOption<Trailing: View>: View {
    let icon: String?
    var iconColor: Color = Pal.fg.opacity(0.7)
    let title: String
    var subtitle: String? = nil
    var on = false
    var color: Color = Pal.fg
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Button(action: { haptic(); action() }) {
            HStack(spacing: 12) {
                if let icon {
                    Image(icon: icon).font(.system(size: 17)).foregroundStyle(iconColor).frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.body(16)).foregroundStyle(color).multilineTextAlignment(.leading)
                    if let subtitle { Text(subtitle).font(Typo.body(12)).foregroundStyle(Pal.fg3) }
                }
                Spacer(minLength: 0)
                trailing()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? Pal.fg.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

extension SheetOption where Trailing == EmptyView {
    init(icon: String?, iconColor: Color = Pal.fg.opacity(0.7), title: String, subtitle: String? = nil, on: Bool = false, color: Color = Pal.fg, action: @escaping () -> Void) {
        self.init(icon: icon, iconColor: iconColor, title: title, subtitle: subtitle, on: on, color: color, action: action, trailing: { EmptyView() })
    }
}

/// Верхняя панель вложенных экранов: «назад» + что-то справа.
struct TopBar<Center: View, Trailing: View>: View {
    let back: () -> Void
    @ViewBuilder var center: () -> Center
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 10) {
            CircleButton(system: "chevron.left", iconSize: 18, action: back)
            Spacer(minLength: 0)
            center()
            Spacer(minLength: 0)
            trailing().frame(minWidth: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        VStack(spacing: 4) {
            EyeView(size: 112)
            Text(text).font(Typo.body(15)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 20)
    }
}

struct Bar: View {
    let fraction: Double
    var color: Color = Pal.acc
    var height: CGFloat = 8
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Pal.fg.opacity(0.1))
                Capsule().fill(color).frame(width: max(0, min(1, fraction)) * g.size.width)
            }
        }
        .frame(height: height)
    }
}

/// Галочки как в Telegram: одна — отправлено, две — прочитано.
struct ReadTicks: View {
    let read: Bool
    var size: CGFloat = 11
    var body: some View {
        if read { DoubleCheck(size: size) }
        else { Image(icon: "checkmark").font(.system(size: size, weight: .bold)) }
    }
}

/// Две галочки «прочитано».
struct DoubleCheck: View {
    var size: CGFloat = 11
    var body: some View {
        ZStack(alignment: .leading) {
            Image(icon: "checkmark")
            Image(icon: "checkmark").offset(x: size * 0.45)
        }
        .font(.system(size: size, weight: .bold))
        .padding(.trailing, size * 0.45)
    }
}
