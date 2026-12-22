import SwiftUI
import UIKit
import AVFoundation

// Детали переписки по макету v22: время в правом нижнем углу пузыря, фото по размеру кадра,
// заглушки отправки с «Повторить», карточка счёта в ленте.

/// Текст слева, время в правом нижнем углу. Пузырь шириной по самой длинной строке:
/// если текст в одну строку и время помещается рядом — время в той же строке.
struct TrailingTimeLayout: Layout {
    var gap: CGFloat = 8
    /// последняя строка — короткая кнопка такой ширины: время встаёт рядом с ней, а не отдельной строкой
    var footer: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let maxW: CGFloat = proposal.width ?? .infinity
        let t = subviews[1].sizeThatFits(.unspecified)
        let free = subviews[0].sizeThatFits(.unspecified)
        if free.width + gap + t.width <= maxW {
            return CGSize(width: free.width + gap + t.width, height: max(free.height, t.height))
        }
        let c = subviews[0].sizeThatFits(ProposedViewSize(width: maxW, height: nil))
        if footer > 0, footer + gap + t.width <= maxW {
            return CGSize(width: min(maxW, max(c.width, footer + gap + t.width)), height: c.height)
        }
        return CGSize(width: min(maxW, max(c.width, t.width)), height: c.height + 2 + t.height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { subviews.first?.place(at: b.origin, proposal: ProposedViewSize(b.size)); return }
        let t = subviews[1].sizeThatFits(.unspecified)
        let free = subviews[0].sizeThatFits(.unspecified)
        if free.width + gap + t.width <= b.width + 0.5 {
            subviews[0].place(at: b.origin, proposal: ProposedViewSize(free))
        } else {
            let c = subviews[0].sizeThatFits(ProposedViewSize(width: b.width, height: nil))
            subviews[0].place(at: b.origin, proposal: ProposedViewSize(width: b.width, height: c.height))
        }
        subviews[1].place(at: CGPoint(x: b.maxX - t.width, y: b.maxY - t.height - (footer > 0 ? 3 : 0)), proposal: .unspecified)
    }
}

/// Время на фото/видео: белым по тёмной капсуле в углу кадра.
struct TimeOnMedia: View {
    let date: Date
    var out = false
    var read = false
    var body: some View {
        HStack(spacing: 3) {
            Text(Fmt.hm(date)).font(Typo.body(11, .medium))
            if out { ReadTicks(read: read, size: 10) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .padding(7)
    }
}

/// Фото или видео в ленте: ширина постоянная, высота по пропорциям кадра (вертикальные выше, горизонтальные ниже).
struct MediaTile: View {
    let raw: String
    var video = false
    var width: CGFloat = 270
    var corner: CGFloat = 18
    /// ячейка альбома: размер задан снаружи
    var fixedHeight: CGFloat? = nil
    /// высота/ширина с сервера: рамка сразу нужного размера
    var aspect: CGFloat? = nil
    /// крошечное превью с сервера (base64 JPEG), показывается размытым до загрузки
    var thumb: String? = nil
    /// видео играет само без звука, пока на экране (как в Telegram)
    var autoplay = false
    @State private var image: UIImage?
    @State private var onScreen = false
    @State private var failed = false

    /// ячейка альбома — как задано; одиночное фото — целиком, по пропорциям (высокое уже, не обрезается)
    private var box: CGSize {
        if let fixedHeight { return CGSize(width: width, height: fixedHeight) }
        let a: CGFloat? = aspect ?? image.flatMap { $0.size.width > 0 ? $0.size.height / $0.size.width : nil }
        return mediaBox(aspect: a, maxWidth: width)
    }

    var body: some View {
        let width = box.width, height = box.height
        ZStack {
            Rectangle().fill(Pal.fill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .transition(.opacity)
            } else if let small = TinyThumb.image(thumb) {
                // как в Telegram: размытое превью на месте фото, потом резкое поверх
                Image(uiImage: small).resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .blur(radius: 10, opaque: true)
            } else if failed {
                Image(icon: video ? "video" : "photo").font(.system(size: 26)).foregroundStyle(Pal.fg3)
            }
            if video && autoplay && onScreen && !raw.hasPrefix("fixture:"), let url = API.media(raw) {
                InlineVideo(url: url)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if video && autoplay {
                Image(icon: "speaker.slash.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(height: 22)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(8)
            } else if video {
                Image(icon: "play.fill").font(.system(size: 22)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).background(Circle().fill(Color.black.opacity(0.4)))
            }
        }
        .frame(width: width, height: height)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: raw) {
            if image == nil { image = video ? ThumbCache.shared.cached(raw) : ImageLoader.shared.cached(raw) }
            guard image == nil else { return }
            let img = video ? await ThumbCache.shared.load(raw) : await ImageLoader.shared.load(raw)
            withAnimation(.easeOut(duration: 0.2)) { image = img }
            failed = img == nil
        }
    }
}

// MARK: - отправка вложений: сразу в ленте, со «Повторить»

/// Правки видео перед отправкой, как в Telegram: обрезка по времени, формат кадра, рисунок поверх, разрешение.
struct VideoEdit {
    /// начало и конец (секунды); end = nil — до конца
    var start: Double = 0
    var end: Double? = nil
    /// формат кадра после обрезки (ширина/высота); nil — как снято
    var aspect: CGFloat? = nil
    /// короткая сторона кадра: 1080 / 720 / 480 / 360 / 240; nil — по длине видео (≈720p)
    var shortSide: CGFloat? = nil
    /// прозрачный рисунок поверх кадра (в пропорциях кадра после обрезки)
    var drawing: UIImage? = nil

    var isEmpty: Bool { start <= 0 && end == nil && aspect == nil && shortSide == nil && drawing == nil }
}

/// Как отправить выбранное (меню у кнопки «Отправить» и предпросмотр выбранного).
struct AttachOptions: Equatable {
    /// файлом, без сжатия (оригинал)
    var asFiles = false
    /// фото до 4096 px, видео 1080p
    var hq = false
    /// несколько фото и видео — одним альбомом
    var grouped = true
}

struct PendingMedia: Identifiable, Equatable {
    enum Kind { case voice, note, image, video, file }
    let id = UUID().uuidString
    let kind: Kind
    let url: URL
    let name: String
    let mime: String
    var text = ""
    var seconds: TimeInterval = 0
    var replyTo: String? = nil
    var failed = false
    /// 0…1: сжатие и загрузка
    var progress: Double = 0
    var preview: UIImage? = nil
    /// альбом: несколько фото и видео одним сообщением (как в Telegram, до 10)
    var album: [AlbumPart] = []
    /// правки видео из предпросмотра (обрезка, формат, рисунок, разрешение) — применяются при сжатии
    var edit: VideoEdit? = nil

    struct AlbumPart {
        let url: URL
        let name: String
        let mime: String
        let video: Bool
        let preview: UIImage?
        var edit: VideoEdit? = nil
    }

    static func == (a: PendingMedia, b: PendingMedia) -> Bool { a.id == b.id && a.failed == b.failed && a.progress == b.progress }
}

/// Раскладка альбома как в Telegram: ряды по 1–3 ячейки во всю ширину пузыря.
struct AlbumGrid<Cell: View>: View {
    /// ширина/высота каждого кадра (1 — неизвестно)
    let ratios: [CGFloat]
    var width: CGFloat = 270
    var spacing: CGFloat = 2
    @ViewBuilder let cell: (_ index: Int, _ w: CGFloat, _ h: CGFloat) -> Cell

    struct Item: Hashable { let index: Int; let w: CGFloat }
    struct Row { let h: CGFloat; let items: [Item] }

    /// Мозаика как в Telegram: кадры идут рядами по 1–3, ширина каждого — по его пропорциям,
    /// высота ряда подбирается так, чтобы ряд занял всю ширину. Фото почти не обрезаются.
    static func layout(_ ratios: [CGFloat], width: CGFloat, spacing: CGFloat) -> [Row] {
        let r: [CGFloat] = ratios.map { min(2.4, max(0.45, $0.isFinite && $0 > 0 ? $0 : 1)) }
        let target: CGFloat = width * 0.62
        var groups: [[Int]] = []
        var cur: [Int] = []
        func rowHeight(_ g: [Int]) -> CGFloat {
            (width - spacing * CGFloat(g.count - 1)) / g.reduce(0) { $0 + r[$1] }
        }
        for i in r.indices {
            cur.append(i)
            if rowHeight(cur) <= target || cur.count == 3 { groups.append(cur); cur = [] }
        }
        if !cur.isEmpty {
            // одинокий последний кадр — к предыдущему ряду, если там меньше трёх
            if cur.count == 1, let last = groups.last, last.count < 3, r.count > 1 {
                groups[groups.count - 1] = last + cur
            } else {
                groups.append(cur)
            }
        }
        return groups.map { g in
            let natural = rowHeight(g)
            let h = min(width * 1.25, max(80, natural))
            let avail = width - spacing * CGFloat(g.count - 1)
            let sum = g.reduce(0) { $0 + r[$1] }
            return Row(h: h, items: g.map { Item(index: $0, w: avail * r[$0] / sum) })
        }
    }

    var body: some View {
        let rows = Self.layout(ratios, width: width, spacing: spacing)
        VStack(spacing: spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: spacing) {
                    ForEach(row.items, id: \.index) { it in
                        cell(it.index, it.w, row.h)
                    }
                }
            }
        }
        .frame(width: width)
    }
}

/// Размер одиночного фото как в Telegram: широкое — во всю ширину, высокое — целиком, но уже.
func mediaBox(aspect a: CGFloat?, maxWidth: CGFloat = 270, maxHeight: CGFloat = 400) -> CGSize {
    guard let a, a.isFinite, a > 0 else { return CGSize(width: maxWidth, height: maxWidth * 0.75) }
    var w = maxWidth
    var h = maxWidth * a
    if h > maxHeight {
        h = maxHeight
        w = max(170, maxHeight / a)
    }
    if h < 120 { h = 120 }
    return CGSize(width: w, height: h)
}

struct PendingMediaBubble: View {
    let item: PendingMedia
    let onRetry: () -> Void
    let onDrop: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Spacer(minLength: 50)
            if item.failed {
                Menu {
                    Button { onRetry() } label: { Label("Повторить", icon: "arrow.clockwise") }
                    Button(role: .destructive) { onDrop() } label: { Label("Удалить", icon: "trash") }
                } label: {
                    Image(icon: "exclamationmark.circle.fill").font(.system(size: 22)).foregroundStyle(Pal.danger)
                        .frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .accessibilityLabel("Не отправилось. Повторить или удалить")
            }
            VStack(alignment: .trailing, spacing: 4) {
                content
                if item.failed {
                    Button(action: onRetry) {
                        Label("Повторить", icon: "arrow.clockwise").font(Typo.body(12, .semibold)).foregroundStyle(Pal.danger)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var spinner: some View {
        Group {
            if item.failed { Image(icon: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(Pal.danger) }
            else { UploadRing(progress: item.progress, size: 16, line: 2, color: Pal.onBubOut, cancel: nil) }
        }
    }

    @ViewBuilder private var content: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous)
        switch item.kind {
        case .voice:
            HStack(spacing: 10) {
                Image(icon: "play.fill").font(.system(size: 14)).foregroundStyle(Pal.onAcc)
                    .frame(width: 36, height: 36).background(Circle().fill(Pal.acc.opacity(0.6)))
                LevelBars(levels: (0..<40).map { k in CGFloat(0.2 + 0.7 * abs(sin(Double(k) / 2.3))) }, count: 22, color: Pal.onBubOut.opacity(0.6))
                Text(durationText(item.seconds)).font(Typo.body(12, .medium)).monospacedDigit().foregroundStyle(Pal.onBubOut.opacity(0.7))
                spinner
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(shape.fill(Pal.bubOut))
            .accessibilityLabel(item.failed ? "Голосовое не отправилось" : "Голосовое отправляется")
        case .note:
            ZStack {
                Circle().fill(LinearGradient(colors: [Pal.sky.opacity(0.5), Pal.acc.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing))
                if item.failed { Image(icon: "exclamationmark.circle").font(.system(size: 30)).foregroundStyle(.white) }
                else { UploadRing(progress: item.progress, size: 48, line: 3, color: .white, cancel: onDrop) }
            }
            .frame(width: 180, height: 180)
            .accessibilityLabel(item.failed ? "Кружок не отправился" : "Кружок отправляется")
        case .image where !item.album.isEmpty, .video where !item.album.isEmpty:
            AlbumGrid(ratios: item.album.map { p in p.preview.map { $0.size.width / max(1, $0.size.height) } ?? 1 }) { i, w, h in
                ZStack {
                    Rectangle().fill(Pal.fill)
                    if let p = item.album[i].preview { Image(uiImage: p).resizable().scaledToFill().frame(width: w, height: h) }
                    Color.black.opacity(0.25)
                }
                .frame(width: w, height: h).clipped()
            }
            .overlay {
                if item.failed { Image(icon: "exclamationmark.circle").font(.system(size: 30)).foregroundStyle(.white) }
                else { UploadRing(progress: item.progress, size: 48, line: 3, color: .white, cancel: onDrop) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        case .image, .video:
            let size = mediaBox(aspect: item.preview.flatMap { $0.size.width > 0 ? $0.size.height / $0.size.width : nil })
            let w: CGFloat = size.width
            let h: CGFloat = size.height
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Rectangle().fill(Pal.fill)
                    if let p = item.preview { Image(uiImage: p).resizable().scaledToFill().frame(width: w, height: h) }
                    else { Image(icon: item.kind == .video ? "video" : "photo").font(.system(size: 26)).foregroundStyle(Pal.fg3) }
                    Color.black.opacity(0.2)
                    if item.failed { Image(icon: "exclamationmark.circle").font(.system(size: 30)).foregroundStyle(.white) }
                    else { UploadRing(progress: item.progress, size: 48, line: 3, color: .white, cancel: onDrop) }
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: item.text.isEmpty ? 18 : 16, style: .continuous))
                if !item.text.isEmpty {
                    Text(item.text).font(Typo.body(15.5)).foregroundStyle(Pal.onBubOut)
                        .frame(maxWidth: w - 16, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                }
            }
            .padding(item.text.isEmpty ? 0 : 4)
            .background { if !item.text.isEmpty { shape.fill(Pal.bubOut) } }
        case .file:
            HStack(spacing: 10) {
                Image(icon: "doc").font(.system(size: 16)).foregroundStyle(Pal.onBubOut)
                    .frame(width: 38, height: 38).background(Circle().fill(Pal.onBubOut.opacity(0.1)))
                Text(item.name).font(Typo.body(14, .medium)).foregroundStyle(Pal.onBubOut).lineLimit(2)
                spinner
            }
            .padding(10)
            .frame(maxWidth: 260, alignment: .leading)
            .background(shape.fill(Pal.bubOut))
        }
    }
}

// MARK: - счёт в ленте (макет v22: invCard)

struct InvoiceInfo {
    let title: String
    let amountText: String
    let methodLine: String?
    let rest: String

    /// Счёт, отправленный из приложения или сайта: первая строка «Счёт: Услуга — 2 500 ₽».
    static func parse(_ body: String) -> InvoiceInfo? {
        let lines = body.components(separatedBy: "\n")
        guard let first = lines.first, first.hasPrefix("Счёт: ") || first.hasPrefix("Счет: ") else { return nil }
        let head = String(first.dropFirst(6))
        let parts = head.components(separatedBy: " — ")
        guard parts.count >= 2 else { return nil }
        let method = lines.dropFirst().first { $0.hasPrefix("Оплата") || $0.hasPrefix("Реквизиты") || $0.hasPrefix("Оплатить") }
        return InvoiceInfo(title: parts.dropLast().joined(separator: " — "), amountText: parts.last ?? "",
                           methodLine: method, rest: lines.dropFirst().joined(separator: "\n"))
    }
}

struct InvoiceCard: View {
    @Environment(Store.self) private var store
    let message: Message
    let info: InvoiceInfo
    let deal: Deal?
    @State private var showText = false

    var body: some View {
        let out = message.isOut
        let paid = deal?.status == "paid"
        let overdue = deal.map { store.isOverdue($0) } ?? false
        HStack {
            if out { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(icon: "doc.text.fill").font(.system(size: 14)).foregroundStyle(Pal.acc)
                    Text("Счёт на оплату").font(Typo.body(13, .semibold)).foregroundStyle(Pal.fg2)
                    Spacer(minLength: 8)
                    status(paid: paid, overdue: overdue)
                }
                Text(info.amountText).font(Typo.display(28)).tracking(-0.6).foregroundStyle(Pal.fg).monospacedDigit()
                Text(info.title).font(Typo.body(15, .medium)).foregroundStyle(Pal.fg).lineLimit(2)
                if let m = info.methodLine {
                    Text(m).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(2)
                }
                if showText {
                    Text(info.rest).font(Typo.body(13)).foregroundStyle(Pal.fg2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button { withAnimation(.spring(response: 0.3)) { showText.toggle() } } label: {
                        Text(showText ? "Скрыть" : "Реквизиты").font(Typo.body(14, .semibold)).foregroundStyle(Pal.fg)
                            .frame(maxWidth: .infinity).frame(height: 38)
                            .background(Capsule().fill(Pal.fill))
                    }
                    .buttonStyle(PressStyle())
                    if let deal, !paid, out {
                        Button { Task { await store.markPaid(deal) } } label: {
                            Text("Оплачено").font(Typo.body(14, .semibold)).foregroundStyle(Pal.onAcc)
                                .frame(maxWidth: .infinity).frame(height: 38)
                                .background(Capsule().fill(Pal.acc))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                HStack { Spacer(); Text(Fmt.hm(message.date)).font(Typo.body(11)).foregroundStyle(Pal.fg3) }
            }
            .padding(14)
            .frame(width: 270)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Pal.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Pal.line, lineWidth: 0.5))
            .contextMenu {
                Button { UIPasteboard.general.string = message.body; store.show("Скопировано") } label: { Label("Скопировать текст счёта", icon: "doc.on.doc") }
                if let deal, deal.status == "promised", out {
                    Button { Task { await store.remindInvoice(deal) } } label: { Label("Напомнить клиенту", icon: "bell") }
                }
            }
            if !out { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder private func status(paid: Bool, overdue: Bool) -> some View {
        let (t, c): (String, Color) = paid ? ("Оплачено", Pal.green) : (overdue ? ("Просрочен", Pal.danger) : ("Ждём оплату", Pal.orange))
        if deal != nil {
            Text(t).font(Typo.body(12, .semibold)).foregroundStyle(c)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(c.opacity(0.14)))
        }
    }
}

/// Длинный текст (расшифровка) свёрнут до нескольких строк, ниже «Показать полностью».
struct CollapsibleText: View {
    let text: String
    var color: Color
    var lines = 6
    @State private var open = false

    private var long: Bool { text.count > 260 || text.filter { $0 == "\n" }.count >= lines }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(Typo.body(15))
                .foregroundStyle(color)
                .lineSpacing(2)
                .lineLimit(long && !open ? lines : nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if long {
                Button {
                    haptic()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { open.toggle() }
                } label: {
                    Text(open ? "Свернуть" : "Показать полностью").font(Typo.body(14, .semibold)).foregroundStyle(Pal.acc)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Квадратная миниатюра галереи: фото или первый кадр видео, заполняет ячейку.
struct SquareThumb: View {
    let raw: String
    var video = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Pal.fill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(icon: video ? "video" : "photo").font(.system(size: 20)).foregroundStyle(Pal.fg3)
            }
            if video {
                Image(icon: "play.fill").font(.system(size: 16)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(Color.black.opacity(0.4)))
            }
        }
        .task(id: raw) {
            if image == nil { image = video ? ThumbCache.shared.cached(raw) : ImageLoader.shared.cached(raw) }
            guard image == nil else { return }
            let img = video ? await ThumbCache.shared.load(raw) : await ImageLoader.shared.load(raw)
            withAnimation(.easeOut(duration: 0.2)) { image = img }
        }
    }
}

/// Кольцо отправки как в Telegram: заполняется по мере загрузки, пока прогресса нет — медленно крутится; в центре крестик отмены.
struct UploadRing: View {
    let progress: Double
    var size: CGFloat = 48
    var line: CGFloat = 3
    var color: Color = .white
    var cancel: (() -> Void)?

    var body: some View {
        ZStack {
            if cancel != nil { Circle().fill(Color.black.opacity(0.35)) }
            TimelineView(.animation) { ctx in
                let spin = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 360
                Circle()
                    .trim(from: 0, to: CGFloat(max(0.08, min(1, progress))))
                    .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90 + (progress < 0.02 ? spin : 0)))
                    .padding(line + (cancel != nil ? 3 : 0))
                    .animation(.easeOut(duration: 0.25), value: progress)
            }
            if let cancel {
                Button {
                    haptic()
                    cancel()
                } label: {
                    Image(icon: "xmark").font(.system(size: size * 0.32, weight: .bold)).foregroundStyle(color)
                        .frame(width: size, height: size).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Отменить отправку")
            }
        }
        .frame(width: size, height: size)
        .accessibilityValue("\(Int(progress * 100)) %")
    }
}

/// Крошечные превью с сервера: base64 → картинка один раз, дальше из памяти.
@MainActor
enum TinyThumb {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ b64: String?) -> UIImage? {
        guard let b64, !b64.isEmpty else { return nil }
        let key = b64 as NSString
        if let c = cache.object(forKey: key) { return c }
        guard let data = Data(base64Encoded: b64), let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

/// Видео в ленте: само, без звука, по кругу. Плеер создаётся, только пока ячейка на экране, и сразу освобождается.
struct InlineVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: API.assetOptions(for: url)))
        item.preferredForwardBufferDuration = 3
        let q = AVQueuePlayer()
        q.isMuted = true
        q.preventsDisplaySleepDuringVideoPlayback = false
        v.looper = AVPlayerLooper(player: q, templateItem: item)
        v.playerLayer.player = q
        v.playerLayer.videoGravity = .resizeAspectFill
        q.play()
        return v
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) {
        uiView.playerLayer.player?.pause()
        uiView.looper?.disableLooping()
        uiView.looper = nil
        uiView.playerLayer.player = nil
    }
}
