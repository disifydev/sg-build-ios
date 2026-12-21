import SwiftUI

/// Значки приложения одним тонким стилем (набор Lucide, символы в Assets → Icons). Имена остались от SF Symbols:
/// если своего рисунка нет, берётся системный. Это символы, поэтому размер задаёт `.font`.
extension Image {
    init(icon: String) {
        if IconNames.all.contains(icon) { self.init("i." + icon) } else { self.init(systemName: icon) }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, icon: String) {
        self.init { Text(title) } icon: { Image(icon: icon) }
    }
}
