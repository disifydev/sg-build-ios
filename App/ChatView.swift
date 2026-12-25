import SwiftUI
import PhotosUI
import AVKit
import AVFoundation
import QuickLook
import UniformTypeIdentifiers

/// Подсказка-намерение по последнему входящему (как intentOf() в макете). Клиент её не видит.
struct Intent {
    let folderKey: String
    let title: String
    let action: String
    let remind: Bool
    let promise: Bool
    /// клиент пишет, что уже оплатил: кнопка открывает «Оплатил» с суммой
    var paid = false

    @MainActor private static var cache: [String: Intent?] = [:]

    /// Разбор с памятью: экран перерисовывается на каждую букву, а регулярки дорогие.
    @MainActor static func cached(_ text: String) -> Intent? {
        if let hit = cache[text] { return hit }
        if cache.count > 300 { cache.removeAll() }
        let v = of(text)
        cache[text] = .some(v)
        return v
    }

    static func of(_ text: String) -> Intent? {
        let t = text.lowercased()
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        if has("оплатил|перев[её]л|перевела|отправил[аи]? (деньги|оплату)|скинул[аи]? (деньги|оплату)|ödedim|ödeme yaptım|gönderdim|i.?ve paid|i paid|sent the money") {
            return Intent(folderKey: "paid", title: "Пишет, что оплатил(а)", action: "Записать оплату", remind: false, promise: false, paid: true)
        }
        if has("оплач|переведу|скину деньги|ödeme yap|ödeyece|i.ll pay|will pay") {
            return Intent(folderKey: "later", title: "Обещает оплатить", action: "В «Оплатит позже» + напомнить завтра в 10:00", remind: true, promise: true)
        }
        if has("подума|дорог|посоветуюсь|düşün|pahalı|think about") {
            return Intent(folderKey: "thinking", title: "Думает", action: "Переложить в «Думает» + напомнить через 2 дня", remind: true, promise: false)
        }
        if has("не надо|не актуал|не интерес|istemiyor|gerek yok|ilgilenmiyor|not interested") {
            return Intent(folderKey: "rejected", title: "Отказ", action: "Переложить в «Отказ»", remind: false, promise: false)
        }
        if has("сколько|цена|стоим|прайс|fiyat|ne kadar|price") {
            return Intent(folderKey: "talking", title: "Спрашивает цену", action: "Переложить в «В диалоге»", remind: false, promise: false)
        }
        if has("teşekkür|iletişime geçtiğiniz|автоответ|auto.?reply") {
            return Intent(folderKey: "talking", title: "Похоже на автоответ", action: "Оставить и напомнить завтра", remind: true, promise: false)
        }
        return nil
    }
}

enum RemPreset: String, CaseIterable {
    case hour, evening, tomorrow, twoDays, monday
    var title: String {
        switch self {
        case .hour: return "Через час"
        case .evening: return "Сегодня в 18:00"
        case .tomorrow: return "Завтра в 10:00"
        case .twoDays: return "Через 2 дня"
        case .monday: return "В понедельник в 10:00"
        }
    }
    var date: Date {
        let cal = Calendar.current, now = Date()
        func at(_ d: Date, _ h: Int) -> Date { cal.date(bySettingHour: h, minute: 0, second: 0, of: d) ?? d }
        switch self {
        case .hour: return now.addingTimeInterval(3600)
        case .evening:
            let e = at(now, 18)
            return e < now ? e.addingTimeInterval(86400) : e
        case .tomorrow: return at(cal.date(byAdding: .day, value: 1, to: now) ?? now, 10)
        case .twoDays: return at(cal.date(byAdding: .day, value: 2, to: now) ?? now, 10)
        case .monday:
            let wd = cal.component(.weekday, from: now) // 1 — вс, 2 — пн
            var add = (9 - wd) % 7
            if add == 0 { add = 7 }
            return at(cal.date(byAdding: .day, value: add, to: now) ?? now, 10)
        }
    }
}

struct ChatView: View {
    @Environment(Store.self) private var store
    let convId: String
    @State private var trHint = false
    @State private var draft = ""
    /// ссылка в набираемом тексте: над полем видно, как её увидит клиент
    @State private var draftLink: URL?
    @State private var hiddenLink: URL?
    /// лента стоит у последнего сообщения — только тогда новые сообщения её двигают
    @State private var atBottom = true
    /// пришло, пока читали историю (число на кнопке «вниз»)
    @State private var unseen = 0
    /// первое непрочитанное: перед ним черта «Новые сообщения»
    @State private var newFrom: String?
    @State private var toDown = 0
    /// когда отправили своё: карточка ссылки догружается позже и не должна уйти под поле ввода
    @State private var sentAt = Date.distantPast
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: ChatSheet?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var uploading = false
    @State private var replyTo: Message?
    @State private var viewer: ViewerState?
    @State private var confirmDelete: Message?
    /// меню долгого нажатия (как в Telegram iOS 26)
    @State private var menuMsg: Message?
    /// режим выбора нескольких сообщений
    @State private var selectMode = false
    @State private var selectedIds: Set<String> = []
    /// правка своего сообщения (текст или подпись)
    @State private var editing: Message?
    /// пересылка
    @State private var forwardMsgs: [Message] = []
    /// тост под закрепом
    @State private var chatToast: String?
    @State private var pdfDoc: Attachment?
    @State private var recorder = VoiceRecorder()
    @State private var videoMode = false
    @StateObject private var cam = CameraModel()
    /// кружок: запись прямо над полем ввода (те же фазы, что у голосового)
    @State private var notePhase: VoiceRecorder.Phase = .idle
    @State private var noteFinish: NoteFinish?
    @State private var pressing = false
    @State private var pressSendMode = false
    @State private var holdTask: Task<Void, Never>?
    /// когда нажали микрофон: короче `tapLimit` — это тап (переключить голосовое/кружок), а не запись
    @State private var pressAt: Date?
    /// запись уже идёт с касания, но показываем её, только когда палец держат дольше тапа: короткий тап
    /// меняет голосовое на кружок без вспышки интерфейса записи
    @State private var holdShown = false
    private let tapLimit: TimeInterval = 0.35
    @State private var noMic = false
    /// подсказка над микрофоном после короткого нажатия
    @State private var modeTip: String?
    /// «вспышка» фронтальной камеры кружка: белый экран и полная яркость
    @State private var noteFlash = false
    @State private var savedBrightness: CGFloat?
    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0
    @State private var highlight: String?
    @State private var pinJump: String?
    @State private var pendingMedia: [PendingMedia] = []
    @State private var uploads: [String: Task<Void, Never>] = [:]
    @State private var sendHoldTask: Task<Void, Never>?
    /// высота панели ввода (с ответом/подсказкой) — нижний отступ ленты, чтобы последнее сообщение не пряталось под ней
    @State private var bottomH: CGFloat = 0
    @State private var pinAsk: Message?
    @FocusState private var inputFocused: Bool

    enum NoteFinish { case send, preview, discard }

    enum ChatSheet: String, Identifiable {
        case folder, remind, templates, attach, translate, schedule, scheduled, invoice, paid
        var id: String { rawValue }
    }

    var body: some View {
        let conv = store.conversation(convId)
        let contact = conv.flatMap { store.contact($0.contactId) }
        ZStack {
            if let conv, let contact {
                messagesView(conv)
                // эталон: прогрессивные скримы сверху (под статус-баром) и под полем ввода
                VStack(spacing: 0) {
                    ChatScrim(top: true, height: 106).ignoresSafeArea(edges: .top)
                    Spacer()
                    ChatScrim(top: false, height: max(82, bottomH + 12)).ignoresSafeArea(edges: .bottom)
                }
                .ignoresSafeArea()
                noteOverlay
                VStack(spacing: 0) {
                    header(conv, contact)
                    Spacer()
                    bottom(conv, contact)
                        .background(GeometryReader { g in Color.clear.preference(key: ChatBottomHeightKey.self, value: g.size.height) })
                }
                .onPreferenceChange(ChatBottomHeightKey.self) { h in if h > 0 { bottomH = h } }
                if trHint, let lang = foreignLang(contact) {
                    ChatTranslateHint(langName: LangName.acc(lang)) { withAnimation { trHint = false } }
                }
                if let m = menuMsg {
                    MessageMenuOverlay(out: m.isOut,
                                       myReactions: Set((m.reactions ?? []).filter(\.mine).map(\.emoji)),
                                       canReact: conv.network == "telegram" || conv.network == "whatsapp",
                                       actions: menuActions(m, conv),
                                       onReact: { e in react(m, e, conv) },
                                       onClose: { withAnimation(Springs.ios) { menuMsg = nil } }) {
                        Bubble(message: m, canReact: false, isFirst: true, isLast: true, hideReactions: true, interactive: false)
                    }
                    .zIndex(10)
                    .transition(.opacity)
                }
            } else {
                VStack {
                    TopBar(back: { store.pop() }, center: { EmptyView() }, trailing: { EmptyView() })
                    EmptyNote(text: "Чат не найден — возможно, его удалили")
                    Spacer()
                }
            }
        }
        .chatBackground(store.wall)
        .sheet(isPresented: Binding(get: { !forwardMsgs.isEmpty }, set: { if !$0 { forwardMsgs = [] } })) {
            ForwardSheet(messages: forwardMsgs, currentConvId: convId) { t in
                withAnimation(Springs.ios) { selectMode = false; selectedIds = [] }
                showChatToast(t)
            }
        }
        .fullScreenCover(item: $pdfDoc) { a in
            DocumentViewer(attachment: a)
        }
        .onAppear {
            if newFrom == nil { newFrom = firstUnread() }
            store.markRead(convId)
            // подсказка о переводе — один раз, при первом входе в иностранный чат
            if store.translateOn, let c = contact, foreignLang(c) != nil, !UserDefaults.standard.bool(forKey: "trHintSeen") {
                UserDefaults.standard.set(true, forKey: "trHintSeen")
                withAnimation(.spring(response: 0.4).delay(0.3)) { trHint = true }
            }
            if let d = store.drafts[convId] { draft = d }
            // микрофон и камера кружка готовятся заранее — запись по касанию стартует сразу
            recorder.prewarm()
            if store.conversation(convId)?.network == "telegram" { cam.warm() }
            #if DEBUG
            applyFixtureScreen()
            #endif
        }
        .onDisappear {
            store.saveDraft(convId, draft)
            recorder.teardown()
            if notePhase != .idle { closeNote() }
        }
        .task {
            await store.loadHistory(convId)
            await store.loadScheduled(convId)
            // иностранный чат: первое использование перевода — спросить согласие на отправку в ИИ-сервисы
            if let c = contact, foreignLang(c) != nil, store.translateOn, store.aiConsent == nil, !store.fixture { _ = await store.ensureAI(askAgain: false) }
            await store.translateIncoming(convId)
        }
        .task(id: draft) {
            // ждём паузу в наборе: ссылку ищем не на каждую букву
            if !draft.isEmpty { try? await Task.sleep(nanoseconds: 350_000_000) }
            if Task.isCancelled { return }
            let link = ChatLinks.first(draft)
            if link != draftLink { withAnimation(Springs.ios) { draftLink = link } }
        }
        // новое входящее в открытом чате: перевести и отметить прочитанным сразу, а не при следующем открытии
        .onChange(of: store.conversation(convId)?.messages.last { !$0.isOut }?.id) { _, id in
            guard id != nil else { return }
            if scenePhase == .active { store.markRead(convId) }
            if store.untranslated(convId) != nil, let c = store.conversation(convId).flatMap({ store.contact($0.contactId) }), foreignLang(c) != nil {
                Task { await store.translateIncoming(convId) }
            }
        }
        .onChange(of: scenePhase) { _, p in
            guard p == .active else { return }
            store.markRead(convId)
            if store.untranslated(convId) != nil { Task { await store.translateIncoming(convId) } }
        }
        .sheet(item: $sheet) { s in
            if let conv, let contact {
                switch s {
                case .folder: FolderSheet(contactId: contact.id)
                case .remind: ReminderSheet(contactId: contact.id)
                case .templates: TemplatesSheet { text in draft = text; inputFocused = true }
                case .translate: TranslateSheet(lang: foreignLang(contact) ?? (contact.lang ?? ""))
                case .schedule:
                    ScheduleSendSheet(text: draft) { at in
                        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        let reply = replyTo?.id
                        draft = ""
                        replyTo = nil
                        Task { if !(await store.schedule(conv.id, text: t, at: at, replyTo: reply)) { draft = t } }
                    }
                case .scheduled: ScheduledListSheet(convId: conv.id)
                case .invoice: InvoiceSheet(convId: conv.id)
                case .paid: PaidSheet(contactId: contact.id)
                case .attach:
                    AttachGallerySheet(
                        onSend: { parts, caption, options in
                            sheet = nil
                            guard !parts.isEmpty else { return }
                            let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let text = caption.isEmpty ? typed : caption
                            if caption.isEmpty { draft = "" }
                            if options.asFiles {
                                // без сжатия: каждый оригинал отдельным файлом, подпись у первого
                                for (i, p) in parts.enumerated() {
                                    enqueue(PendingMedia(kind: .file, url: p.url, name: p.name, mime: p.mime, text: i == 0 ? text : "", preview: p.preview))
                                }
                            } else if !options.grouped || parts.count == 1 {
                                for (i, p) in parts.enumerated() {
                                    enqueue(PendingMedia(kind: p.video ? .video : .image, url: p.url, name: p.name, mime: p.mime, text: i == 0 ? text : "",
                                                         preview: p.preview, edit: p.edit))
                                }
                            } else {
                                let first = parts[0]
                                enqueue(PendingMedia(kind: first.video ? .video : .image, url: first.url, name: first.name, mime: first.mime, text: text,
                                                     preview: first.preview, album: parts))
                            }
                        },
                        onSystemPicker: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showPhotos = true } },
                        onFiles: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showFiles = true } },
                        onScanned: { url in
                            sheet = nil
                            enqueue(PendingMedia(kind: .file, url: url, name: url.lastPathComponent, mime: "application/pdf"))
                        },
                        onInvoice: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { sheet = .invoice } },
                        onTemplate: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { sheet = .templates } },
                        onPaid: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { sheet = .paid } },
                        onResend: { a in
                            sheet = nil
                            Task { if await store.send(conv.id, text: "", attachments: [a]) { store.show("Файл отправлен") } }
                        })
                        .id(conv.id)
                }
            }
        }
        .confirmationDialog("Закрепить сообщение", isPresented: Binding(get: { pinAsk != nil }, set: { if !$0 { pinAsk = nil } }), titleVisibility: .visible) {
            if let m = pinAsk {
                Button("Закрепить у себя") { pinAsk = nil; store.pinMessage(convId, m, true, both: false) }
                Button("Закрепить у себя и у собеседника") { pinAsk = nil; store.pinMessage(convId, m, true, both: true) }
            }
            Button("Отмена", role: .cancel) { pinAsk = nil }
        }
        .fullScreenCover(item: $viewer) { v in
            MediaViewer(items: v.items, start: v.start, onClose: { viewer = nil }, onEdited: { img in
                Task { await sendEditedPhoto(img) }
            })
                .environment(store)
        }
        .onChange(of: cam.ready) { _, ready in
            // камера включилась, а кнопку всё ещё держат (или замок) — начинаем запись
            if ready, notePhase == .recording || notePhase == .locked, !cam.recording { cam.record() }
        }
        .onChange(of: cam.outputURL) { _, url in
            if let url { noteRecorded(url) }
        }
        .onChange(of: cam.isFront) { _, front in
            // перевернули камеру со вспышкой: экран гаснет и загорается фонарик сзади (и наоборот)
            if noteFlash { withAnimation(.easeOut(duration: 0.2)) { applyFlash(front: front) } }
        }
        .onChange(of: cam.emptyStops) { _, _ in
            // отпустили раньше, чем камера дала первый кадр — файла нет, просто закрываем
            noteFinish = nil
            if notePhase != .idle && notePhase != .preview { closeNote() }
        }
        .onChange(of: cam.problem) { _, p in
            if let p, notePhase != .idle {
                store.show(p, ok: false)
                closeNote()
            }
        }
        .confirmationDialog("Удалить сообщение у клиента?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            if let m = confirmDelete {
                Button("Удалить у всех", role: .destructive) {
                    confirmDelete = nil
                    Task { await store.unsend(m.id, convId: convId) }
                }
            }
            Button("Отмена", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("Сообщение пропадёт и у клиента, и здесь. Вернуть будет нельзя.")
        }
        .alert("Нет доступа к микрофону", isPresented: $noMic) {
            Button("Открыть настройки") { PermissionsModel.openSettings() }
            Button("Не сейчас", role: .cancel) {}
        } message: {
            Text("Чтобы записывать голосовые и кружки, включи «Микрофон» в Настройках iPhone → Sguardo.")
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 10, selectionBehavior: .ordered,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await sendPhotos(items) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { Task { await sendFile(url) } }
        }
    }

    // MARK: переписка

    private func mediaItems(_ msgs: [Message]) -> [MediaItem] {
        var out: [MediaItem] = []
        for m in msgs {
            for (i, a) in (m.attachments ?? []).enumerated() where a.kind == "image" || a.kind == "video" {
                out.append(MediaItem(id: m.id + "#\(i)", raw: a.url, kind: a.kind, name: a.name ?? "", round: a.round == true, mime: a.mime))
            }
        }
        return out
    }

    private func openMedia(_ msgs: [Message], messageId: String, index: Int) {
        let items = mediaItems(msgs)
        let key = messageId + "#\(index)"
        let start: Int = items.firstIndex { $0.id == key } ?? 0
        guard !items.isEmpty else { return }
        viewer = ViewerState(items: items, start: start)
    }

    /// Прочитано ли наше сообщение: номер сообщения в сети ≤ «прочитано до» диалога (Telegram присылает это сам).
    static func isRead(_ m: Message, _ conv: Conversation) -> Bool {
        guard m.isOut, let r = Int(conv.meta?["readOut"] ?? ""), let ext = m.externalId,
              let no = Int(ext.split(separator: ":").last ?? "") else { return false }
        return no <= r
    }

    /// Одна «группа» пузырей: та же сторона, тот же автор, не дальше 5 минут, без счёта между ними.
    static func sameGroup(_ a: Message, _ b: Message) -> Bool {
        a.dir == b.dir && a.authorId == b.authorId && abs(b.date.timeIntervalSince(a.date)) < 300
            && InvoiceInfo.parse(a.body) == nil && InvoiceInfo.parse(b.body) == nil
    }

    private func togglePin(_ m: Message, _ conv: Conversation) {
        if conv.pins.contains(m.id) { store.pinMessage(conv.id, m, false); showChatToast("Сообщение откреплено") }
        else if conv.network == "telegram" || conv.network == "whatsapp" { pinAsk = m }
        else { store.pinMessage(conv.id, m, true, both: false); showChatToast("Сообщение закреплено") }
    }

    /// Реакция; если на последнее сообщение — лента подскролливается, чтобы пилюля не ушла под поле ввода.
    private func react(_ m: Message, _ e: String?, _ conv: Conversation) {
        store.react(conv.id, m, e)
        if m.id == store.messages(conv.id).last?.id {
            NotificationCenter.default.post(name: .sguardoBubbleGrew, object: m.id)
        }
    }

    private func showChatToast(_ t: String) {
        withAnimation(Springs.ios) { chatToast = t }
        let mine = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { if chatToast == mine { withAnimation(Springs.ios) { chatToast = nil } } }
    }

    /// Пункты меню долгого нажатия (эталон: Ответить, Скопировать, Изменить, Закрепить, Переслать, Удалить, черта, Выбрать).
    private func menuActions(_ m: Message, _ conv: Conversation) -> [MessageMenuAction] {
        var a: [MessageMenuAction] = []
        a.append(MessageMenuAction(title: "Ответить", icon: "arrowshape.turn.up.left") { startReply(m) })
        if !m.body.isEmpty {
            a.append(MessageMenuAction(title: "Скопировать", icon: "doc.on.doc") {
                UIPasteboard.general.string = m.body
                showChatToast("Скопировано")
            })
            if let t = m.translation?.text, !t.isEmpty, !Bubble.sameText(t, m.body) {
                a.append(MessageMenuAction(title: "Скопировать перевод", icon: "character.bubble") {
                    UIPasteboard.general.string = t
                    showChatToast("Скопировано")
                })
            }
        }
        if m.isOut && !m.body.isEmpty && m.externalId != nil && (conv.network == "telegram" || conv.network == "whatsapp") {
            a.append(MessageMenuAction(title: "Изменить", icon: "pencil") { startEdit(m) })
        }
        let pinned = conv.pins.contains(m.id)
        a.append(MessageMenuAction(title: pinned ? "Открепить" : "Закрепить", icon: pinned ? "pin.slash" : "pin") { togglePin(m, conv) })
        a.append(MessageMenuAction(title: "Переслать", icon: "arrowshape.turn.up.right") { forwardMsgs = [m] })
        if canUnsend(m, conv) {
            a.append(MessageMenuAction(title: "Удалить", icon: "trash", destructive: true) { confirmDelete = m })
        }
        a.append(MessageMenuAction(title: "Выбрать", icon: "checkmark.circle", separatorBefore: true) {
            withAnimation(Springs.ios) {
                selectMode = true
                selectedIds = [m.id]
            }
        })
        return a
    }

    private func startEdit(_ m: Message) {
        replyTo = nil
        editing = m
        draft = m.body
        inputFocused = true
    }

    private func canUnsend(_ m: Message, _ conv: Conversation) -> Bool {
        guard m.isOut, m.externalId != nil, conv.network == "telegram" || conv.network == "whatsapp" else { return false }
        if store.user?.isOwner == true || store.fixture { return true }
        return m.authorId != nil && m.authorId == store.user?.id
    }

    /// Всё, от чего зависит вид ленты. Пока оно не поменялось, лента не пересчитывается:
    /// набор текста, таймер записи и подсказки её больше не трогают.
    struct FeedKey: Equatable {
        let msgs: [Message]
        let texts: [Outgoing]
        let media: [PendingMedia]
        let meta: [String: String]?
        let highlight: String?
        let editing: String?
        let menu: String?
        let selectMode: Bool
        let selected: Set<String>
        let bottomH: CGFloat
        let extra: CGFloat
        let focused: Bool
        let newFrom: String?
        let atBottom: Bool
        let pinJump: String?
        let toDown: Int
        let loadingOlder: Bool
    }

    private func messagesView(_ conv: Conversation) -> some View {
        let msgs = store.messages(conv.id)
        let intent = currentIntent(conv)
        let extra: CGFloat = (intent != nil ? 104 : 0) + (replyTo != nil ? 56 : 0)
        let key = FeedKey(msgs: msgs, texts: store.pendingTexts(conv.id, msgs), media: pendingMedia, meta: conv.meta, highlight: highlight,
                          editing: editing?.id, menu: menuMsg?.id, selectMode: selectMode, selected: selectedIds, bottomH: bottomH, extra: extra,
                          focused: inputFocused, newFrom: newFrom, atBottom: atBottom, pinJump: pinJump, toDown: toDown,
                          loadingOlder: (conv.older ?? 0) > 0 && store.fullHistory[conv.id] == nil)
        return Isolated(key: key) { feed(conv, key) }.equatable()
    }

    /// Первое из непрочитанных входящих (счётчик сервера считает с конца).
    private func firstUnread() -> String? {
        guard let c = store.conversation(convId), c.unread > 0 else { return nil }
        return store.messages(convId).filter { !$0.isOut }.suffix(c.unread).first?.id
    }

    private func feed(_ conv: Conversation, _ key: FeedKey) -> some View {
        let msgs = key.msgs
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if key.loadingOlder {
                        ProgressView().tint(Pal.fg).padding(.vertical, 8)
                    }
                    ForEach(Array(msgs.enumerated()), id: \.element.id) { i, m in
                        let newDay: Bool = i == 0 || !Calendar.current.isDate(msgs[i - 1].date, inSameDayAs: m.date)
                        let first: Bool = newDay || !Self.sameGroup(msgs[i - 1], m)
                        let last: Bool = i == msgs.count - 1 || !Calendar.current.isDate(msgs[i + 1].date, inSameDayAs: m.date) || !Self.sameGroup(m, msgs[i + 1])
                        if newDay {
                            Text(Fmt.dayLong(m.date))
                                .font(Typo.body(12, .semibold))
                                .foregroundStyle(Pal.fg)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Capsule().fill(Pal.bubIn))
                                .padding(.vertical, 8)
                        }
                        if m.id == key.newFrom { NewMessagesMark().id("new-mark").transition(.opacity) }
                        if let inv = InvoiceInfo.parse(m.body), (m.attachments ?? []).isEmpty {
                            InvoiceCard(message: m, info: inv, deal: store.invoiceDeal(for: m, conv: conv))
                                .id(m.id)
                        } else {
                        Bubble(message: m, convId: convId,
                               highlighted: key.highlight == m.id || key.editing == m.id,
                               canUnsend: canUnsend(m, conv),
                               canReact: conv.network == "telegram" || conv.network == "whatsapp",
                               pinned: conv.pins.contains(m.id),
                               read: Self.isRead(m, conv),
                               isFirst: first,
                               isLast: last,
                               selectMode: key.selectMode,
                               selected: key.selected.contains(m.id),
                               onReply: { startReply(m) },
                               onDelete: { confirmDelete = m },
                               onOpenMedia: { idx in openMedia(msgs, messageId: m.id, index: idx) },
                               onQuoteTap: { id in jump(to: id, proxy: proxy) },
                               onReact: { e in react(m, e, conv) },
                               onPin: { togglePin(m, conv) },
                               onLongPress: {
                                   inputFocused = false
                                   withAnimation(Springs.ios) { menuMsg = m }
                               },
                               onToggleSelect: {
                                   if selectedIds.contains(m.id) { selectedIds.remove(m.id) } else { selectedIds.insert(m.id) }
                               },
                               onOpenFile: { a in pdfDoc = a })
                            .padding(.top, first ? 8 : 2.5)
                            .opacity(key.menu == m.id ? 0 : 1)
                            .id(m.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                        }
                    }
                    ForEach(Array(key.texts.enumerated()), id: \.element.id) { i, o in
                        // тот же пузырь, что и у настоящего сообщения: когда сервер ответит, меняются только часы на галочку
                        let prev: Message? = i > 0 ? key.texts[i - 1].message : msgs.last
                        let first: Bool = prev.map { !$0.isOut || o.at.timeIntervalSince($0.date) > 300 } ?? true
                        Bubble(message: o.message, isFirst: first, isLast: i == key.texts.count - 1, interactive: false, sendState: o.failed ? .failed : .sending)
                            .padding(.top, first ? 8 : 2.5)
                            .id(o.message.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .identity))
                        if o.failed {
                            SendFailedRow(onRetry: { store.retrySend(conv.id, o.id) }, onDrop: {
                                let text = o.text
                                store.dropSend(conv.id, o.id)
                                if draft.isEmpty { draft = text }
                            })
                        }
                    }
                    ForEach(key.media) { p in
                        PendingMediaBubble(item: p, onRetry: { restart(p) }, onDrop: { dropPending(p) })
                            .id("pending-media-" + p.id)
                    }
                    // низ ленты = место под полем ввода: прокрутка «вниз» ставит последнее сообщение над полем, а не под ним
                    Color.clear.frame(height: key.bottomH > 0 ? key.bottomH + 12 : 96 + key.extra).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.top, conv.pins.isEmpty ? 104 : 150)
            }
            .defaultScrollAnchor(.bottom)
            .trackBottom($atBottom)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await store.loadState(force: true) }
            .onAppear {
                // defaultScrollAnchor с LazyVStack не всегда открывает чат внизу (снимки CI открывались сверху)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    // есть непрочитанные — открываемся на черте «Новые сообщения», иначе внизу
                    if newFrom != nil { proxy.scrollTo("new-mark", anchor: UnitPoint(x: 0.5, y: 0.22)) }
                    else { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                #if DEBUG
                if let id = fixtureScrollTarget() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.2)) }
                }
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .sguardoBubbleGrew)) { n in
                // раскрыли расшифровку у последнего сообщения — докрутить, чтобы пузырь был целиком над полем ввода
                guard let id = n.object as? String, id == store.messages(conv.id).last?.id else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sguardoLinkCard)) { _ in
                guard atBottom || Date().timeIntervalSince(sentAt) < 3 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(Springs.ios) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: key.bottomH) { old, new in
                // панель ввода выросла (ответ, подсказка) — низ ленты не должен уйти под неё
                if new > old && atBottom { withAnimation(Springs.ios) { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .onChange(of: key.loadingOlder) { _, loading in
                // сверху догрузилась история — удержать место, где открылись
                guard !loading else { return }
                DispatchQueue.main.async {
                    if newFrom != nil && unseen == 0 { proxy.scrollTo("new-mark", anchor: UnitPoint(x: 0.5, y: 0.22)) }
                    else if atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: msgs.last?.id) { old, _ in arrived(msgs, after: old, proxy) }
            .onChange(of: key.pinJump) { _, id in
                guard let id else { return }
                jump(to: id, proxy: proxy)
                pinJump = nil
            }
            .onChange(of: key.texts.last?.id) { _, id in if id != nil { sentMine(proxy) } }
            .onChange(of: key.media.last?.id) { _, id in if id != nil { sentMine(proxy) } }
            .onChange(of: key.toDown) { _, _ in sentMine(proxy) }
            .onChange(of: key.focused) { _, f in
                // открыли клавиатуру, читая историю, — остаёмся на месте
                if f && atBottom { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation(Springs.ios) { proxy.scrollTo("bottom", anchor: .bottom) } } }
            }
            .onChange(of: key.atBottom) { _, at in if at { unseen = 0 } }
        }
    }

    /// Пришло новое: у нижнего края — плавно вниз, при чтении истории — ничего не двигаем, только считаем.
    private func arrived(_ msgs: [Message], after old: String?, _ proxy: ScrollViewProxy) {
        guard let last = msgs.last else { return }
        if atBottom || old == nil { toBottom(proxy); return }
        // последнее удалили или своё заменило заглушку — не новость
        guard !last.isOut, let i = msgs.firstIndex(where: { $0.id == old }) else { return }
        let fresh = msgs[(i + 1)...].filter { !$0.isOut }
        guard let first = fresh.first else { return }
        withAnimation(Springs.ios) {
            if unseen == 0 { newFrom = first.id }
            unseen += fresh.count
        }
    }

    /// Своё сообщение (или кнопка «вниз»): всегда к последнему, черта «Новые» больше не нужна.
    private func sentMine(_ proxy: ScrollViewProxy) {
        sentAt = Date()
        withAnimation(Springs.ios) { unseen = 0; newFrom = nil }
        toBottom(proxy)
    }

    private func jump(to id: String, proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
        highlight = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { if highlight == id { highlight = nil } } }
    }

    private func startReply(_ m: Message) {
        haptic(.medium)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { replyTo = m }
        inputFocused = true
    }

    private func header(_ conv: Conversation, _ contact: Contact) -> some View {
        let f = store.folder(contact.folderId)
        let rem = store.reminder(for: contact.id)
        let net = NetInfo.of(conv.network)
        let promised = store.deals(of: contact.id).last { $0.status == "promised" }
        return VStack(spacing: 7) {
            // эталон: сетка 1fr | auto | 1fr — капсула с именем всегда ровно по центру, что бы ни было слева и справа
            ZStack {
                HStack(spacing: 8) {
                    backButton(conv)
                    Spacer(minLength: 0)
                    if selectMode {
                        Color.clear.frame(width: 44, height: 44)
                    } else {
                        Button { store.open(.client(contact.id)) } label: {
                            Avatar(name: store.name(contact), hue: contact.displayHue, url: contact.avatar, size: 44)
                                .overlay(alignment: .bottomTrailing) {
                                    NetLogo(net: conv.network, size: 15)
                                        .overlay(Circle().stroke(CPal.chatBg, lineWidth: 1.5))
                                        .offset(x: 2, y: 2)
                                }
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("Карточка клиента")
                    }
                }
                if selectMode {
                    Text(selectedIds.isEmpty ? "Выберите сообщения" : "Выбрано: \(selectedIds.count)")
                        .font(Typo.chat(15, .semibold)).foregroundStyle(CPal.text)
                        .padding(.horizontal, 16).frame(height: 44)
                        .glassCapsule()
                } else {
                    Button { store.open(.client(contact.id)) } label: {
                        VStack(spacing: 1) {
                            Text(store.name(contact)).font(Typo.chat(15, .semibold)).tracking(-0.3).foregroundStyle(CPal.text).lineLimit(1)
                            HStack(spacing: 4) {
                                if let t = store.typing[conv.id], Date().timeIntervalSince(t.at) < 5 {
                                    HeaderTyping(kind: t.kind).transition(.opacity)
                                } else if let st = store.statusLine(conv.id) {
                                    Text(st).font(Typo.chat(11.5, .medium)).foregroundStyle(st == "в сети" ? Pal.acc : CPal.text2).lineLimit(1)
                                        .transition(.opacity)
                                } else {
                                    Text(joinHandle(net.name, contact.handle))
                                        .font(Typo.chat(11.5)).foregroundStyle(CPal.text2).lineLimit(1)
                                }
                                if store.translateOn, let lang = foreignLang(contact) {
                                    langBadge(lang)
                                }
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: store.typing[conv.id])
                        .padding(.horizontal, 16)
                        .frame(maxWidth: 204).frame(height: 44)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .glassCapsule(interactive: true)
                    .contextMenu {
                        Button { sheet = .paid } label: { Label("Оплатил — записать сумму", icon: "checkmark.circle") }
                        if promised == nil {
                            Button { promiseLater(contact) } label: { Label("Оплатит позже", icon: "clock") }
                        }
                        if store.surveyOn {
                            let sent = store.surveySent(contact.id)
                            Button { Task { await store.toggleSurvey(contact.id) } } label: {
                                Label(sent ? "Снять «Анкета отправлена»" : "Анкета отправлена", icon: sent ? "doc.badge.ellipsis" : "doc.text")
                            }
                        }
                        Divider()
                        Button { sheet = .folder } label: { Label("Папка: " + (f?.name ?? "без папки"), icon: "folder") }
                        Button { sheet = .remind } label: { Label(rem.map { "Напоминание: " + Fmt.remShort($0.date) } ?? "Напомнить", icon: "bell") }
                        if let promised, promised.amount > 0 {
                            Button(role: .destructive) { undoPromise(contact.id, promised) } label: { Label("Снять «Ждём оплату»", icon: "xmark.circle") }
                        }
                    }
                    .padding(.horizontal, 60)
                }
            }
            if let pid = conv.pins.first, let pm = store.messages(conv.id).first(where: { $0.id == pid }), !selectMode {
                pinnedBar(pm, conv)
            }
            if let promised, !selectMode {
                payBar(promised, contact)
            } else if store.surveyOn, store.surveySent(contact.id), !selectMode {
                SurveyBadge()
            }
            if let t = chatToast {
                ChatToast(text: t).padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .animation(Springs.ios, value: chatToast)
        .animation(Springs.ios, value: selectMode)
    }

    /// «Назад» в капсуле: сколько непрочитанных в других чатах (как в Telegram).
    private func backButton(_ conv: Conversation) -> some View {
        let other: Int = max(0, store.totalUnread - (conv.isMuted || conv.isArchived ? 0 : conv.unread))
        return Button {
            haptic()
            if selectMode { withAnimation(Springs.ios) { selectMode = false; selectedIds = [] } } else { store.pop() }
        } label: {
            HStack(spacing: 2) {
                if selectMode {
                    Image(icon: "xmark").font(.system(size: 17, weight: .semibold))
                } else {
                    Image(icon: "chevron.left").font(.system(size: 19, weight: .semibold))
                    if other > 0 {
                        Text(other > 99 ? "99+" : "\(other)").font(Typo.chat(14, .semibold)).monospacedDigit().foregroundStyle(Pal.acc)
                    }
                }
            }
            .foregroundStyle(CPal.text)
            .padding(.leading, other > 0 && !selectMode ? 8 : 0).padding(.trailing, other > 0 && !selectMode ? 12 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .glassCapsule(interactive: true)
        .accessibilityLabel(other > 0 ? "Назад, непрочитанных: \(other)" : "Назад")
    }

    /// Закреп как в эталоне: капсула 38, полоска акцента, «Закреп:» и текст, миниатюра у медиа, крестик.
    private func pinnedBar(_ m: Message, _ conv: Conversation) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Pal.acc).frame(width: 2.5, height: 20)
            if let a = (m.attachments ?? []).first(where: { $0.kind == "image" || ($0.kind == "video" && $0.round != true) }) {
                MediaTile(raw: a.url, video: false, width: 24, corner: 6, fixedHeight: 24, thumb: a.thumb)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 5) {
                Text(conv.pins.count > 1 ? "Закреп \(conv.pins.count):" : "Закреп:").font(Typo.chat(11.5, .bold)).foregroundStyle(Pal.acc)
                Text(m.preview).font(Typo.chat(12.5)).foregroundStyle(CPal.text).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { store.pinMessage(conv.id, m, false); showChatToast("Сообщение откреплено") } label: {
                Image(icon: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(CPal.text3).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel("Открепить")
        }
        .padding(.leading, 11).padding(.trailing, 4)
        .frame(height: 38)
        .contentShape(Rectangle())
        .onTapGesture { haptic(); pinJump = m.id }
        .glassCapsule()
        .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
    }

    /// «Ждём оплату» под шапкой: сумма и кнопка «Оплатил» — открывает лист с суммой (её можно поправить).
    private func payBar(_ d: Deal, _ contact: Contact) -> some View {
        let overdue = store.isOverdue(d)
        return HStack(spacing: 8) {
            Image(icon: "clock").font(.system(size: 13, weight: .semibold)).foregroundStyle(overdue ? Pal.danger : Pal.apricot)
            Text((overdue ? "Просрочено" : "Ждём оплату") + (d.amount > 0 ? " · " + Fmt.money(d.amount, currency: store.currency) : ""))
                .font(Typo.chat(12.5, .semibold)).foregroundStyle(CPal.text).lineLimit(1)
            if store.surveyOn, store.surveySent(contact.id) { SurveyBadge(compact: true) }
            Spacer(minLength: 0)
            Button { haptic(); sheet = .paid } label: {
                Text("Оплатил").font(Typo.chat(13, .semibold)).padding(.horizontal, 12).frame(height: 28).primaryFill(14)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Оплатил — записать сумму")
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 38)
        .glassCapsule()
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func promiseLater(_ contact: Contact) {
        let amount = store.dealDraft[contact.id] ?? 0
        let body: [String: Any] = ["type": "promise", "contactId": contact.id, "productId": NSNull(), "amount": amount, "remindAt": isoString(RemPreset.tomorrow.date)]
        Task { await store.perform([body], contactId: contact.id, ok: "В «Оплатит позже», напомню завтра в 10:00") }
    }

    /// Метка в шапке: крестик снимает её с клиента (с «Отменить»).
    private func tagChip(_ t: String, contact: Contact) -> some View {
        HStack(spacing: 4) {
            if let ic = tagIcon(t) { Image(icon: ic).font(.system(size: 11, weight: .semibold)) }
            Text(tagTitle(t)).font(Typo.body(13, .semibold)).lineLimit(1)
            Button { removeTag(t, contact) } label: {
                Image(icon: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .accessibilityLabel("Снять метку \(tagTitle(t))")
        }
        .foregroundStyle(Pal.ink)
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 32)
        .background(Capsule().fill(labelColor(t)))
        .onTapGesture { store.open(.client(contact.id)) }
    }

    private func removeTag(_ t: String, _ c: Contact) {
        var tags = c.tags ?? []
        tags.removeAll { $0 == t }
        let body: [String: Any] = ["type": "updateContact", "contactId": c.id, "tags": tags]
        Task { await store.perform([body], contactId: c.id, ok: "Метка «\(tagTitle(t))» снята") }
    }

    private func done(_ r: Reminder, _ contactId: String) {
        Task { await store.perform([["type": "doneReminder", "id": r.id]], contactId: contactId, ok: "Напоминание выполнено") }
    }

    private func removeReminder(_ r: Reminder, _ contactId: String) {
        Task { await store.perform([["type": "removeReminder", "id": r.id]], contactId: contactId, ok: "Напоминание удалено") }
    }

    private func undoPromise(_ contactId: String, _ d: Deal) {
        Task { await store.perform([["type": "removeDeal", "id": d.id]], contactId: contactId, ok: "Обещание снято") }
    }

    private func currentIntent(_ conv: Conversation) -> Intent? {
        guard let m = conv.last, !m.isOut, !store.hintOff.contains(conv.id + "|" + m.id) else { return nil }
        return Intent.cached(m.body)
    }

    private func bottom(_ conv: Conversation, _ contact: Contact) -> some View {
        let intent = currentIntent(conv)
        return VStack(spacing: 10) {
            if !atBottom && !selectMode && !isRecActive {
                HStack {
                    Spacer()
                    ScrollDownButton(count: unseen) { haptic(); toDown += 1 }
                }
                .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
            }
            // ход перевода виден в самих сообщениях, внизу — только сбой с кнопкой «Повторить»
            if let t = store.translating[conv.id], t != .working, !selectMode, !isRecActive {
                TranslateStatus(phase: t) { Task { await store.translateIncoming(conv.id) } }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if selectMode {
                let picked = store.messages(conv.id).filter { selectedIds.contains($0.id) }
                MessageSelectionBar(count: picked.count,
                             canDelete: !picked.isEmpty && picked.allSatisfy { canUnsend($0, conv) },
                             onDelete: { Task { await deleteSelected(picked, conv) } },
                             onForward: { forwardMsgs = picked })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
            if let e = editing, !isRecActive {
                editBar(e)
            }
            if let intent, let m = conv.last, !isRecActive, editing == nil {
                intentCard(intent, m, conv, contact)
            }
            if let r = replyTo, !isRecActive {
                replyBar(r)
            }
            if let link = draftLink, link != hiddenLink, !isRecActive, editing == nil {
                DraftLinkBar(url: link) { withAnimation(Springs.ios) { hiddenLink = link } }
                    .id(link)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !(store.scheduled[conv.id] ?? []).isEmpty, !isRecActive {
                scheduledBar(conv)
            }
            if store.translateOn, inputFocused, let lang = foreignLang(contact), !isRecActive {
                translateChip(lang)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            composer(conv)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .animation(Springs.ios, value: selectMode)
        .animation(Springs.ios, value: atBottom)
        .animation(Springs.ios, value: store.translating[conv.id])
        .animation(Springs.ios, value: editing?.id)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: intent?.title)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: replyTo?.id)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: inputFocused)
    }

    private func intentCard(_ intent: Intent, _ m: Message, _ conv: Conversation, _ contact: Contact) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(icon: "sparkle").font(.system(size: 15, weight: .bold)).foregroundStyle(Pal.acc)
                Text(intent.title).font(Typo.body(14, .semibold)).foregroundStyle(Pal.fg)
                Spacer()
                Text("клиент не увидит").font(Typo.body(12)).foregroundStyle(Pal.fg3)
            }
            VStack(spacing: 8) {
                Button {
                    if intent.paid {
                        store.hideHint(conv.id, lastMessageId: m.id)
                        sheet = .paid
                    } else {
                        Task { await apply(intent, contact) }
                    }
                } label: {
                    Text(intent.action).font(Typo.body(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44).primaryFill(22)
                }
                .buttonStyle(PressStyle())
                HStack(spacing: 8) {
                if intent.promise {
                    Button { store.hideHint(conv.id, lastMessageId: m.id); sheet = .paid } label: {
                        Text("Уже оплатил").font(Typo.body(13.5, .semibold)).foregroundStyle(Pal.fg).frame(maxWidth: .infinity).frame(height: 40).background(Capsule().fill(Pal.fill)).contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
                Button { withAnimation { store.hideHint(conv.id, lastMessageId: m.id) } } label: {
                    Text("Нет").font(Typo.body(13.5, .semibold)).foregroundStyle(Pal.fg).frame(maxWidth: .infinity).frame(height: 40).background(Capsule().fill(Pal.fill)).contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glassRect(22)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Правка: плашка над полем ввода, как ответ; отправка сохраняет новый текст.
    private func editBar(_ m: Message) -> some View {
        HStack(spacing: 10) {
            Image(icon: "pencil").font(.system(size: 15, weight: .semibold)).foregroundStyle(Pal.acc)
            Rectangle().fill(Pal.acc).frame(width: 2.5).clipShape(Capsule())
            VStack(alignment: .leading, spacing: 1) {
                Text("Изменить сообщение").font(Typo.chat(12, .semibold)).foregroundStyle(Pal.acc)
                Text(m.preview).font(Typo.chat(13)).foregroundStyle(CPal.text2).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(Springs.ios) { editing = nil }
                draft = ""
            } label: {
                Image(icon: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(CPal.text).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel("Не изменять")
        }
        .padding(.horizontal, 12).frame(height: 48)
        .glass(.light, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func deleteSelected(_ picked: [Message], _ conv: Conversation) async {
        var n = 0
        for m in picked where canUnsend(m, conv) {
            if await store.unsend(m.id, convId: conv.id) { n += 1 }
        }
        withAnimation(Springs.ios) { selectMode = false; selectedIds = [] }
        if n > 0 { showChatToast(n == 1 ? "Сообщение удалено" : "Удалено: \(n)") }
    }

    private func replyBar(_ r: Message) -> some View {
        HStack(spacing: 10) {
            Image(icon: "arrowshape.turn.up.left.fill").font(.system(size: 15)).foregroundStyle(Pal.acc)
            Rectangle().fill(Pal.acc).frame(width: 3).clipShape(Capsule())
            VStack(alignment: .leading, spacing: 1) {
                Text(r.isOut ? "Ответ на ваше сообщение" : "Ответ клиенту").font(Typo.body(12, .semibold)).foregroundStyle(Pal.acc)
                Text(r.preview).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { withAnimation { replyTo = nil } } label: {
                Image(icon: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Pal.fg).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel("Не отвечать")
        }
        .padding(.horizontal, 12).frame(height: 48)
        .glassRect(18)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func scheduledBar(_ conv: Conversation) -> some View {
        let items: [ScheduledMessage] = (store.scheduled[conv.id] ?? []).sorted { $0.date < $1.date }
        let failed: Bool = items.contains { $0.status == "failed" }
        return Button { sheet = .scheduled } label: {
            HStack(spacing: 8) {
                Image(icon: failed ? "exclamationmark.circle.fill" : "clock.fill").font(.system(size: 14))
                    .foregroundStyle(failed ? Pal.danger : Pal.acc)
                Text("Запланировано: \(items.count)").font(Typo.body(13, .semibold)).foregroundStyle(Pal.fg)
                if let first = items.first { Text("· " + Fmt.whenFull(first.date)).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1) }
                Spacer(minLength: 0)
                Image(icon: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Pal.fg3)
            }
            .padding(.horizontal, 14).frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .glassRect(19, .light)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: перевод при отправке

    /// Язык клиента для перевода. Сервер может ошибиться (ссылка t.me сделала русского клиента «английским»),
    /// поэтому доверяем contact.lang, только если сами входящие это подтверждают.
    private func foreignLang(_ c: Contact) -> String? {
        guard let l = c.lang?.lowercased(), !l.isEmpty, !l.hasPrefix("ru") else { return nil }
        let msgs: [Message] = store.conversation(convId)?.messages ?? []
        return incomingLooksForeign(msgs) ? l : nil
    }

    /// Большинство из последних 6 входящих с текстом (≥12 букв без ссылок, @ и #) — не кириллица.
    private func incomingLooksForeign(_ msgs: [Message]) -> Bool {
        var foreign = 0
        var total = 0
        for m in msgs.reversed() where !m.isOut {
            if total >= 6 { break }
            let words: [Substring] = m.body.split(whereSeparator: { $0.isWhitespace })
            let clean: [Substring] = words.filter { (w: Substring) -> Bool in
                let lw: String = w.lowercased()
                return !(lw.hasPrefix("@") || lw.hasPrefix("#") || lw.contains("://") || lw.hasPrefix("www.") || lw.contains("t.me/"))
            }
            var letters = 0
            var cyr = 0
            for w in clean {
                for u in w.unicodeScalars where CharacterSet.letters.contains(u) {
                    letters += 1
                    if (0x0400...0x04FF).contains(Int(u.value)) { cyr += 1 }
                }
            }
            guard letters >= 12 else { continue }
            total += 1
            if cyr * 2 < letters { foreign += 1 }
        }
        return total > 0 && foreign * 2 > total
    }

    /// Переводить исходящие этого чата: только если клиент и правда пишет не по-русски.
    private var canTranslate: Bool {
        guard let conv = store.conversation(convId), let c = store.contact(conv.contactId) else { return false }
        return foreignLang(c) != nil
    }

    /// Значок языка в шапке: «🌐 EN». Тап — лист с объяснением и переключателем (перехватывает тап у карточки клиента).
    private func langBadge(_ lang: String) -> some View {
        HStack(spacing: 3) {
            Image(icon: "globe").font(.system(size: 9, weight: .semibold))
            Text(String(lang.prefix(2)).uppercased()).font(Typo.body(10, .semibold))
        }
        .foregroundStyle(store.translateOut ? Pal.page : Pal.fg)
        .padding(.horizontal, 6).frame(height: 16)
        .background(Capsule().fill(store.translateOut ? Pal.fg.opacity(0.85) : Pal.fg.opacity(0.18)))
        .contentShape(Rectangle().inset(by: -8))
        .highPriorityGesture(TapGesture().onEnded { haptic(); sheet = .translate })
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Перевод переписки")
    }

    /// Компактный переключатель над полем ввода (только пока поле в фокусе): «🌐 RU → EN» и тумблер.
    private func translateChip(_ lang: String) -> some View {
        let code: String = String(lang.prefix(2)).uppercased()
        let on = store.translateOut
        return HStack {
            Button {
                haptic()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { store.translateOut.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(icon: "character.bubble").font(.system(size: 14))
                    Text(on ? "Уйдёт на \(LangName.prepIn(lang))" : "Уйдёт как написано").font(Typo.body(14, .medium)).lineLimit(1)
                        .contentTransition(.opacity)
                    Text(on ? code : "RU").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(on ? Pal.onAcc : Pal.fg2)
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(Capsule().fill(on ? Pal.acc : Pal.fill))
                }
                .foregroundStyle(on ? Pal.fg : Pal.fg2)
                .padding(.leading, 12).padding(.trailing, 7).frame(height: 34)
                .glassCapsule(.light)
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(on ? "Перевод ответа включён" : "Перевод ответа выключен")
            Spacer(minLength: 0)
        }
    }

    // MARK: поле ввода и запись

    /// Одно цельное поле, как в приложении Claude: «+», текст, шаблоны (при тексте — «отправить позже») и круглая кнопка внутри.
    private func composer(_ conv: Conversation) -> some View {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canNote = conv.network == "telegram"
        return ZStack(alignment: .bottomTrailing) {
            HStack(alignment: .bottom, spacing: 2) {
                Group {
                    switch recPhase {
                    case .idle: textField(conv, hasText: hasText)
                    case .recording: recordingBar
                    case .locked: lockedBar
                    case .preview: previewBar
                    }
                }
                .transition(.opacity)
                // место под круглую кнопку: сама она поверх стекла, чтобы при записи раздуваться за край поля
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(6)
            .frame(minHeight: 56)
            .glass(.light, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            mainButton(conv, hasText: hasText, canNote: canNote).padding(6)
            if recPhase == .recording {
                lockHint.offset(x: -6, y: -74)
            }
            if let tip = modeTip, recPhase == .idle {
                Text(tip).font(Typo.chat(13, .medium)).foregroundStyle(CPal.text).lineLimit(1).fixedSize()
                    .padding(.horizontal, 14).frame(height: 34)
                    .glassCapsule(.light)
                    .offset(y: -64)
                    .transition(.scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
    }

    /// Меню «+» раскрывается прямо над полем, клавиатура остаётся на месте.
    private var plusMenu: some View {
        Menu {
            Button { inputFocused = false; sheet = .attach } label: { Label("Медиа", icon: "photo.on.rectangle") }
            Button { inputFocused = false; showFiles = true } label: { Label("Файл", icon: "doc") }
            Divider()
            Button { inputFocused = false; sheet = .invoice } label: { Label("Счёт", icon: "rublesign.circle") }
            Button { inputFocused = false; sheet = .paid } label: { Label("Записать оплату", icon: "checkmark.circle") }
            Divider()
            Button { sheet = .templates } label: { Label("Шаблоны", icon: "tag") }
            Button { openLater() } label: { Label("Отправить позже", icon: "clock") }
        } label: {
            Image(icon: "plus").font(.system(size: 21, weight: .regular)).foregroundStyle(Pal.fg)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Прикрепить")
    }

    private func openLater() {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !(store.scheduled[convId] ?? []).isEmpty { inputFocused = false; sheet = .scheduled }
            else { store.show("Напишите сообщение, потом выберите, когда отправить"); inputFocused = true }
        } else {
            inputFocused = false; sheet = .schedule
        }
    }

    private func textField(_ conv: Conversation, hasText: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            plusMenu
            TextField("", text: $draft, prompt: Text("Сообщение").foregroundColor(Pal.fg2), axis: .vertical)
                .lineLimit(1...6)
                .font(Typo.body(17))
                .foregroundStyle(Pal.fg)
                .tint(Pal.acc)
                .focused($inputFocused)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("composer")
            if editing == nil {
                Button { if hasText { openLater() } else { sheet = .templates } } label: {
                    Image(icon: hasText ? "clock" : "tag").font(.system(size: 18)).foregroundStyle(Pal.fg.opacity(0.75))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(hasText ? "Отправить позже" : "Шаблоны")
            }
        }
    }

    private var recordingBar: some View {
        let cancelProgress: Double = Double(min(1, max(0, -dragX / 110)))
        return HStack(spacing: 10) {
            liveTime(note: notePhase != .idle, dot: 10)
            if notePhase == .idle {
                LiveWave(recorder: recorder).opacity(1 - cancelProgress)
            } else {
                Spacer(minLength: 4)
            }
            HStack(spacing: 4) {
                Image(icon: "chevron.left").font(.system(size: 13, weight: .semibold))
                Text("отмена").font(Typo.body(14)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(Pal.fg2.opacity(1 - cancelProgress * 0.7))
            .offset(x: min(0, dragX * 0.5))
            // место под раздутую кнопку записи
            .padding(.trailing, 26)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    /// Мигающая точка и время с сотыми (0:03,27): обновляются с частотой экрана, остальной экран не трогают.
    private func liveTime(note: Bool, dot: CGFloat) -> some View {
        TimelineView(.animation) { _ in
            let t: TimeInterval = note ? cam.liveElapsed : recorder.liveElapsed
            HStack(spacing: 10) {
                Circle().fill(Pal.danger).frame(width: dot, height: dot)
                    .opacity(0.35 + 0.65 * (0.5 + 0.5 * cos(t * .pi * 2)))
                Text(durationText(t)).font(Typo.body(15, .medium)).monospacedDigit().foregroundStyle(Pal.fg)
                    .lineLimit(1).fixedSize()
            }
        }
    }

    private var lockHint: some View {
        VStack(spacing: 4) {
            Image(icon: "lock.fill").font(.system(size: 14, weight: .semibold))
            Image(icon: "chevron.up").font(.system(size: 12, weight: .bold))
        }
        .foregroundStyle(Pal.fg)
        .frame(width: 44, height: 70)
        .glass(.light, in: Capsule())
        .offset(y: min(0, dragY * 0.4))
        .transition(.opacity)
        .accessibilityLabel("Вверх — запись без рук")
    }

    @ViewBuilder private var lockedBar: some View {
        if notePhase == .locked {
            HStack(spacing: 10) {
                Button { cancelNote() } label: {
                    Image(icon: "trash").font(.system(size: 17)).foregroundStyle(Pal.danger).frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Удалить кружок")
                liveTime(note: true, dot: 9)
                Text("кружок · без рук").font(Typo.body(14)).foregroundStyle(Pal.fg2).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
        } else {
            voiceLockedBar
        }
    }

    private var voiceLockedBar: some View {
        HStack(spacing: 10) {
            Button { recorder.cancel() } label: {
                Image(icon: "trash").font(.system(size: 17)).foregroundStyle(Pal.danger).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .accessibilityLabel("Удалить запись")
            liveTime(note: false, dot: 9)
            LiveWave(recorder: recorder).opacity(recorder.paused ? 0.4 : 1)
            Button { recorder.togglePause() } label: {
                Image(icon: recorder.paused ? "mic.fill" : "pause.fill").font(.system(size: 14)).foregroundStyle(Pal.fg).frame(width: 34, height: 34)
                    .background(Circle().fill(Pal.fg.opacity(0.12)))
            }
            .accessibilityLabel(recorder.paused ? "Продолжить запись" : "Пауза")
            // прослушать можно на паузе: одна лишняя кнопка во время записи не мешает
            if recorder.paused {
            Button { recorder.toPreview() } label: {
                Image(icon: "play.fill").font(.system(size: 14)).foregroundStyle(Pal.onAcc).frame(width: 34, height: 34)
                    .background(Circle().fill(Pal.acc))
            }
            .transition(.scale(scale: 0.5).combined(with: .opacity))
            .accessibilityLabel("Остановить и прослушать")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    @ViewBuilder private var previewBar: some View {
        if notePhase == .preview {
            HStack(spacing: 10) {
                Button { cancelNote() } label: {
                    Image(icon: "trash").font(.system(size: 17)).foregroundStyle(Pal.danger).frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Удалить кружок")
                Image(icon: "video.circle.fill").font(.system(size: 20)).foregroundStyle(Pal.acc)
                Text("Кружок готов").font(Typo.body(15, .medium)).foregroundStyle(Pal.fg)
                Spacer(minLength: 0)
                Text(durationText(cam.elapsed)).font(Typo.body(14, .medium)).monospacedDigit().foregroundStyle(Pal.fg2)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
        } else {
            voicePreviewBar
        }
    }

    private var voicePreviewBar: some View {
        HStack(spacing: 10) {
            Button { recorder.cancel() } label: {
                Image(icon: "trash").font(.system(size: 17)).foregroundStyle(Pal.danger).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .accessibilityLabel("Удалить запись")
            Button { recorder.togglePlay() } label: {
                Image(icon: recorder.playing ? "pause.fill" : "play.fill").font(.system(size: 14)).foregroundStyle(Pal.onAcc)
                    .frame(width: 32, height: 32).background(Circle().fill(Pal.acc))
            }
            .accessibilityLabel(recorder.playing ? "Пауза" : "Прослушать")
            FullWave(levels: recorder.levels, progress: recorder.playing || recorder.playProgress > 0 ? recorder.playProgress : nil)
            Text(durationText(recorder.elapsed)).font(Typo.body(14, .medium)).monospacedDigit().foregroundStyle(Pal.fg2)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    /// Правая кнопка: текст — отправить; запись без рук / прослушивание — отправить голосовое;
    /// иначе микрофон (или камера кружка в Telegram): удержать — записать, нажать — сменить режим.
    private func mainButton(_ conv: Conversation, hasText: Bool, canNote: Bool) -> some View {
        let phase: VoiceRecorder.Phase = recPhase
        let recording: Bool = phase == .recording
        let sendMode: Bool = hasText || phase == .locked || phase == .preview
        let icon: String = sendMode ? (editing != nil && hasText ? "checkmark" : "arrow.up") : (videoMode && canNote ? "video.fill" : "mic.fill")
        let filled: Bool = sendMode || recording
        let recIcon: String = notePhase == .recording ? "video.fill" : "mic.fill"
        return ZStack {
            Image(icon: recording ? recIcon : icon)
                .font(.system(size: 19, weight: sendMode ? .bold : .regular))
                .foregroundStyle(filled ? Pal.onAcc : Pal.page)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 44, height: 44)
        .background(Circle().fill(recording ? Pal.danger : (filled ? Pal.acc : Pal.fg)))
        .contentShape(Circle())
        // стекло двигается вместе с кнопкой: без «второго кружка» за красным микрофоном
        // как в Telegram: кнопка раздувается и дышит в такт голосу
        .background {
            if recording {
                TimelineView(.animation) { _ in
                    Circle().fill(Pal.danger.opacity(0.22))
                        .scaleEffect(1.25 + recorder.level * 0.85)
                        .animation(.easeOut(duration: 0.12), value: recorder.level)
                }
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .scaleEffect(recording ? 1.7 : 1)
        .offset(x: recording ? min(0, dragX) : 0, y: recording ? min(0, dragY) : 0)
        // высокий приоритет: запись начинается в момент касания, интерактивное стекло не задерживает жест
        .highPriorityGesture(holdGesture(conv, canNote: canNote, sendMode: sendMode, hasText: hasText))
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: sendMode)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: phase)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: videoMode)
        .accessibilityLabel(sendMode ? "Отправить" : (videoMode && canNote ? "Записать кружок" : "Записать голосовое"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tapSend(conv, sendMode: sendMode, hasText: hasText, note: videoMode && canNote) }
        .accessibilityAction(named: "Сменить голосовое и кружок") { if canNote && !sendMode { videoMode.toggle() } }
    }

    private func tapSend(_ conv: Conversation, sendMode: Bool, hasText: Bool, note: Bool = false) {
        guard sendMode else {
            // VoiceOver: запись без удержания
            if note { recordNoteHandsFree(); return }
            Task { @MainActor in if await recorder.start() { recorder.lock() } else { noMic = true } }
            return
        }
        if hasText && recPhase == .idle {
            Task { await send(conv) }
        } else if notePhase == .locked {
            stopNote(.send)
        } else if notePhase == .preview, let url = cam.outputURL {
            closeNote(keepFile: true)
            Task { await sendNote(url) }
        } else {
            Task { await sendVoice() }
        }
    }

    /// Один жест на кнопке: в режиме «отправить» — нажатие, иначе удержание (запись) или короткое нажатие (смена режима).
    /// Маску жеста не переключаем: сброс жеста посреди удержания оставил бы кнопку «нажатой».
    private func holdGesture(_ conv: Conversation, canNote: Bool, sendMode: Bool, hasText: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if !pressing {
                    pressing = true
                    pressSendMode = sendMode
                    if !sendMode {
                        beginHold(canNote: canNote, at: v.time)
                    } else if hasText && recPhase == .idle {
                        sendHoldTask?.cancel()
                        sendHoldTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            guard !Task.isCancelled, pressing else { return }
                            sendHoldTask = nil
                            pressSendMode = false
                            haptic(.medium)
                            inputFocused = false
                            sheet = .schedule
                        }
                    }
                }
                guard recPhase == .recording else { return }
                dragX = min(0, v.translation.width)
                dragY = min(0, v.translation.height)
                if v.translation.width < -104 {
                    if notePhase == .recording { cancelNote() } else { recorder.cancel(); haptic(.rigid) }
                    resetDrag()
                } else if v.translation.height < -52 {
                    if notePhase == .recording {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { notePhase = .locked }
                        haptic(.medium)
                    } else {
                        recorder.lock()
                    }
                    resetDrag()
                }
            }
            .onEnded { v in
                pressing = false
                sendHoldTask?.cancel()
                sendHoldTask = nil
                resetDrag()
                if pressSendMode {
                    // отпустили над кнопкой — отправляем
                    if abs(v.translation.width) < 40 && abs(v.translation.height) < 40 { tapSend(conv, sendMode: true, hasText: hasText) }
                    return
                }
                endHold(canNote: canNote, at: v.time)
            }
    }

    private func resetDrag() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { dragX = 0; dragY = 0 }
    }

    /// Запись начинается сразу при касании (как в Telegram); если отпустили быстро — это был тап, запись выбрасывается.
    private func beginHold(canNote: Bool, at: Date) {
        holdTask?.cancel()
        // время касания из самого жеста: тяжёлый запуск камеры не растягивает тап до «удержания»
        pressAt = at
        holdShown = false
        holdTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(tapLimit * 1_000_000_000))
            guard !Task.isCancelled, pressing else { return }
            // клавиатуру прячем только при записи: короткое нажатие её не трогает
            inputFocused = false
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { holdShown = true; modeTip = nil }
            haptic(.medium)
        }
        if videoMode && canNote {
            startNote()
            return
        }
        Task { @MainActor in
            let ok = await recorder.start()
            if !ok {
                if AVAudioApplication.shared.recordPermission == .denied { noMic = true }
                else { store.show("Не удалось включить микрофон, попробуй ещё раз", ok: false) }
            } else if !pressing || notePhase != .idle, recorder.phase == .recording {
                // отпустили раньше, чем включился микрофон, или уже пишем кружок — запись не начинаем
                recorder.cancel()
            }
        }
    }

    private func endHold(canNote: Bool, at: Date) {
        // тап или удержание — по времени событий жеста (не по таймеру: занятый запуском камеры поток его задерживает)
        let quick: Bool = pressAt.map { at.timeIntervalSince($0) < tapLimit } ?? false
        pressAt = nil
        holdTask?.cancel()
        holdTask = nil
        holdShown = false
        if quick {
            // короткое нажатие: в Telegram меняет голосовое на кружок и обратно, в других сетях — подсказка
            if notePhase == .recording { stopNote(.discard) } else { recorder.cancel() }
            haptic()
            if canNote {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { videoMode.toggle() }
                showModeTip(videoMode ? "Видео — удерживайте. Звук — нажмите" : "Звук — удерживайте. Видео — нажмите")
            } else {
                showModeTip("Удерживайте, чтобы записать голосовое")
            }
            return
        }
        if notePhase == .recording {
            stopNote(.send)
        } else if recorder.phase == .recording {
            Task { await sendVoice() }
        }
    }

    /// Вниз после отправки или нового сообщения: сразу и ещё раз, когда пузырь встал на место (вставка анимируется).
    private func toBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { withAnimation(Springs.ios) { proxy.scrollTo("bottom", anchor: .bottom) } }
    }

    private func showModeTip(_ t: String) {
        withAnimation(Springs.ios) { modeTip = t }
        guard !store.fixture else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { if modeTip == t { withAnimation(Springs.ios) { modeTip = nil } } }
    }

    /// Вспышка как в Telegram: у фронтальной — белый экран и полная яркость, у основной — фонарик сзади.
    private func setNoteFlash(_ on: Bool) {
        haptic()
        withAnimation(.easeOut(duration: 0.2)) { noteFlash = on }
        applyFlash(front: cam.isFront)
    }

    /// Привести вспышку к текущей камере (после включения или переворота).
    private func applyFlash(front: Bool) {
        let screen = noteFlash && front
        if screen {
            if savedBrightness == nil { savedBrightness = UIScreen.main.brightness }
            UIScreen.main.brightness = 1
        } else if let b = savedBrightness {
            UIScreen.main.brightness = b
            savedBrightness = nil
        }
        cam.torch(noteFlash && !front)
    }

    // MARK: кружок над полем ввода

    private var recPhase: VoiceRecorder.Phase {
        // отменённый кружок ещё закрывает файл, но на экране записи уже нет
        let p = noteFinish == .discard ? .idle : (notePhase != .idle ? notePhase : recorder.phase)
        // первые доли секунды удержания запись не показываем: вдруг это тап
        return p == .recording && pressing && !holdShown ? .idle : p
    }
    private var recElapsed: TimeInterval { notePhase != .idle ? cam.elapsed : recorder.elapsed }
    private var isRecActive: Bool { recPhase != .idle }

    private func startNote() {
        cam.problem = nil
        cam.reset()
        noteFinish = nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { notePhase = .recording }
        if store.fixture { return }
        // запись идёт с момента касания: камера включается параллельно, файл начнётся с первого кадра
        cam.prepare()
        cam.record()
    }

    /// VoiceOver: кружок без удержания.
    private func recordNoteHandsFree() {
        inputFocused = false
        videoMode = true
        startNote()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { notePhase = .locked }
        haptic(.medium)
    }

    /// Остановить запись: отправить, показать для прослушивания или выбросить.
    private func stopNote(_ finish: NoteFinish) {
        guard notePhase == .recording || notePhase == .locked else { return }
        if store.fixture {
            if finish == .send { store.show("Отправлено") }
            closeNote()
            return
        }
        let tooShort: Bool = !cam.recording || (finish == .send && cam.liveElapsed < 0.5)
        if tooShort {
            if finish != .discard { store.show("Слишком коротко — держи кнопку дольше", ok: false) }
            noteFinish = .discard
            if cam.recording { cam.stop() } else { closeNote() }
            return
        }
        noteFinish = finish
        cam.stop()
    }

    private func cancelNote() {
        haptic(.rigid)
        if notePhase == .preview { closeNote() } else { stopNote(.discard) }
    }

    /// Файл кружка записан (отпустили, «стоп» или упёрлись в 60 с).
    private func noteRecorded(_ url: URL) {
        let finish: NoteFinish = noteFinish ?? (notePhase == .locked ? .preview : .send)
        noteFinish = nil
        switch finish {
        case .send:
            closeNote(keepFile: true)
            haptic(.medium)
            Task { await sendNote(url) }
        case .preview:
            cam.shutdown()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { notePhase = .preview }
        case .discard:
            closeNote()
        }
    }

    private func closeNote(keepFile: Bool = false) {
        cam.shutdown()
        if keepFile {
            cam.outputURL = nil
            cam.elapsed = 0
        } else {
            cam.reset()
        }
        noteFinish = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { notePhase = .idle }
    }

    /// Живой круг камеры над полем ввода (поверх ленты), кольцо до 60 с; в режиме без рук — «сменить камеру» и «стоп».
    @ViewBuilder private var noteOverlay: some View {
        if notePhase != .idle && noteFinish != .discard && !(notePhase == .recording && pressing && !holdShown) {
            ZStack(alignment: .bottom) {
                // как в Telegram: чат за кружком размыт; «вспышка» — белый экран
                Group {
                    if noteFlash && cam.isFront { Color.white } else { Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.25)) }
                }
                .ignoresSafeArea()
                .allowsHitTesting(notePhase != .recording)
                noteCircle
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: -42)
                    .transition(.scale(scale: 0.22, anchor: .bottomTrailing).combined(with: .opacity))
                if notePhase == .recording || notePhase == .locked {
                    HStack(spacing: 10) {
                        noteControl(icon: "arrow.triangle.2.circlepath.camera", label: "Сменить камеру") { haptic(); cam.switchCamera() }
                        noteControl(icon: noteFlash ? "bolt.fill" : "bolt.slash", label: noteFlash ? "Выключить вспышку" : "Вспышка",
                                    tint: noteFlash ? Pal.ink : .white, fill: noteFlash ? .white : nil) { setNoteFlash(!noteFlash) }
                        Spacer()
                        if notePhase == .locked {
                            noteControl(icon: "stop.fill", label: "Стоп", tint: Pal.danger) { haptic(); stopNote(.preview) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 84)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .transition(.opacity)
            .onDisappear { if noteFlash { setNoteFlash(false) } }
            .accessibilityIdentifier("note-overlay")
        }
    }

    /// Кружок 282: картинка камеры, внутри тонкое белое кольцо 60 секунд (дорожка 22 %), как в Telegram iOS 26.
    private var noteCircle: some View {
        let side: CGFloat = 282
        return ZStack {
            Circle().fill(Color.black.opacity(0.3))
            noteCircleContent
                .frame(width: side, height: side)
                .clipShape(Circle())
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 3.5).padding(9)
            TimelineView(.animation) { _ in
                let progress: Double = min(1, (notePhase == .preview ? cam.elapsed : cam.liveElapsed) / CameraModel.maxDuration)
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(9)
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
    }

    @ViewBuilder private var noteCircleContent: some View {
        if notePhase == .preview, let url = cam.outputURL {
            LoopingVideo(url: url)
        } else if store.fixture {
            Image(uiImage: fixtureNoteImage()).resizable().scaledToFill()
        } else if cam.ready {
            CameraPreview(session: cam.session)
        } else {
            // камера включается за доли секунды — без крутилки, просто тёмный круг
            LinearGradient(colors: [Color.black.opacity(0.55), Color.black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func noteControl(icon: String, label: String, tint: Color = .white, fill: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(Circle().fill(fill ?? Color(red: 24 / 255, green: 36 / 255, blue: 40 / 255).opacity(0.72)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }

    // MARK: действия

    private func send(_ conv: Conversation) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let e = editing {
            haptic(.medium)
            if text == e.body { withAnimation(Springs.ios) { editing = nil }; draft = ""; return }
            if await store.editMessage(e.id, text: text) {
                let id = e.id
                withAnimation(Springs.ios) { editing = nil; highlight = id }
                draft = ""
                showChatToast("Сообщение изменено")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation { if highlight == id { highlight = nil } } }
            }
            return
        }
        let reply = replyTo
        draft = ""
        haptic(.medium)
        withAnimation(Springs.ios) { replyTo = nil }
        store.enqueue(conv.id, text: text, replyTo: reply, translate: canTranslate)
        store.saveDraft(convId, "")
    }

    private func sendVoice() async {
        let sec = recorder.liveElapsed
        guard let url = recorder.finish() else {
            store.show("Слишком коротко — держи кнопку дольше", ok: false)
            return
        }
        haptic(.medium)
        enqueue(PendingMedia(kind: .voice, url: url, name: "Голосовое.m4a", mime: "audio/mp4", seconds: sec))
    }

    private func sendNote(_ url: URL) async {
        enqueue(PendingMedia(kind: .note, url: url, name: "note.mov", mime: "video/quicktime", seconds: cam.elapsed))
    }

    /// Вложение сразу появляется в ленте заглушкой; файл не удаляется, пока не ушёл (для «Повторить»).
    private func enqueue(_ p: PendingMedia) {
        var p = p
        p.replyTo = replyTo?.id
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            pendingMedia.append(p)
            replyTo = nil
        }
        restart(p)
    }

    private func restart(_ p: PendingMedia) {
        uploads[p.id]?.cancel()
        uploads[p.id] = Task { await upload(p) }
    }

    private func setProgress(_ id: String, _ v: Double) {
        guard let i = pendingMedia.firstIndex(where: { $0.id == id }) else { return }
        // не чаще, чем заметно глазу: лента не перерисовывается на каждый килобайт
        if v >= 1 || v - pendingMedia[i].progress >= 0.01 { pendingMedia[i].progress = min(1, max(0, v)) }
    }

    /// Отправка как в Telegram: видео пережимается, файлы уходят с процентом (кольцо на заглушке),
    /// своё фото сразу кладётся в кэш — настоящее сообщение встаёт на место заглушки без мигания.
    private func upload(_ p: PendingMedia) async {
        if let i = pendingMedia.firstIndex(where: { $0.id == p.id }) {
            pendingMedia[i].failed = false
            pendingMedia[i].progress = 0
        }
        if store.fixture { return }
        // свернули приложение — iOS даёт ещё немного времени: файл догружает фоновая сессия, а сообщение успевает уйти
        let bg = BackgroundTime.begin("send-media")
        defer { bg.end() }
        struct Part { var url: URL; var name: String; var mime: String; let video: Bool; let preview: UIImage?; let edit: VideoEdit? }
        var parts: [Part] = p.album.isEmpty
            ? [Part(url: p.url, name: p.name, mime: p.mime, video: p.kind == .video || p.kind == .note, preview: p.preview, edit: p.edit)]
            : p.album.map { Part(url: $0.url, name: $0.name, mime: $0.mime, video: $0.video, preview: $0.preview, edit: $0.edit) }
        let n = Double(parts.count)
        let id = p.id
        var ok = false
        do {
            var atts: [Attachment] = []
            for k in parts.indices {
                var part = parts[k]
                var base = Double(k)
                if part.video && p.kind != .note {
                    let b0 = base
                    // исходник не удаляем: «Повторить» берёт его же (пережатое MediaPrep помнит и второй раз не жмёт)
                    if let small = await MediaPrep.video(part.url, edit: part.edit, progress: { f in setProgress(id, (b0 + f * 0.3) / n) }) {
                        part.url = small
                        part.name = (part.name as NSString).deletingPathExtension + ".mp4"
                        part.mime = "video/mp4"
                        parts[k] = part
                    }
                    base += 0.3
                }
                try Task.checkCancellation()
                let span: Double = part.video && p.kind != .note ? 0.7 : 1
                let b = base
                let att = try await API.upload(file: part.url, name: part.name, mime: part.mime) { f in
                    Task { @MainActor in setProgress(id, (b + f * span) / n) }
                }
                var thumb = part.preview
                if thumb == nil && part.video { thumb = await MediaPrep.frame(part.url, maxPixel: 480) }
                if let thumb { if part.video { ThumbCache.shared.put(att.url, thumb) } else { ImageLoader.shared.put(att.url, thumb) } }
                atts.append(att)
            }
            try Task.checkCancellation()
            ok = await store.send(convId, text: p.text, attachments: atts, round: p.kind == .note, replyTo: p.replyTo, translate: !p.text.isEmpty && canTranslate)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            store.show(friendly(error), ok: false)
        }
        uploads[id] = nil
        if ok {
            for part in parts { try? FileManager.default.removeItem(at: part.url) }
            try? FileManager.default.removeItem(at: p.url)
            MediaPrep.discard(p.url)
            for part in p.album { try? FileManager.default.removeItem(at: part.url); MediaPrep.discard(part.url) }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { pendingMedia.removeAll { $0.id == id } }
        } else if let i = pendingMedia.firstIndex(where: { $0.id == id }) {
            withAnimation { pendingMedia[i].failed = true }
        }
    }

    /// Крестик на заглушке: отменить отправку.
    private func dropPending(_ p: PendingMedia) {
        uploads[p.id]?.cancel()
        uploads[p.id] = nil
        try? FileManager.default.removeItem(at: p.url)
        MediaPrep.discard(p.url)
        for part in p.album { try? FileManager.default.removeItem(at: part.url); MediaPrep.discard(part.url) }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pendingMedia.removeAll { $0.id == p.id } }
    }

    private func tempFile(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("send-" + String(UUID().uuidString.prefix(8)) + "." + ext)
    }

    private func apply(_ intent: Intent, _ contact: Contact) async {
        guard let conv = store.conversation(convId), let m = conv.last else { return }
        let folderName = store.folder(key: intent.folderKey)?.name ?? intent.title
        var bodies: [[String: Any]] = []
        if intent.promise {
            let amount = store.dealDraft[contact.id] ?? Int(store.deals(of: contact.id).last { $0.status == "promised" }?.amount ?? 0)
            bodies.append(["type": "promise", "contactId": contact.id, "productId": NSNull(), "amount": amount, "remindAt": isoString(RemPreset.tomorrow.date)])
        } else {
            if let f = store.folder(key: intent.folderKey) {
                bodies.append(["type": "move", "contactId": contact.id, "folderId": f.id])
            }
            if intent.remind {
                let at = intent.folderKey == "thinking" ? RemPreset.twoDays.date : RemPreset.tomorrow.date
                bodies.append(["type": "remind", "contactId": contact.id, "at": isoString(at), "text": "Написать клиенту"])
            }
        }
        let ok = "Готово: «\(folderName)»" + (intent.remind ? ", напоминание стоит" : "")
        await store.perform(bodies, contactId: contact.id, ok: ok)
        store.hideHint(conv.id, lastMessageId: m.id)
    }

    /// Одно фото — как раньше; несколько (до 10) — одним сообщением-альбомом, подпись из поля ввода.
    /// Фото ужимаются и видео берутся файлами параллельно и не на главном потоке.
    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        defer { photoItems = [] }
        let picked = Array(items.prefix(10))
        let stamp = Int(Date().timeIntervalSince1970)
        let made: [PendingMedia.AlbumPart?] = await withTaskGroup(of: (Int, PendingMedia.AlbumPart?).self) { group in
            for (n, item) in picked.enumerated() {
                group.addTask {
                    let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                    if isVideo {
                        guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else { return (n, nil) }
                        let ext = movie.url.pathExtension.lowercased()
                        let preview = await MediaPrep.frame(movie.url)
                        return (n, PendingMedia.AlbumPart(url: movie.url, name: "video-\(stamp)-\(n).\(ext.isEmpty ? "mov" : ext)",
                                                          mime: ext == "mp4" ? "video/mp4" : "video/quicktime", video: true, preview: preview))
                    }
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let prepared = await MediaPrep.photo(data) else { return (n, nil) }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).jpg")
                    guard (try? prepared.jpeg.write(to: url)) != nil else { return (n, nil) }
                    return (n, PendingMedia.AlbumPart(url: url, name: "photo-\(stamp)-\(n).jpg", mime: "image/jpeg", video: false, preview: prepared.preview))
                }
            }
            var out = [PendingMedia.AlbumPart?](repeating: nil, count: picked.count)
            for await (n, part) in group { out[n] = part }
            return out
        }
        let parts = made.compactMap { $0 }
        if parts.count < picked.count { store.show("Часть файлов не удалось открыть", ok: false) }
        guard let first = parts.first else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        enqueue(PendingMedia(kind: first.video ? .video : .image, url: first.url, name: first.name, mime: first.mime, text: text,
                             preview: first.preview, album: parts.count > 1 ? parts : []))
    }

    /// Фото после «Правки» в просмотрщике — новым сообщением.
    private func sendEditedPhoto(_ img: UIImage) async {
        guard let data = img.jpegData(compressionQuality: 0.92), let prepared = await MediaPrep.photo(data) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(String(UUID().uuidString.prefix(8))).jpg")
        guard (try? prepared.jpeg.write(to: url)) != nil else { return }
        enqueue(PendingMedia(kind: .image, url: url, name: "photo-\(Int(Date().timeIntervalSince1970)).jpg", mime: "image/jpeg", preview: prepared.preview))
    }

    private func localVideoFrame(_ url: URL) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 600, height: 600)
        guard let cg = try? await gen.image(at: CMTime(seconds: 0.05, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: cg)
    }

    private func sendFile(_ url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let local = tempFile(url.pathExtension.isEmpty ? "bin" : url.pathExtension)
            try data.write(to: local)
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            draft = ""
            enqueue(PendingMedia(kind: .file, url: local, name: url.lastPathComponent, mime: mime, text: text))
        } catch {
            store.show(friendly(error), ok: false)
        }
    }

    #if DEBUG
    /// Снимки CI: `-scrollto <id>` — прокрутить ленту к сообщению (кружки, проигрывание голосового).
    private func fixtureScrollTarget() -> String? {
        guard store.fixture else { return nil }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-scrollto"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Снимки CI: ответ, запись голосового, прослушивание, просмотр фото, кружок.
    private func applyFixtureScreen() {
        guard store.fixture else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-screen"), i + 1 < args.count else { return }
        let msgs = store.messages(convId)
        switch args[i + 1] {
        case "chat-reply":
            replyTo = msgs.last { !$0.isOut }
        case "chat-new":
            // непрочитанные, ссылка, уходящее и неотправленное сообщения
            newFrom = msgs.filter { !$0.isOut }.suffix(2).first?.id
        case "chat-sending":
            store.outbox[convId] = [Outgoing(text: "Вот расписание: https://sguardo.ru и телефон +7 900 000-00-00", replyTo: nil, translate: false),
                                    Outgoing(text: "Не ушло без сети", replyTo: nil, translate: false, failed: true)]
        case "chat-up":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { unseen = 3 }
        case "chat-link":
            draft = "Вот программа курса: https://sguardo.ru/ege"
        case "chat-notemode":
            videoMode = true
            showModeTip("Видео — удерживайте. Звук — нажмите")
        case "chat-menu":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { withAnimation(Springs.ios) { menuMsg = msgs.last { !$0.isOut && !$0.body.isEmpty } } }
        case "chat-draft":
            draft = "Здравствуйте! Подтверждаю занятие на завтра"
        case "chat-sched":
            draft = "Напоминаю про занятие завтра в 10:00"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sheet = .schedule }
        case "chat-paid":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sheet = .paid }
        case "chat-scheduled":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sheet = .scheduled }
        case "chat-pin":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { pinAsk = msgs.first { $0.isOut && !$0.body.isEmpty } }
        case "chat-tr":
            inputFocused = true
            store.translating[convId] = .working
        case "chat-tr-sheet":
            sheet = .translate
        case "chat-voice":
            recorder.phase = .locked
            recorder.elapsed = 7
            recorder.levels = (0..<70).map { k in CGFloat(0.2 + 0.7 * abs(sin(Double(k) / 3))) }
        case "chat-preview":
            recorder.phase = .preview
            recorder.elapsed = 12
            recorder.playProgress = 0.4
            recorder.levels = (0..<70).map { k in CGFloat(0.15 + 0.8 * abs(sin(Double(k) / 4))) }
        case "viewer":
            let items = mediaItems(msgs)
            if !items.isEmpty { viewer = ViewerState(items: items, start: 0) }
        case "note", "note-rec":
            videoMode = true
            notePhase = .recording
            cam.elapsed = 9
        case "note-lock":
            videoMode = true
            notePhase = .locked
            cam.elapsed = 23
        case "chat-pending":
            let tmp = FileManager.default.temporaryDirectory
            pendingMedia = [
                PendingMedia(kind: .image, url: tmp.appendingPathComponent("a.jpg"), name: "a.jpg", mime: "image/jpeg", preview: fixtureImage("fixture:pending")),
                PendingMedia(kind: .voice, url: tmp.appendingPathComponent("b.m4a"), name: "b.m4a", mime: "audio/mp4", seconds: 14),
                PendingMedia(kind: .voice, url: tmp.appendingPathComponent("c.m4a"), name: "c.m4a", mime: "audio/mp4", seconds: 6, failed: true),
            ]
        case "chat-invoice":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sheet = .attach }
        case "chat-voice-rec":
            recorder.phase = .recording
            recorder.elapsed = 4
            dragX = -34
        default: break
        }
    }
    #endif
}

// MARK: - пузырь

struct Bubble: View {
    enum SendState { case sent, sending, failed }
    let message: Message
    /// чат: по нему пузырь видит, что входящее сейчас переводится
    var convId = ""
    var highlighted = false
    var canUnsend = false
    var canReact = false
    var pinned = false
    /// собеседник прочитал (две галочки); иначе — одна «отправлено»
    var read = false
    /// группа подряд идущих сообщений одной стороны: углы 18/6 и хвостик у последнего
    var isFirst = true
    var isLast = true
    /// клон в меню долгого нажатия: без реакций и жестов
    var hideReactions = false
    var interactive = true
    /// своё сообщение ещё уходит (часы) или не ушло
    var sendState: SendState = .sent
    var selectMode = false
    var selected = false
    var onReply: () -> Void = {}
    var onDelete: () -> Void = {}
    var onOpenMedia: (Int) -> Void = { _ in }
    var onQuoteTap: (String) -> Void = { _ in }
    var onReact: (String?) -> Void = { _ in }
    var onPin: () -> Void = {}
    var onLongPress: () -> Void = {}
    var onToggleSelect: () -> Void = {}
    var onOpenFile: ((Attachment) -> Void)? = nil
    @State private var previewURL: URL?
    @State private var loadingFile = false
    @State private var swipe: CGFloat = 0
    @State private var held = false
    @State private var heart = 0

    /// ширина медиа внутри пузыря (пузырь 268 минус поля 2,5)
    static let mediaWidth: CGFloat = 263

    /// «Перевод» совпадает с оригиналом (сообщение уже на русском) — не показываем.
    static func sameText(_ a: String, _ b: String) -> Bool {
        let norm: (String) -> String = { s in String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        return norm(a) == norm(b)
    }

    var body: some View {
        let out = message.isOut
        let atts: [Attachment] = message.attachments ?? []
        let bare: Bool = atts.count == 1 && atts[0].round == true && message.body.isEmpty && message.replyTo == nil
        let voiceOnly: Bool = atts.count == 1 && atts[0].kind == "audio" && message.body.isEmpty
        // только фото/видео без подписи: без пузыря, время поверх кадра
        let mediaOnly: Bool = !atts.isEmpty && message.body.isEmpty && message.replyTo == nil
            && atts.allSatisfy { ($0.kind == "image" || $0.kind == "video") && $0.round != true }
        let hasMedia: Bool = atts.contains { ($0.kind == "image" || $0.kind == "video") && $0.round != true }
        let tail: Bool = !bare && !mediaOnly && isLast
        let corners = BubbleCorners.of(out: out, first: isFirst, last: isLast, tail: tail)
        let pad: EdgeInsets = bare || mediaOnly || (atts.isEmpty && message.replyTo == nil)
            ? EdgeInsets()
            : (hasMedia ? EdgeInsets(top: 2.5, leading: 2.5, bottom: 2.5, trailing: 2.5) : EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        let reactions: [Reaction] = message.reactions ?? []
        HStack(spacing: 10) {
            if selectMode { SelectCheck(on: selected).transition(.scale(scale: 0.6).combined(with: .opacity)) }
            if out { Spacer(minLength: 60) }
            VStack(alignment: out ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    if let q = message.replyTo {
                        quote(q, out: out)
                    }
                    let visual: [Int] = atts.indices.filter { (atts[$0].kind == "image" || atts[$0].kind == "video") && atts[$0].round != true }
                    if visual.count > 1 {
                        // альбом: мозаика как в Telegram, время на последнем кадре
                        AlbumGrid(ratios: visual.map { 1 / (atts[$0].aspect ?? 1) }, width: Bubble.mediaWidth) { k, w, h in
                            Button { onOpenMedia(visual[k]) } label: {
                                MediaTile(raw: atts[visual[k]].url, video: atts[visual[k]].kind == "video", width: w, corner: 0, fixedHeight: h,
                                          thumb: atts[visual[k]].thumb)
                            }
                            .buttonStyle(PressStyle())
                        }
                        .clipShape(RoundedRectangle(cornerRadius: message.body.isEmpty ? 15.5 : 15.5, style: .continuous))
                        .overlay(alignment: .bottomTrailing) { if mediaOnly { TimeOnMedia(date: message.date, out: out, read: read) } }
                    }
                    ForEach(Array(atts.enumerated()).filter { visual.count < 2 || !visual.contains($0.offset) }, id: \.offset) { i, a in
                        attachment(a, index: i, out: out, showTime: voiceOnly, timeOnMedia: mediaOnly && i == atts.count - 1, corner: mediaOnly ? 18 : 15.5)
                    }
                    if !message.body.isEmpty || atts.isEmpty {
                        textBlock(out: out, inMedia: hasMedia)
                            .frame(maxWidth: hasMedia ? Bubble.mediaWidth : nil, alignment: .leading)
                        if let link = ChatLinks.first(message.body) {
                            LinkPreviewCard(url: link, out: out).padding(.horizontal, atts.isEmpty && message.replyTo == nil ? 6 : 0).padding(.bottom, 6)
                        }
                    } else if !bare && !voiceOnly && !mediaOnly {
                        // кружок и голосовое показывают время сами (капсула у круга / строка под волной)
                        HStack { Spacer(); time(out: out) }.padding(.horizontal, 8).padding(.bottom, 2)
                    }
                }
                .padding(pad)
                .background { if !bare && !mediaOnly { BubbleBackground(out: out, corners: corners, tail: tail, highlighted: highlighted) } }
                .overlay {
                    if (bare || mediaOnly) && highlighted {
                        RoundedRectangle(cornerRadius: bare ? 100 : 18, style: .continuous).stroke(Pal.acc, lineWidth: 2)
                            .shadow(color: Pal.acc.opacity(0.3), radius: 12, y: 4)
                    }
                }
                .overlay(alignment: .top) { if heart > 0 { HeartBurst(key: heart).offset(y: -8) } }
                // пока держат палец, пузырь чуть поджимается — видно, что сейчас откроется меню
                .scaleEffect(held ? 0.96 : 1, anchor: out ? .trailing : .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard interactive, !selectMode, canReact else { return }
                    // двойное нажатие ставит сердечко, повторное снимает
                    if reactions.contains(where: { $0.mine && $0.emoji == "❤️" }) { heart = 0; onReact(nil) } else { heart += 1; onReact("❤️") }
                }
                .onLongPressGesture(minimumDuration: 0.36, maximumDistance: 9) {
                    guard interactive, !selectMode else { return }
                    haptic(.medium)
                    held = false
                    onLongPress()
                } onPressingChanged: { p in
                    guard interactive, !selectMode else { return }
                    withAnimation(p ? .easeOut(duration: 0.3).delay(0.08) : .spring(response: 0.3, dampingFraction: 0.65)) { held = p }
                }
                if !hideReactions && !reactions.isEmpty {
                    ReactionPills(reactions: reactions, out: out) { r in
                        guard interactive, canReact else { return }
                        onReact(r.mine ? nil : r.emoji)
                    }
                }
            }
            if !out { Spacer(minLength: 60) }
        }
        .overlay {
            if selectMode {
                Color.clear.contentShape(Rectangle()).onTapGesture { haptic(); onToggleSelect() }
            }
        }
        .overlay(alignment: .trailing) {
            if swipe < -8 {
                Image(icon: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(swipe < -50 ? Pal.onAcc : Pal.acc)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(swipe < -50 ? Pal.acc : CPal.accentSoft))
                    .scaleEffect(0.25 + 0.89 * min(1, -swipe / 62))
                    .offset(x: 46)
                    .opacity(Double(min(1, -swipe / 56)))
            }
        }
        .offset(x: swipe)
        .replySwipe(enabled: interactive && !selectMode, offset: $swipe, onReply: onReply)
        .animation(Springs.ios, value: selectMode)
        .quickLookPreview($previewURL)
    }

    /// Реакции под пузырём, как в Telegram: наша подсвечена, нажатие снимает.
    @ViewBuilder private func reactionsRow(out: Bool) -> some View {
        let rx: [Reaction] = message.reactions ?? []
        if !rx.isEmpty {
            HStack(spacing: 4) {
                ForEach(Array(rx.enumerated()), id: \.offset) { _, r in
                    Button { if r.mine { onReact(nil) } } label: {
                        Text(r.emoji).font(.system(size: 14))
                            .padding(.horizontal, 7).frame(height: 24)
                            .background(Capsule().fill(r.mine ? Pal.acc.opacity(0.22) : Pal.bubIn))
                            .overlay(Capsule().stroke(Pal.line, lineWidth: 0.5))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .offset(x: out ? -6 : 6, y: 16)
            .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder private func menu(_ atts: [Attachment]) -> some View {
        if canReact {
            let mine: String? = (message.reactions ?? []).first { $0.mine }?.emoji
            ControlGroup {
                ForEach(["👍", "❤️", "🔥", "🙏"], id: \.self) { e in
                    Button { onReact(mine == e ? nil : e) } label: { Text(e) }
                }
            }
            .controlGroupStyle(.compactMenu)
            Menu {
                ForEach(["😂", "👌", "🤝", "😢", "🎉", "👏"], id: \.self) { e in
                    Button { onReact(mine == e ? nil : e) } label: { Text(e) }
                }
                if mine != nil { Button(role: .destructive) { onReact(nil) } label: { Label("Убрать реакцию", icon: "xmark") } }
            } label: { Label("Ещё реакции", icon: "face.smiling") }
        }
        Button { onReply() } label: { Label("Ответить", icon: "arrowshape.turn.up.left") }
        Button { onPin() } label: { Label(pinned ? "Открепить" : "Закрепить", icon: pinned ? "pin.slash" : "pin") }
        if !message.body.isEmpty {
            Button { UIPasteboard.general.string = message.body } label: { Label("Скопировать", icon: "doc.on.doc") }
        }
        if let i = atts.firstIndex(where: { $0.kind == "image" || $0.kind == "video" }) {
            Button { onOpenMedia(i) } label: { Label("Открыть", icon: "arrow.up.left.and.arrow.down.right") }
        }
        if canUnsend {
            Button(role: .destructive) { onDelete() } label: { Label("Удалить у всех", icon: "trash") }
        }
    }

    private func quote(_ q: ReplyRef, out: Bool) -> some View {
        Button { onQuoteTap(q.id) } label: {
            HStack(spacing: 8) {
                Rectangle().fill(Pal.acc).frame(width: 2.5).clipShape(Capsule())
                VStack(alignment: .leading, spacing: 1) {
                    Text(q.dir == "out" ? "Вы" : "Клиент").font(Typo.chat(12, .semibold))
                        .foregroundStyle(Pal.acc)
                    Text(q.text).font(Typo.chat(12.5)).lineLimit(1)
                        .foregroundStyle((out ? CPal.bubOutText : CPal.bubInText).opacity(0.78))
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 4.5)
            .frame(maxWidth: 260, alignment: .leading)
            .background(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 8, topTrailingRadius: 8, style: .continuous).fill(CPal.accentSoft))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func bubbleShape(out: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: out ? 20 : 6, bottomTrailingRadius: out ? 6 : 20, topTrailingRadius: 20, style: .continuous)
        shape.fill(out ? Pal.bubOut : Pal.bubIn)
    }

    private func time(out: Bool) -> some View {
        HStack(spacing: 2.5) {
            Text(Fmt.hm(message.date)).font(Typo.chat(11)).monospacedDigit()
            if out {
                switch sendState {
                case .sent: ReadTicks(read: read, size: 10).foregroundStyle(Pal.acc)
                case .sending: Image(icon: "clock").font(.system(size: 9.5, weight: .medium)).accessibilityLabel("Отправляется")
                case .failed: Image(icon: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(Pal.danger).accessibilityLabel("Не отправлено")
                }
            }
        }
        .foregroundStyle(out ? CPal.bubOutMeta : CPal.bubInMeta)
    }

    /// Текст слева, время в правом нижнем углу. Перевод — см. `BubbleText`.
    static func hasTranslation(_ m: Message) -> Bool {
        guard let t = m.translation?.text, !t.isEmpty else { return false }
        return !sameText(t, m.body)
    }

    private func textBlock(out: Bool, inMedia: Bool = false) -> some View {
        TrailingTimeLayout(footer: Bubble.hasTranslation(message) ? (out ? 168 : 98) : 0) {
            BubbleText(message: message, convId: convId, compact: !interactive)
            time(out: out)
        }
        .padding(.horizontal, inMedia ? 8 : 11)
        .padding(.top, inMedia ? 7 : 7.5)
        .padding(.bottom, inMedia ? 5.5 : 6.5)
    }

    @ViewBuilder private func attachment(_ a: Attachment, index: Int, out: Bool, showTime: Bool = false, timeOnMedia: Bool = false, corner: CGFloat = 16) -> some View {
        let url = API.media(a.url)
        switch a.kind {
        case "image", "video" where a.round != true:
            Button { onOpenMedia(index) } label: {
                MediaTile(raw: a.url, video: a.kind == "video", width: Bubble.mediaWidth, corner: corner, aspect: a.aspect, thumb: a.thumb, autoplay: a.kind == "video")
                    .overlay(alignment: .bottomTrailing) { if timeOnMedia { TimeOnMedia(date: message.date, out: out, read: read) } }
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(a.kind == "video" ? "Видео, смотреть" : "Фото, открыть")
        case "audio":
            AudioBubble(url: url, raw: a.url, out: out, message: message, showTime: showTime, mime: a.mime)
        case "video" where a.round == true:
            RoundNoteBubble(raw: a.url, out: out, message: message, onOpen: { onOpenMedia(index) })
        case "video":
            Button { onOpenMedia(index) } label: {
                ZStack {
                    if a.round == true {
                        LinearGradient(colors: [Pal.sky.opacity(0.45), Color(hex: 0xFFB8D6).opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Circle().stroke(Pal.fg.opacity(0.35), lineWidth: 1)
                    } else {
                        placeholder("video")
                    }
                    Image(icon: "play.fill").font(.system(size: 24)).foregroundStyle(Pal.fg)
                        .frame(width: 54, height: 54).background(Circle().fill(Color.black.opacity(0.35)))
                }
                .frame(width: a.round == true ? 190 : 230, height: a.round == true ? 190 : 150)
                .clipShape(a.round == true ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(a.round == true ? "Кружок, смотреть" : "Видео, смотреть")
        default:
            let ext: String = {
                let e = ((a.name ?? "") as NSString).pathExtension.uppercased()
                if !e.isEmpty { return e }
                if a.mime == "application/pdf" { return "PDF" }
                return "ФАЙЛ"
            }()
            Button {
                // PDF открывается внутри приложения, остальное — быстрым просмотром
                if ext == "PDF", let onOpenFile { onOpenFile(a) }
                else if let url { Task { await openFile(url, a) } }
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pal.acc)
                        if loadingFile { ProgressView().tint(Pal.onAcc) } else {
                            VStack(spacing: 1) {
                                Image(icon: "doc.text.fill").font(.system(size: 15))
                                Text(ext).font(Typo.chat(8.5, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .foregroundStyle(Pal.onAcc)
                        }
                    }
                    .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name ?? "Файл").font(Typo.chat(14.5, .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                            .foregroundStyle(out ? CPal.bubOutText : CPal.bubInText)
                        Text(ext == "PDF" ? "PDF · открыть" : "\(ext) · открыть").font(Typo.chat(12))
                            .foregroundStyle(out ? CPal.bubOutMeta : CPal.bubInMeta)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 7)
                .frame(width: 250, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }

    private func placeholder(_ icon: String) -> some View {
        ZStack {
            LinearGradient(colors: [Pal.sky.opacity(0.35), Color(hex: 0xFFB8D6).opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(icon: icon).font(.system(size: 26)).foregroundStyle(Pal.fg)
        }
    }

    /// Файл — во временную папку с правильным расширением (без него Quick Look показывает пустой экран).
    private func openFile(_ url: URL, _ a: Attachment) async {
        loadingFile = true
        defer { loadingFile = false }
        do {
            let data = try await API.download(url)
            var name = (a.name ?? "file").replacingOccurrences(of: "/", with: "_")
            if (name as NSString).pathExtension.isEmpty, let mime = a.mime, let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
                name += "." + ext
            }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(6)) + "-" + name)
            try data.write(to: dest)
            previewURL = dest
        } catch {}
    }
}

struct URLBox: Identifiable { let url: URL; var id: String { url.absoluteString } }

/// Названия языков для подписи перевода: «на испанский», «на турецкий».
enum LangName {
    static let acc: [String: String] = [
        "en": "английский", "es": "испанский", "tr": "турецкий", "de": "немецкий", "fr": "французский", "it": "итальянский",
        "pt": "португальский", "pl": "польский", "uk": "украинский", "ar": "арабский", "zh": "китайский", "ja": "японский",
        "ko": "корейский", "nl": "нидерландский", "ka": "грузинский", "az": "азербайджанский", "kk": "казахский", "uz": "узбекский",
        "he": "иврит", "fa": "персидский", "hi": "хинди", "id": "индонезийский", "vi": "вьетнамский", "th": "тайский", "el": "греческий",
        "cs": "чешский", "ro": "румынский", "hu": "венгерский", "sv": "шведский", "fi": "финский", "da": "датский", "no": "норвежский",
    ]
    static func acc(_ code: String) -> String { acc[String(code.lowercased().prefix(2))] ?? "язык клиента" }
}


extension LangName {
    /// «Уйдёт на турецком»
    static func prepIn(_ code: String) -> String { acc[String(code.lowercased().prefix(2))] == nil ? "языке клиента" : prep(code) }
    /// «на турецком»
    static func prep(_ code: String) -> String {
        let a = acc(code)
        if a.hasSuffix("ий") { return String(a.dropLast(2)) + "ом" }
        return a
    }
}

/// Подсказка один раз: пишите по-русски — переведём.
struct ChatTranslateHint: View {
    let langName: String
    let done: () -> Void
    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea().onTapGesture(perform: done)
            VStack(spacing: 10) {
                EyeView(size: 130)
                Text("Пишите по-русски").font(Typo.display(24)).foregroundStyle(Pal.fg)
                Text("Сообщения клиента вы видите сразу на русском. Ваш ответ уйдёт на \(langName).")
                    .font(Typo.body(16)).foregroundStyle(Pal.fg2).lineSpacing(3).multilineTextAlignment(.center)
                Button(action: done) {
                    Text("Понятно").font(Typo.body(17, .semibold)).frame(maxWidth: .infinity).frame(height: 52).primaryFill()
                }
                .buttonStyle(PressStyle())
                .padding(.top, 10)
            }
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Pal.card))
            .padding(.horizontal, 28)
        }
        .transition(.opacity)
    }
}

/// Лист «Перевод переписки»: что происходит и переключатель перевода исходящих.
struct TranslateSheet: View {
    @Environment(Store.self) private var store
    let lang: String

    var body: some View {
        SheetBox(title: "Перевод переписки", subtitle: "Клиент пишет на \(LangName.prep(lang))") {
            Text("Входящие переводим на русский автоматически. Оригинал открывается под сообщением. Вы пишете по-русски, а клиенту уходит на \(LangName.acc(lang)).")
                .font(Typo.body(14)).foregroundStyle(Pal.fg2).lineSpacing(3)
                .padding(.horizontal, 8).padding(.bottom, 6)
            SheetOption(icon: "globe", title: "Переводить мои ответы", subtitle: store.translateOut ? "уйдёт на \(LangName.acc(lang))" : "уйдёт как написано", action: {
                withAnimation(.spring(response: 0.3)) { store.translateOut.toggle() }
            }) {
                GlassSwitch(isOn: Binding(get: { store.translateOut }, set: { store.translateOut = $0 }))
            }
        }
    }
}

/// Высота нижней панели чата (поле ввода + ответ/подсказка).
private struct ChatBottomHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Пересчитывает содержимое, только когда поменялся ключ.
struct Isolated<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content
    static func == (a: Isolated, b: Isolated) -> Bool { a.key == b.key }
    var body: some View { content() }
}
