import SwiftUI

/// Значки приложения одним тонким стилем (набор Lucide, символы в Assets → Icons). Имена остались от SF Symbols:
/// если своего рисунка нет, берётся системный. Это символы, поэтому размер задаёт `.font`.
extension Image {
    init(icon: String) {
        if IconNames.all.contains(icon) { self.init("i." + icon) } else { self.init(systemName: icon) }
    }

    /// Тот же значок линией, если она есть в наборе.
    static func outline(_ icon: String) -> String {
        guard icon.hasSuffix(".fill") else { return icon }
        let line = String(icon.dropLast(5))
        return IconNames.all.contains(line) ? line : icon
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, icon: String) {
        self.init { Text(title) } icon: { Image(icon: icon) }
    }
}
