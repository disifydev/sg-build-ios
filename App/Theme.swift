import SwiftUI
import UIKit

// Системная палитра iOS 26 (макет handoff-ios, IOS-AUDIT.md): светлая #F2F2F7 / белые ячейки,
// тёмная настоящая чёрная #000 / #1C1C1E / #2C2C2E. Акцент Sguardo — тёмно-бирюзовый, в тёмной теме светлый.
// Все токены динамические: меняются вместе с темой (Система / Светлая / Тёмная в «Оформлении»).
func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
    Color(UIColor { tc in
        let h = tc.userInterfaceStyle == .dark ? dark : light
        let a = tc.userInterfaceStyle == .dark ? da : la
        return UIColor(red: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
    })
}

enum Pal {
    /// тёмный текст на пастельной заливке (метки, аватарки) — в обеих темах
    static let ink = Color(hex: 0x1C1C1E)
    /// текст на акцентной заливке (кнопки, счётчики)
    static let onAcc = dyn(0xFFFFFF, 0x0B2224)
    /// label / secondaryLabel / tertiaryLabel
    static let fg = dyn(0x000000, 0xFFFFFF)
    static let fg2 = dyn(0x3C3C43, 0xEBEBF5, 0.6, 0.6)
    static let fg3 = dyn(0x3C3C43, 0xEBEBF5, 0.44, 0.42)
    static let acc = dyn(0x134A4F, 0x8FD3C9)
    static let wine = dyn(0x7B1419, 0xE8918F)
    /// системные цвета iOS
    static let mint = dyn(0x34C759, 0x30D158)
    static let green = dyn(0x34C759, 0x30D158)
    static let red = dyn(0xFF3B30, 0xFF453A)
    static let orange = dyn(0xFF9500, 0xFF9F0A)
    static let blue = dyn(0x007AFF, 0x0A84FF)
    static let indigo = dyn(0x5856D6, 0x5E5CE6)
    static let purple = dyn(0xAF52DE, 0xBF5AF2)
    static let pink = dyn(0xFF2D55, 0xFF375F)
    static let cyan = dyn(0x32ADE6, 0x64D2FF)
    static let yellow = dyn(0xFFCC00, 0xFFD60A)
    static let gray = dyn(0x8E8E93, 0x8E8E93)
    /// пастель для меток и цветов папок
    static let rose = dyn(0xE59AA0, 0xEFA3A0)
    static let apricot = dyn(0xC48A1C, 0xE8C070)
    static let sky = dyn(0x9CC3D3, 0x8EC0D3)
    static let lav = dyn(0xB9A9DE, 0xB9A9DE)
    static let teal = dyn(0x8FD0C8, 0x9FD3CC)
    static let danger = dyn(0xFF3B30, 0xFF453A)
    /// разделитель 0.5 pt
    static let line = dyn(0x3C3C43, 0x545458, 0.2, 0.62)
    /// фон экрана (сгруппированный)
    static let page = dyn(0xF2F2F7, 0x000000)
    /// фон простых списков (чаты): белый / чёрный
    static let bg = dyn(0xFFFFFF, 0x000000)
    /// ячейки и карточки
    static let card = dyn(0xFFFFFF, 0x1C1C1E)
    /// ячейки внутри листов (приподнятый фон)
    static let card2 = dyn(0xFFFFFF, 0x2C2C2E)
    /// поля ввода и дорожки (fill)
    static let field = dyn(0x767680, 0x767680, 0.12, 0.24)
    static let chipOn = acc
    /// входящее сообщение
    static let bubIn = dyn(0xFFFFFF, 0x262628)
    /// своё сообщение: светлая мята / тёмная бирюза, как в макете
    static let bubOut = dyn(0xD4EFE9, 0x1E4A46)
    static let onBubOut = dyn(0x000000, 0xFFFFFF)
    /// мягкая подложка
    static let fill = dyn(0x767680, 0x767680, 0.12, 0.24)

    /// Палитра меток и цветов папок (как в вебе).
    static let labelHex = ["#E2C06A", "#9CC3D3", "#B9A9DE", "#E9A37E", "#86C7A6", "#8FD0C8"]
    static let folderHex = ["#9CC3D3", "#B9A9DE", "#E2C06A", "#E9A37E", "#86C7A6", "#E59AA0", "#7FB3E8", "#C7B299", "#A3C97A", "#D68FD6", "#8FA3B8", "#F0A35E"]
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// "#RRGGBB" / "#RGB" из данных кабинета; непонятное — серый.
    init(css: String?) {
        var s = (css ?? "").trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        if s.count == 6, let v = UInt32(s, radix: 16) {
            self.init(hex: v)
        } else {
            self.init(hex: 0xB9B2B5)
        }
    }

    /// hsl(h 75% 82%) из макета — пастельный фон аватарки.
    static func avatar(hue: Double) -> Color {
        let l = 0.82, s = 0.75
        let v = l + s * min(l, 1 - l)
        let sv = v == 0 ? 0 : 2 * (1 - l / v)
        return Color(hue: (hue.truncatingRemainder(dividingBy: 360)) / 360, saturation: sv, brightness: v)
    }
}

/// Шрифт системы (SF Pro на iPhone), как в макете: -apple-system. Onest/Unbounded больше не используются.
enum Typo {
    /// Заголовки и крупные цифры.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight == .semibold ? .bold : weight)
    }

    /// Текст.
    static func body(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

/// Хэш строки как в вебе (hue в макете) — для меток без цвета.
func stableHash(_ s: String) -> Int {
    var h = 0
    for u in s.unicodeScalars { h = (h &* 31 &+ Int(u.value)) % 360 }
    return abs(h)
}

func labelColor(_ name: String) -> Color {
    Color(css: Pal.labelHex[stableHash(name) % Pal.labelHex.count])
}

func initials(_ name: String) -> String {
    let cleaned = name.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) || $0 == " " }
    let parts = String(String.UnicodeScalarView(cleaned)).split(separator: " ").map(String.init)
    guard let first = parts.first, !first.isEmpty else { return "?" }
    if parts.count > 1, let a = first.first, let b = parts[1].first { return "\(a)\(b)".uppercased() }
    return String(first.prefix(2)).uppercased()
}

func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}
