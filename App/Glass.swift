import SwiftUI

/// Стекло по HIG iOS 26: только слой управления (кнопки, поиск, композер, плавающие панели).
/// Контент (карточки, группы, ячейки) — сплошной фон `Pal.card`, без стекла.
/// `.light` — обычное стекло кнопок и полей, `.bar` — панели, `.dark` — карточка контента (сплошная).
enum GlassKind {
    case light, dark, bar
}

private struct GlassFallback<S: Shape>: View {
    let shape: S
    let kind: GlassKind
    var body: some View {
        ZStack {
            shape.fill(.regularMaterial)
            shape.stroke(dyn(0xFFFFFF, 0xFFFFFF, 0.7, 0.12), lineWidth: 0.5)
        }
        .shadow(color: dyn(0x000000, 0x000000, 0.06, 0.3), radius: 10, y: 4)
    }
}

extension View {
    @ViewBuilder
    func glass<S: Shape>(_ kind: GlassKind = .light, in shape: S, interactive: Bool = false) -> some View {
        if kind == .dark {
            self.background(shape.fill(Pal.card))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                self.glassEffect(interactive || kind == .bar ? Glass.regular.interactive() : Glass.regular, in: shape)
            } else {
                self.background(GlassFallback(shape: shape, kind: kind))
            }
            #else
            self.background(GlassFallback(shape: shape, kind: kind))
            #endif
        }
    }

    func glassCapsule(_ kind: GlassKind = .light, interactive: Bool = false) -> some View {
        glass(kind, in: Capsule(), interactive: interactive)
    }

    /// По умолчанию — карточка контента (сплошная). Для плавающих элементов передать `.light`.
    func glassRect(_ radius: CGFloat, _ kind: GlassKind = .dark) -> some View {
        glass(kind, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Карточка группы iOS 26: белая / #1C1C1E, радиус 26.
    func card(_ radius: CGFloat = 26) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Pal.card))
    }
}

/// Главная кнопка: заливка акцентом, белый текст.
struct PrimaryFill: ViewModifier {
    var radius: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .foregroundStyle(Pal.onAcc)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Pal.acc))
    }
}

extension View {
    func primaryFill(_ radius: CGFloat = 18) -> some View { modifier(PrimaryFill(radius: radius)) }
}

/// Нажатие с пружиной — у всех кастомных кнопок.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Строка группы: 17 pt, высота от 52, разделитель сверху начинается от текста (`sep`).
struct GroupRow<Content: View>: View {
    var first = false
    var sep: CGFloat = 16
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            if !first { Rectangle().fill(Pal.line).frame(height: 0.5).padding(.leading, sep) }
            HStack(spacing: 14) { content() }
                .font(Typo.body(17))
                .frame(minHeight: 52)
                .padding(.horizontal, 16)
        }
    }
}

/// Подпись группы: 13 pt, капсом, вторичный цвет; 24 над группой, 8 до карточки, текст на 16 внутри.
struct Cap: View {
    let text: String
    var color: Color = Pal.fg2
    init(_ text: String, color: Color = Pal.fg2) { self.text = text; self.color = color }
    var body: some View {
        Text(text.uppercased())
            .font(Typo.body(13))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }
}

/// Значок строки как в «Настройках»: белый символ на цветном квадрате 30 pt.
struct RowIcon: View {
    let system: String
    let color: Color
    var body: some View {
        // все строки — одна тонкая линия без цветных плиток; цвет оставлен в параметрах для мест, где он нужен
        Image(icon: Image.outline(system))
            .font(.system(size: 20))
            .foregroundStyle(Pal.fg)
            .frame(width: 30, height: 30)
    }
}

/// Плитка сводки: подпись 13, число 28 bold, заметка 13 цветом.
struct Tile: View {
    let label: String
    let value: String
    var valueSize: CGFloat = 28
    var valueColor: Color = Pal.fg
    var labelSize: CGFloat = 13
    var note: String? = nil
    var noteColor: Color = Pal.fg2
    var filled = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Typo.body(labelSize)).foregroundStyle(filled ? Color.white.opacity(0.75) : Pal.fg2).lineLimit(1)
            Text(value).font(Typo.display(valueSize)).foregroundStyle(filled ? Color.white : valueColor)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            if let note {
                Text(note).font(Typo.body(13, .medium)).foregroundStyle(filled ? Color.white.opacity(0.85) : noteColor).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: note == nil ? 56 : 76, alignment: .topLeading)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(filled ? AnyShapeStyle(Color(hex: 0x134A4F)) : AnyShapeStyle(Pal.card)))
    }
}

/// Системный переключатель iOS (зелёный).
struct GlassSwitch: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .tint(Pal.green)
    }
}

/// Сегментированный переключатель iOS (системный).
struct GlassSegment<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        Picker("", selection: Binding(get: { selection }, set: { v in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { selection = v }
            haptic()
        })) {
            ForEach(items.indices, id: \.self) { i in
                Text(items[i].1).tag(items[i].0)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Круглая стеклянная кнопка 44×44.
struct CircleButton: View {
    let system: String
    var size: CGFloat = 44
    var iconSize: CGFloat = 19
    let action: () -> Void
    var body: some View {
        Button(action: { haptic(); action() }) {
            Image(icon: system)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Pal.fg)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .glass(.light, in: Circle(), interactive: true)
    }
}

/// Стеклянная капсула 44 pt (кнопки шапки).
struct PillButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    var body: some View {
        Button(action: { haptic(); action() }) {
            HStack(spacing: 6) { label() }
                .font(Typo.body(17, .medium))
                .foregroundStyle(Pal.fg)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .glassCapsule(interactive: true)
    }
}

/// Строка-ссылка группы: значок, заголовок, значение и шеврон. Разделитель от текста.
struct NavRow: View {
    var first = false
    let icon: String?
    var color: Color = Pal.blue
    let title: String
    var value: String = ""
    var titleColor: Color = Pal.fg
    var chevron = true
    let action: () -> Void
    var body: some View {
        Button { haptic(); action() } label: {
            GroupRow(first: first, sep: icon == nil ? 16 : 60) {
                if let icon { RowIcon(system: icon, color: color) }
                Text(title).foregroundStyle(titleColor).lineLimit(1)
                Spacer(minLength: 8)
                if !value.isEmpty {
                    Text(value).font(Typo.body(17)).foregroundStyle(Pal.fg2).lineLimit(1)
                }
                if chevron {
                    Image(icon: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

/// Строка с переключателем.
struct ToggleRow: View {
    var first = false
    let icon: String?
    var color: Color = Pal.blue
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        GroupRow(first: first, sep: icon == nil ? 16 : 60) {
            if let icon { RowIcon(system: icon, color: color) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(Pal.fg).lineLimit(1)
                if let subtitle { Text(subtitle).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(2) }
            }
            Spacer(minLength: 8)
            GlassSwitch(isOn: $isOn)
        }
        .padding(.vertical, subtitle == nil ? 0 : 6)
    }
}

/// Шапка вкладки: крупный заголовок слева, стеклянные кнопки справа. Одинаковая у всех разделов, пустой полосы сверху нет.
struct TabHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.display(30)).tracking(-0.5).foregroundStyle(Pal.fg)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                if let subtitle {
                    Text(subtitle).font(Typo.body(14)).foregroundStyle(Pal.fg2).lineLimit(1)
                        .contentTransition(.numericText())
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

extension TabHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }) }
}

/// Вид круглой стеклянной кнопки — для меток меню.
struct GlassIcon: View {
    let system: String
    var body: some View {
        Image(icon: system).font(.system(size: 18, weight: .medium)).foregroundStyle(Pal.fg)
            .frame(width: 44, height: 44).contentShape(Circle())
            .glass(.light, in: Circle(), interactive: true)
    }
}

extension View {
    /// Шапка закреплена сверху, лента мягко растворяется под ней.
    func tabHeader<H: View>(@ViewBuilder _ header: () -> H) -> some View {
        let h = header()
        return safeAreaInset(edge: .top, spacing: 0) {
            h.background {
                Rectangle().fill(Pal.page)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    // затухание — под шапкой: строки списка не просвечивают сквозь заголовок
                    .padding(.bottom, -14)
                    .allowsHitTesting(false)
                    .ignoresSafeArea(edges: .top)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}
