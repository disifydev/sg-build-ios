import SwiftUI

/// Превью первой ссылки в сообщении (/api/link-preview, кэш на час на сервере и в памяти приложения).
/// С картинкой — крупная карточка сайта, без неё — компактная.
struct LinkPreviewCard: View {
    @Environment(Store.self) private var store
    let url: URL
    let out: Bool
    @State private var loaded: LinkPreview?

    var body: some View {
        let ink = out ? Pal.onBubOut : Pal.fg
        // уже известное превью рисуется сразу: пузырь не прыгает при прокрутке
        let preview = loaded ?? store.linkPreviews[url.absoluteString]
        Group {
            if let p = preview, !(p.title ?? "").isEmpty || !(p.description ?? "").isEmpty {
                Button { UIApplication.shared.open(url) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        if let img = p.image, !img.isEmpty {
                            Color.clear.frame(width: 252, height: 132)
                                .overlay { RemoteImage(raw: img, quiet: true) }
                                .background(ink.opacity(0.06))
                                .clipped()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: "link").font(.system(size: 10, weight: .bold))
                                Text(p.site ?? url.host ?? "").font(Typo.body(12, .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(Pal.acc)
                            if let t = p.title, !t.isEmpty {
                                Text(t).font(Typo.body(14.5, .semibold)).foregroundStyle(ink).lineLimit(2).multilineTextAlignment(.leading)
                            }
                            if let d = p.description, !d.isEmpty {
                                Text(d).font(Typo.body(13)).foregroundStyle(ink.opacity(0.65)).lineLimit(2).multilineTextAlignment(.leading)
                            }
                        }
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .frame(width: 252, alignment: .leading)
                    }
                    .background(ink.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Открыть сайт: " + (p.title ?? url.absoluteString))
                .transition(.opacity)
            }
        }
        .task(id: url) {
            guard store.linkPreviews[url.absoluteString] == nil else { return }
            let p = await store.linkPreview(url)
            withAnimation(.easeOut(duration: 0.2)) { loaded = p }
        }
    }
}

/// Над полем ввода: как будет выглядеть ссылка, которую сейчас набирают.
struct DraftLinkBar: View {
    @Environment(Store.self) private var store
    let url: URL
    let onHide: () -> Void
    @State private var preview: LinkPreview?
    @State private var busy = true

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pal.acc.opacity(0.12))
                if let img = preview?.image, !img.isEmpty { RemoteImage(raw: img, quiet: true) }
                else if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "link").font(.system(size: 15, weight: .semibold)).foregroundStyle(Pal.acc) }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(preview?.title ?? url.host ?? "Ссылка").font(Typo.body(14, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                Text(preview?.description ?? url.absoluteString).font(Typo.body(12.5)).foregroundStyle(Pal.fg2).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onHide) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Pal.fg).frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Скрыть превью")
        }
        .padding(.leading, 8).padding(.trailing, 6).frame(height: 56)
        .glassRect(20, .light)
        .task {
            let p = await store.linkPreview(url)
            withAnimation(Springs.ios) { preview = p; busy = false }
        }
    }
}

/// «Печатает…» — три точки в пузыре входящего.
struct TypingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Pal.fg2).frame(width: 7, height: 7)
                    .offset(y: on ? -4 : 0)
                    .animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 6, bottomTrailingRadius: 20, topTrailingRadius: 20, style: .continuous).fill(Pal.bubIn))
        .onAppear { on = true }
        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)))
        .accessibilityLabel("Клиент печатает")
    }
}

/// Отправить позже: быстрые варианты и выбор даты.
struct ScheduleSendSheet: View {
    @Environment(\.dismiss) private var dismiss
    let text: String
    let onPick: (Date) -> Void
    @State private var custom = Date().addingTimeInterval(3600)
    @State private var showCustom = false

    private var presets: [(String, Date)] {
        let cal = Calendar.current, now = Date()
        var out: [(String, Date)] = [("Через час", now.addingTimeInterval(3600))]
        if let ev = cal.date(bySettingHour: 19, minute: 0, second: 0, of: now), ev > now.addingTimeInterval(1800) { out.append(("Сегодня вечером", ev)) }
        out.append(("Завтра утром", RemPreset.tomorrow.date))
        out.append(("В понедельник", RemPreset.monday.date))
        return out
    }

    var body: some View {
        SheetBox(title: "Отправить позже", subtitle: text.isEmpty ? nil : "«\(text.prefix(80))»") {
            ForEach(presets.indices, id: \.self) { i in
                let p = presets[i]
                SheetOption(icon: "clock", title: p.0, subtitle: Fmt.whenFull(p.1), action: { pick(p.1) })
            }
            SheetOption(icon: "calendar", title: "Выбрать дату и время", action: { withAnimation { showCustom.toggle() } })
            if showCustom {
                DatePicker("", selection: $custom, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .tint(Pal.acc)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                Button { pick(custom) } label: {
                    Text("Отправить " + Fmt.whenFull(custom)).font(Typo.body(16, .semibold)).frame(maxWidth: .infinity).frame(height: 50).primaryFill(16)
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private func pick(_ d: Date) {
        dismiss()
        onPick(d)
    }
}

/// Список отложенных сообщений чата: отправить сейчас или отменить.
struct ScheduledListSheet: View {
    @Environment(Store.self) private var store
    let convId: String

    var body: some View {
        let items: [ScheduledMessage] = (store.scheduled[convId] ?? []).sorted { $0.date < $1.date }
        SheetBox(title: "Запланировано", subtitle: items.isEmpty ? "Отложенных сообщений нет" : ruCount(items.count, "сообщение", "сообщения", "сообщений")) {
            ForEach(items) { s in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: s.status == "failed" ? "exclamationmark.circle.fill" : "clock")
                        Text(Fmt.whenFull(s.date))
                        if s.status == "failed" { Text("· не отправлено") }
                    }
                    .font(Typo.body(12.5, .semibold))
                    .foregroundStyle(s.status == "failed" ? Pal.danger : Pal.acc)
                    Text(s.text ?? "Вложение").font(Typo.body(15)).foregroundStyle(Pal.fg).lineLimit(4)
                    if let e = s.error, !e.isEmpty { Text(e).font(Typo.body(12)).foregroundStyle(Pal.danger) }
                    HStack(spacing: 8) {
                        PillButton(action: { Task { await store.sendScheduledNow(s) } }) { Text("Отправить сейчас").font(Typo.body(13, .medium)) }
                        PillButton(action: { Task { await store.cancelScheduled(s) } }) { Text("Отменить").font(Typo.body(13, .medium)).foregroundStyle(Pal.danger) }
                    }
                    .padding(.top, 2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Pal.fill))
                .padding(.bottom, 6)
            }
        }
        .task { await store.loadScheduled(convId) }
    }
}

/// «печатает» под именем в шапке, как в Telegram: слово акцентом и три точки, бегущие волной.
struct HeaderTyping: View {
    let kind: String

    var body: some View {
        HStack(spacing: 3) {
            if kind == "recording" {
                Image(systemName: "mic.fill").font(.system(size: 9, weight: .semibold))
            }
            Text(kind == "recording" ? "записывает голосовое" : "печатает")
                .font(Typo.body(11, .medium))
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { i in
                        let phase = (sin((t * 2 * .pi / 1.1) - Double(i) * 0.9) + 1) / 2
                        Circle().frame(width: 3, height: 3).opacity(0.3 + 0.7 * phase)
                    }
                }
                .padding(.top, 3)
            }
            .frame(width: 15)
        }
        .foregroundStyle(Pal.acc)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == "recording" ? "Клиент записывает голосовое" : "Клиент печатает")
    }
}

// MARK: - ссылки в тексте

/// Ссылки, почта и телефоны в сообщении нажимаются. Разбор один раз на текст: лента прокручивается без пауз.
@MainActor
enum ChatLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
    private static var cache: [String: AttributedString] = [:]

    private static var firsts: [String: URL?] = [:]

    /// Первая ссылка на сайт — для превью.
    static func first(_ s: String) -> URL? {
        guard s.contains(".") else { return nil }
        if let hit = firsts[s] { return hit }
        let u = detector?.matches(in: s, range: NSRange(s.startIndex..., in: s)).lazy.compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        if firsts.count > 1500 { firsts.removeAll(keepingCapacity: true) }
        firsts[s] = .some(u)
        return u
    }

    static func text(_ s: String) -> AttributedString {
        if let hit = cache[s] { return hit }
        var out = AttributedString(s)
        for m in detector?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? [] {
            var link = m.url
            if link == nil, let p = m.phoneNumber {
                let digits = p.filter { $0.isNumber || $0 == "+" }
                // короткие числа (цены, коды) телефоном не считаем
                if digits.filter(\.isNumber).count >= 10 { link = URL(string: "tel:" + digits) }
            }
            guard let link, ["http", "https", "mailto", "tel"].contains(link.scheme?.lowercased() ?? ""),
                  let r = Range(m.range, in: s), let ar = Range(r, in: out) else { continue }
            out[ar].link = link
            out[ar].underlineStyle = Text.LineStyle.single
        }
        if cache.count > 1500 { cache.removeAll(keepingCapacity: true) }
        cache[s] = out
        return out
    }
}

// MARK: - пометки о новых сообщениях

/// Черта перед первым непрочитанным.
struct NewMessagesMark: View {
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Pal.acc.opacity(0.35)).frame(height: 1)
            Text("Новые сообщения").font(Typo.chat(12.5, .semibold)).foregroundStyle(Pal.acc).fixedSize()
            Rectangle().fill(Pal.acc.opacity(0.35)).frame(height: 1)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

/// «Вниз»: стеклянный круг со счётчиком пришедшего, пока читали историю.
struct ScrollDownButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(CPal.text)
                .frame(width: 44, height: 44).contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .glass(.light, in: Circle(), interactive: true)
        .overlay(alignment: .top) {
            if count > 0 {
                Text(count > 99 ? "99+" : "\(count)").font(Typo.chat(12, .bold)).monospacedDigit().foregroundStyle(Pal.onAcc)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                    .background(Capsule().fill(Pal.acc))
                    .offset(y: -9)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .accessibilityLabel(count > 0 ? "Вниз, новых сообщений: \(count)" : "Вниз, к последнему сообщению")
    }
}

/// Под неотправленным сообщением: повторить или вернуть текст в поле.
struct SendFailedRow: View {
    let onRetry: () -> Void
    let onDrop: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            Spacer()
            Text("Не отправлено").font(Typo.chat(12.5)).foregroundStyle(Pal.danger)
            Button("Повторить", action: onRetry).font(Typo.chat(13, .semibold)).foregroundStyle(Pal.acc)
            Button("Убрать", action: onDrop).font(Typo.chat(13, .medium)).foregroundStyle(CPal.text2)
        }
        .buttonStyle(PressStyle())
        .frame(minHeight: 32)
        .transition(.opacity)
    }
}

/// Перевод входящих: идёт или не получился.
struct TranslateStatus: View {
    let phase: TranslatePhase
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            switch phase {
            case .working:
                ProgressView().controlSize(.mini)
                Text("Перевожу…").font(Typo.chat(13, .medium)).foregroundStyle(CPal.text2)
            case .failed(let why):
                Image(systemName: "character.bubble").font(.system(size: 13)).foregroundStyle(Pal.danger)
                Text("Перевод не получился: " + why).font(Typo.chat(12.5)).foregroundStyle(CPal.text).lineLimit(2)
                Button("Повторить", action: retry).font(Typo.chat(13, .semibold)).foregroundStyle(Pal.acc).buttonStyle(PressStyle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 32)
        .glassRect(16, .light)
    }
}

extension View {
    /// Стоит ли лента у нижнего края.
    @ViewBuilder func trackBottom(_ at: Binding<Bool>) -> some View {
        if #available(iOS 18.0, *) {
            onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height - g.contentInsets.bottom >= g.contentSize.height - 140
            } action: { _, v in
                if at.wrappedValue != v { at.wrappedValue = v }
            }
        } else {
            // iOS 17: место прокрутки не узнать, лента ведёт себя как раньше — всегда у последнего сообщения
            self
        }
    }
}

// MARK: - смахнуть и ответить

extension View {
    /// Пузырь едет за пальцем влево, за порогом — щелчок, отпустили — ответ. Вертикальная прокрутка не задевается.
    @ViewBuilder func replySwipe(enabled: Bool, offset: Binding<CGFloat>, onReply: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            gesture(ReplyPan(enabled: enabled, offset: offset, onReply: onReply))
        } else {
            simultaneousGesture(DragGesture(minimumDistance: 24)
                .onChanged { v in
                    let dx = v.translation.width
                    guard dx < 0, abs(dx) > abs(v.translation.height) * 2 else { return }
                    ReplySwipe.move(offset, dx + 24)
                }
                .onEnded { _ in ReplySwipe.end(offset, reply: true, onReply) }, including: enabled ? .all : .subviews)
        }
    }
}

@MainActor
enum ReplySwipe {
    static let line: CGFloat = -50
    static func move(_ offset: Binding<CGFloat>, _ dx: CGFloat) {
        let x = min(0, dx)
        let was = offset.wrappedValue <= line
        // дальше порога тянется туго, как резинка
        let next = x < -64 ? -64 + (x + 64) * 0.22 : x
        offset.wrappedValue = next
        if was != (next <= line) { haptic(was ? .light : .medium) }
    }
    static func end(_ offset: Binding<CGFloat>, reply: Bool, _ onReply: () -> Void) {
        if reply && offset.wrappedValue <= line { onReply() }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { offset.wrappedValue = 0 }
    }
}

/// Системный распознаватель: начинается только при движении влево и спорит с прокруткой по правилам UIKit,
/// поэтому лента не дёргается, а прерванный жест всегда возвращает пузырь на место.
@available(iOS 18.0, *)
struct ReplyPan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let offset: Binding<CGFloat>
    let onReply: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let p = g as? UIPanGestureRecognizer else { return false }
            let v = p.velocity(in: p.view)
            return v.x < 0 && abs(v.x) > abs(v.y) * 1.4
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let p = UIPanGestureRecognizer()
        p.maximumNumberOfTouches = 1
        p.delegate = context.coordinator
        p.isEnabled = enabled
        return p
    }

    func updateUIGestureRecognizer(_ p: UIPanGestureRecognizer, context: Context) {
        if p.isEnabled != enabled { p.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ p: UIPanGestureRecognizer, context: Context) {
        switch p.state {
        case .changed: ReplySwipe.move(offset, p.translation(in: p.view?.window).x)
        case .ended: ReplySwipe.end(offset, reply: true, onReply)
        case .cancelled, .failed: ReplySwipe.end(offset, reply: false, onReply)
        default: break
        }
    }
}
