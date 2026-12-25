import Foundation
import Observation
import SwiftUI
import UserNotifications
import LocalAuthentication

enum Phase { case launching, login, ready }
/// Вкладки по решению владелицы: Сводка, Чаты, Расписание, Оплаты, Ещё (не больше пяти по HIG). `profile` — «Ещё».
enum Tab: String, CaseIterable { case summary, chats, schedule, payments, profile }

enum Route: Hashable {
    case chat(String)          // id переписки
    case client(String)        // id клиента
    case folders
    case partners
    case partnerLead(Int, Int)
    case archive
    case schedule
    case lists
    case staff
    case clients
    case billing
    case appearance
    case notifications
    case privacy
    case templates
    case devices
    case channels
}

enum ThemeMode: String { case system, light, dark }

struct TypingInfo: Equatable {
    let at: Date
    let kind: String
}

struct SubjectItem: Codable, Hashable {
    var name: String
    var color: String
}

struct Toast: Equatable {
    let id = UUID()
    let text: String
    let ok: Bool
    /// «Отменить» сразу после действия (не показывается под экраном блокировки)
    var undo: (() -> Void)? = nil
    var action = "Отменить"

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

/// Всё состояние приложения. Данные — с сервера (/api/state), действия — через /api/actions и /api/messages/send,
/// живые обновления — SSE /api/events. Локально храним только то, чего в вебе нет: закреплённые чаты, черновики, обои.
@MainActor
@Observable
final class Store {
    var phase: Phase = .launching
    var user: User?
    var state: AppState = .empty
    var account: AccountInfo?
    var toast: Toast?
    var loading = false
    var lastError: String?
    /// действие не дошло до сервера: ждём, повторить ли (плашка «Не сохранилось, нет связи»)
    var retryAsk = false
    @ObservationIgnored private var retryWaiters: [CheckedContinuation<Bool, Never>] = []
    /// действие идёт дольше секунды: показываем «Сохраняю…»
    var saving = false
    @ObservationIgnored private var savingNow = 0
    @ObservationIgnored private var savingTask: Task<Void, Never>?
    /// оплаты, записанные повтором: ещё пару минут следим, не дошёл ли и первый запрос
    @ObservationIgnored private var payWatch: [(mark: ActionMark, first: Bool, until: Date)] = []
    /// связь через прокси (Relay)
    var relayOn = Relay.on
    var tab: Tab = .chats
    var chatsPath: [Route] = []
    var schedulePath: [Route] = []
    var paymentsPath: [Route] = []
    var summaryPath: [Route] = []
    var profilePath: [Route] = []
    var fullHistory: [String: [Message]] = [:]
    var locked = false
    // данные новых функций кабинета
    var typing: [String: TypingInfo] = [:]
    var presence: [String: Presence] = [:]
    /// сообщения, у которых реакция сейчас уходит на сервер (двойной вызов Telegram отвечает MESSAGE_NOT_MODIFIED)
    var reacting = Set<String>()
    /// согласие на отправку текста и голосовых в ИИ-сервисы: nil — ещё не спрашивали
    var aiConsent: Bool? = UserDefaults.standard.object(forKey: "aiConsent") as? Bool
    var aiAsking = false
    @ObservationIgnored var aiContinuation: CheckedContinuation<Bool, Never>?
    var serverDrafts: [String: String] = [:]
    var scheduled: [String: [ScheduledMessage]] = [:]
    var lessons: [Lesson] = []
    var lessonsWeek: Date = Store.monday(of: Date())
    var lessonsError: String?
    var findings: [PaymentFinding] = []
    var suggestions: [LinkSuggestion] = []
    var aiProfiles: [String: AIProfile] = [:]
    var linkPreviews: [String: LinkPreview] = [:]
    var bookNames: [String: String] = [:]
    var bookAccess: Bool? = nil
    var pushToken: String? = UserDefaults.standard.string(forKey: "pushToken")
    var theme: ThemeMode = ThemeMode(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system
    var contactsOn: Bool = UserDefaults.standard.object(forKey: "contactsOn") as? Bool ?? true
    var subjects: [SubjectItem] = Store.loadSubjects()
    var lessonSubject: [String: String] = UserDefaults.standard.dictionary(forKey: "lessonSubject") as? [String: String] ?? [:]
    var extraClasses: [String] = UserDefaults.standard.stringArray(forKey: "extraClasses") ?? []
    /// фильтр чатов и клиентов по классу или группе: "all", "class:9", "group:9 класс"
    var collectionFilter = "all"
    /// идёт системная проверка Face ID (включение/выключение в настройках): её окно переводит сцену в .inactive
    var authenticating = false
    /// за время проверки приложение уходило в фон — замок после неё не снимаем
    var wentBackground = false
    var fixture = false
    /// переводить исходящие на язык клиента при отправке (как в веб-кабинете); сервер переводит, только если язык клиента ≠ языку менеджера
    var translateOut: Bool = UserDefaults.standard.object(forKey: "translateOut") as? Bool ?? true {
        didSet { UserDefaults.standard.set(translateOut, forKey: "translateOut") }
    }
    var translateOn: Bool { state.workspace?.translate ?? true }

    // локальные настройки
    var wall: Wall = Wall(rawValue: UserDefaults.standard.string(forKey: "wall") ?? "") ?? .eye
    /// «Функции для репетиторов» в «Ещё»: nil — не выбирали (тогда включены у тех, у кого есть классы)
    var tutorPref: Bool? = UserDefaults.standard.object(forKey: "tutor") as? Bool
    /// закреплённые чаты — с сервера (conversation.meta.pinned), видны на всех устройствах
    var pinned: Set<String> { Set(state.conversations.filter { $0.isPinned }.map(\.id)) }
    var hintOff: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hintOff") ?? [])
    var extraLabels: [String] = UserDefaults.standard.stringArray(forKey: "labels") ?? []
    var drafts: [String: String] = [:]
    /// Введённые суммы: переживают перезапуск, пока оплата не записана.
    var dealDraft: [String: Int] = UserDefaults.standard.dictionary(forKey: "dealDraft") as? [String: Int] ?? [:] {
        didSet { if !fixture { UserDefaults.standard.set(dealDraft, forKey: "dealDraft") } }
    }
    var pushOn: Bool = UserDefaults.standard.object(forKey: "push") as? Bool ?? false
    var quietOn: Bool = UserDefaults.standard.object(forKey: "quiet") as? Bool ?? true
    var faceOn: Bool = UserDefaults.standard.object(forKey: "face") as? Bool ?? false

    // выбор чатов (групповые действия) и фильтр по папке
    var chatFolder: String = "all"
    var chatSelecting = false
    var chatSelected: Set<String> = []
    var chatBatchFolderSheet = false
    @ObservationIgnored private var pendingRead: Set<String> = []
    @ObservationIgnored private var readTask: Task<Void, Never>?

    /// отправляемые тексты по чатам
    var outbox: [String: [Outgoing]] = [:]
    @ObservationIgnored var sendingNow = Set<String>()
    /// перевод входящих по чатам
    var translating: [String: TranslatePhase] = [:]
    @ObservationIgnored var translateBusy = Set<String>()
    @ObservationIgnored var translateAgain = Set<String>()
    @ObservationIgnored private var mergeCache: [String: (recent: [Message], full: [Message], merged: [Message])] = [:]
    /// номер запроса за состоянием: ответ, который начали раньше уже показанного, не откатывает экран назад
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var appliedTicket = 0
    @ObservationIgnored var deltaIds = Set<String>()
    @ObservationIgnored var deltaTask: Task<Void, Never>?
    /// растёт при смене аккаунта: ответы прошлого кабинета выбрасываются
    @ObservationIgnored var epoch = 0

    @ObservationIgnored var etag: String?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// последняя строка из /api/events (включая ping раз в 20 с) — по ней сторож переподключает поток
    @ObservationIgnored var lastEventAt = Date.distantPast
    /// последняя дельта: следующий за ней «changed» не перечитывает весь кабинет второй раз
    @ObservationIgnored var lastDeltaAt = Date.distantPast
    /// Пришла дельта — следующий «changed» её пара, его пропускаем. Одиночный «changed» (новый клиент, папки…) — перечитываем всё.
    @ObservationIgnored var deltaPending = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var reloadPending = false

    // MARK: - удобные выборки

    var folders: [Folder] { state.folders }
    func folder(_ id: String?) -> Folder? { state.folders.first { $0.id == id } }
    func folder(key: String) -> Folder? { state.folders.first { $0.key == key } }
    func contact(_ id: String) -> Contact? { state.contacts.first { $0.id == id } }
    func contact(_ id: String?) -> Contact? { id.flatMap { i in state.contacts.first { $0.id == i } } }
    func conversation(_ id: String) -> Conversation? { state.conversations.first { $0.id == id } }
    func conversations(of contactId: String) -> [Conversation] { state.conversations.filter { $0.contactId == contactId } }
    func mainConversation(of contactId: String) -> Conversation? {
        conversations(of: contactId).max { ($0.last?.date ?? .distantPast) < ($1.last?.date ?? .distantPast) }
    }
    func reminder(for contactId: String) -> Reminder? {
        state.reminders.filter { $0.contactId == contactId && !$0.done }.min { $0.date < $1.date }
    }
    func deals(of contactId: String) -> [Deal] { state.deals.filter { $0.contactId == contactId } }
    var totalUnread: Int { state.conversations.reduce(0) { $0 + ($1.isArchived || $1.isMuted ? 0 : $1.unread) } }
    var openReminders: [Reminder] { state.reminders.filter { !$0.done } }

    /// Все метки: из клиентов кабинета + созданные в приложении.
    var labels: [String] {
        var seen = Set<String>(), out: [String] = []
        for t in state.contacts.flatMap({ $0.tags ?? [] }) + extraLabels where !seen.contains(t) {
            seen.insert(t); out.append(t)
        }
        return out
    }

    /// Вся переписка чата. Для недавних сообщений главный — свежий ответ сервера: раньше побеждала копия истории,
    /// снятая при открытии, и перевод, правка или реакция не появлялись до перезапуска приложения.
    func messages(_ convId: String) -> [Message] {
        let recent = conversation(convId)?.messages ?? []
        guard let full = fullHistory[convId] else { return recent }
        if let c = mergeCache[convId], c.recent == recent, c.full == full { return c.merged }
        let fresh = Dictionary(recent.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let from = recent.first?.at
        var merged: [Message] = []
        merged.reserveCapacity(full.count + recent.count)
        var ids = Set<String>()
        for m in full {
            if let f = fresh[m.id] { merged.append(f); ids.insert(m.id) }
            // в свежем окне его больше нет — сообщение удалили
            else if let from, m.at > from { continue }
            else { merged.append(m); ids.insert(m.id) }
        }
        for m in recent where !ids.contains(m.id) { merged.append(m) }
        merged.sort { $0.at < $1.at }
        mergeCache[convId] = (recent, full, merged)
        return merged
    }

    // MARK: - запуск

    func bootstrap() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-fixture") {
            fixture = true
            Fixture.apply(self)
            if ProcessInfo.processInfo.arguments.contains("-acttest") { await ActTest.run(self) }
            return
        }
        #endif
        if faceOn { lock() }
        do {
            let me = try await API.get(MeResponse.self, "/api/auth/me/")
            user = me.user
            await firstLoad()
            guard user != nil else { return }
            phase = .ready
            startLive()
            afterLogin()
        } catch let e as APIError where e.status == 401 {
            phase = .login
        } catch {
            // нет сети: если cookie есть — пускаем в кабинет и пробуем позже
            if !API.cookies.isEmpty {
                phase = .ready
                lastError = friendly(error)
                startLive()
            } else {
                phase = .login
            }
        }
    }

    func didLogin() async {
        do {
            let me = try await API.get(MeResponse.self, "/api/auth/me/")
            user = me.user
        } catch {}
        etag = nil
        await firstLoad()
        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { phase = .ready }
        startLive()
        afterLogin()
    }

    func logout() async {
        stopLive()
        if !fixture {
            if let t = pushToken { _ = try? await API.send("DELETE", "/api/push/device/", json: ["token": t]) }
            _ = try? await API.send("POST", "/api/auth/logout/")
        }
        resetAll()
        withAnimation { phase = .login }
    }

    /// Полный сброс: следующий аккаунт на этом телефоне не увидит ничего от прошлого.
    func resetAll() {
        API.clearCookies()
        URLCache.shared.removeAllCachedResponses()
        ImageLoader.shared.clear()
        API.session.configuration.urlCache?.removeAllCachedResponses()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        let tmp = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        let d = UserDefaults.standard
        for k in ["pinned", "hintOff", "labels", "lastEmail", "push", "quiet", "face", "lessonSubject", "extraClasses", "dealDraft"] { d.removeObject(forKey: k) }
        user = nil
        answerRetry(false)
        payWatch = []
        state = .empty
        account = nil
        fullHistory = [:]
        epoch += 1
        mergeCache = [:]; outbox = [:]; sendingNow = []; translating = [:]; translateBusy = []; translateAgain = []
        deltaTask?.cancel(); deltaTask = nil; deltaIds = []
        appliedTicket = nextTicket()
        typing = [:]; presence = [:]; serverDrafts = [:]; scheduled = [:]; lessons = []; findings = []; suggestions = []
        aiProfiles = [:]; linkPreviews = [:]; lessonSubject = [:]; extraClasses = []; collectionFilter = "all"
        drafts = [:]
        dealDraft = [:]
        hintOff = []
        extraLabels = []
        pushOn = false
        quietOn = true
        faceOn = false
        locked = false
        lastError = nil
        etag = nil
        chatsPath = []; schedulePath = []; paymentsPath = []; summaryPath = []; profilePath = []
        if !fixture { PayBook.shared.reset() }
        tab = .chats
        readTask?.cancel(); readTask = nil; pendingRead = []
        chatFolder = "all"; chatSelecting = false; chatSelected = []; chatBatchFolderSheet = false
        toastTask?.cancel()
        toast = nil
    }

    // MARK: - данные

    func loadState(force: Bool = false) async {
        if fixture { return }
        if loading && !force { reloadPending = true; return }
        loading = true
        defer { loading = false }
        let my = nextTicket(), era = epoch
        do {
            var headers: [String: String] = [:]
            if !force, let etag { headers["If-None-Match"] = etag }
            var req = URLRequest(url: API.url("/api/state/"))
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (data, resp) = try await API.session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return }
            guard era == epoch else { return }
            if http.statusCode == 304 { lastError = nil; rerunIfPending(); return }
            if http.statusCode == 401 { await logout(); return }
            if http.statusCode >= 400 { throw APIError(status: http.statusCode, message: API.errorText(data, status: http.statusCode)) }
            let r = try await API.decodeOff(StateResponse.self, data)
            guard era == epoch else { return }
            // пока качали, экран обновил более новый ответ — этот пропускаем, свежее заберём следующим запросом
            if apply(r.state, ticket: my) { etag = http.value(forHTTPHeaderField: "Etag") } else { reloadPending = true }
            if let u = r.user { user = u }
            lastError = nil
            if PayBook.shared.server == nil { Task { await PayBook.shared.sync(self) } }
        } catch {
            // снято при переключении прокси: рядом уже идёт новый запрос
            if !Relay.isCancel(error) { lastError = friendly(error) }
        }
        rerunIfPending()
    }

    private func rerunIfPending() {
        guard reloadPending else { return }
        reloadPending = false
        Task { await loadState() }
    }

    func nextTicket() -> Int { ticket += 1; return ticket }

    /// Мгновенная правка на экране: запросы, начатые до неё, уже не вернут старое.
    func markLocalChange() { appliedTicket = nextTicket() }

    /// Показать состояние с сервера. false — ответ устарел. Не изменилось — экран не перерисовываем.
    @discardableResult
    func apply(_ s: AppState, ticket my: Int? = nil, animated: Bool = true) -> Bool {
        if let my {
            if my < appliedTicket { return false }
            appliedTicket = my
        }
        var s = s
        // отложенное «прочитано» (ждёт конца тоста) не должно откатываться свежим состоянием с сервера
        if !pendingRead.isEmpty {
            for i in s.conversations.indices where pendingRead.contains(s.conversations[i].id) { s.conversations[i].unread = 0 }
        }
        checkDoublePay(s)
        if s == state { return true }
        if animated { withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { state = s } }
        else { state = s }
        scheduleReminderNotifications()
        return true
    }

    func loadAccount() async {
        if fixture { return }
        account = try? await API.get(AccountInfo.self, "/api/account/")
    }

    func loadHistory(_ convId: String) async {
        guard !fixture, let c = conversation(convId), (c.older ?? 0) > 0 else { return }
        // копия есть и стыкуется со свежими сообщениями — хватит её; если между ними дыра, берём заново
        if let full = fullHistory[convId] {
            let ids = Set(full.map(\.id))
            if c.messages.contains(where: { ids.contains($0.id) }) { return }
        }
        if let r = try? await API.get(HistoryResponse.self, "/api/history/", query: [URLQueryItem(name: "c", value: convId)]) {
            fullHistory[convId] = r.messages
        }
    }

    /// Действие кабинета (/api/actions): сервер возвращает новое состояние целиком.
    @discardableResult
    func act(_ body: [String: Any], ok: String? = nil) async -> Bool {
        if fixture { if let ok { show(ok) }; return true }
        let era = epoch
        let type = body["type"] as? String ?? ""
        // «прочитано» уходит само, без нажатия: из-за него не спрашиваем
        let asks = type != "read"
        let mark = ActionMark(body, state)
        let firstPay = !state.deals.contains { $0.contactId == body["contactId"] as? String && $0.status == "paid" }
        if asks { savingStarted() }
        defer { if asks { savingEnded() } }
        var my = nextTicket()
        do {
            let done = try await resend(mark, send: { again in
                my = self.nextTicket()
                let via = again ? API.makeSession() : nil
                defer { via?.finishTasksAndInvalidate() }
                return try await self.fetchState("/api/actions/", json: body, timeout: ActionMark.slow.contains(type) ? nil : 10, via: via)
            }, fresh: {
                my = self.nextTicket()
                let via = API.makeSession()
                defer { via.finishTasksAndInvalidate() }
                let (data, _) = try await API.send("GET", "/api/state/", timeout: 15, via: via)
                return try await API.decodeOff(StateResponse.self, data).state
            }, ask: { error in
                guard era == self.epoch else { return false }
                if !asks { self.show(friendly(error), ok: false); return false }
                // запрос сняло переключение прокси: повторяем сами
                if Relay.isCancel(error) { return true }
                return await self.askRetry()
            })
            guard era == epoch, let done else { return false }
            if done.again, type == "pay" { payWatch.append((mark, firstPay, Date().addingTimeInterval(180))) }
            apply(done.state, ticket: my)
            etag = nil
            if let ok { show(ok) }
            return true
        } catch {
            guard era == epoch, !Relay.isCancel(error) else { return false }
            show(friendly(error), ok: false)
            return false
        }
    }

    /// Нажатие не дошло: держим его, пока человек не выберет «Повторить», «Включить прокси» или не закроет плашку.
    private func askRetry() async -> Bool {
        toastTask?.cancel()
        toast = nil
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        return await withCheckedContinuation { c in
            retryWaiters.append(c)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { retryAsk = true }
        }
    }

    /// Ответ на плашку: повторить всё, что не дошло, или отказаться.
    func answerRetry(_ go: Bool) {
        let w = retryWaiters
        retryWaiters = []
        if retryAsk { withAnimation(.easeOut(duration: 0.2)) { retryAsk = false } }
        // повтор виден сразу, без паузы в секунду
        if go, !w.isEmpty { withAnimation { saving = true } }
        w.forEach { $0.resume(returning: go) }
    }

    /// «Включить прокси» (или выключить, если не помог) и повторить.
    func retryWithRelay() { setRelay(!relayOn) }

    private func savingStarted() {
        savingNow += 1
        guard savingNow == 1 else { return }
        savingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled, self.savingNow > 0 else { return }
            withAnimation { self.saving = true }
        }
    }

    private func savingEnded() {
        savingNow -= 1
        guard savingNow <= 0 else { return }
        savingNow = 0
        savingTask?.cancel()
        if saving { withAnimation { saving = false } }
    }

    /// Первый запрос может дойти уже после повтора. Тогда оплат две: говорим об этом и даём убрать лишнюю.
    private func checkDoublePay(_ s: AppState) {
        payWatch.removeAll { $0.until < Date() }
        guard let i = payWatch.firstIndex(where: { $0.mark.paid(in: s).count > 1 }) else { return }
        let w = payWatch.remove(at: i)
        guard let extra = w.mark.paid(in: s).last else { return }
        Task { [weak self] in
            guard let self else { return }
            self.show("Оплата записалась дважды", ok: false, undo: { [weak self] in
                Task { @MainActor in
                    guard let self, await self.act(["type": "removeDeal", "id": extra.id]) else { return }
                    if w.first, let paid = self.folder(key: "paid") { await self.act(["type": "move", "contactId": extra.contactId, "folderId": paid.id]) }
                    self.show("Лишняя оплата убрана")
                }
            }, title: "Убрать")
        }
    }

    /// Запрос, который возвращает весь кабинет: разбор ответа не на главном потоке.
    func fetchState(_ path: String, json: [String: Any], timeout: TimeInterval? = nil, via: URLSession? = nil) async throws -> AppState {
        let (data, _) = try await API.send("POST", path, json: json, timeout: timeout, via: via)
        return try await API.decodeOff(ActionResponse.self, data).state
    }

    func send(_ convId: String, text: String, attachments: [Attachment] = [], round: Bool = false, replyTo: String? = nil, translate: Bool = false) async -> Bool {
        if fixture { show("Отправлено"); return true }
        do {
            try await deliver(convId, text: text, attachments: attachments, round: round, replyTo: replyTo, translate: translate) { _ in }
            return true
        } catch {
            show(friendly(error), ok: false)
            return false
        }
    }

    /// Сама отправка. `done` выполняется в тот же миг, что и показ нового состояния: заглушка сменяется настоящим сообщением без мигания.
    private func deliver(_ convId: String, text: String, attachments: [Attachment] = [], round: Bool = false, replyTo: String?, translate: Bool,
                         quiet: Bool = false, done: (AppState) -> Void) async throws {
        var json: [String: Any] = ["conversationId": convId, "text": text]
        if !attachments.isEmpty {
            let items: [[String: Any]] = attachments.compactMap { $0.mediaId }.map { id in
                round ? ["mediaId": id, "round": true] : ["mediaId": id]
            }
            json["attachments"] = items
        }
        if let replyTo { json["replyTo"] = replyTo }
        if translate && translateOut && translateOn && aiConsent == true && !text.isEmpty { json["translate"] = true }
        let my = nextTicket(), era = epoch
        // мессенджер и переводчик на сервере могут отвечать дольше обычных 30 с
        let st = try await fetchState("/api/messages/send/", json: json, timeout: 90)
        guard era == epoch else { return }
        done(st)
        if !apply(st, ticket: my, animated: !quiet) { Task { await loadState(force: true) } }
        etag = nil
    }

    // MARK: - очередь отправки текста

    /// Заглушки, которые ещё не пришли с сервера настоящими сообщениями.
    func pendingTexts(_ convId: String, _ msgs: [Message]) -> [Outgoing] {
        (outbox[convId] ?? []).filter { !$0.delivered(in: msgs) }
    }

    /// Текст появляется в ленте сразу, поле ввода свободно; сообщения чата уходят строго по порядку.
    func enqueue(_ convId: String, text: String, replyTo: Message?, translate: Bool) {
        let o = Outgoing(text: text, replyTo: replyTo, translate: translate)
        withAnimation(Springs.ios) { outbox[convId, default: []].append(o) }
        Task { await drain(convId) }
    }

    func retrySend(_ convId: String, _ id: String) {
        guard let i = outbox[convId]?.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Springs.ios) { outbox[convId]?[i].failed = false }
        Task { await drain(convId) }
    }

    func dropSend(_ convId: String, _ id: String) {
        withAnimation(Springs.ios) { outbox[convId]?.removeAll { $0.id == id } }
    }

    private func drain(_ convId: String) async {
        guard !sendingNow.contains(convId) else { return }
        sendingNow.insert(convId)
        defer { sendingNow.remove(convId) }
        let era = epoch
        let bg = BackgroundTime.begin("send-text")
        defer { bg.end() }
        while era == epoch, let o = outbox[convId]?.first(where: { !$0.failed }) {
            if fixture {
                try? await Task.sleep(nanoseconds: 500_000_000)
                var m = o.message
                m = Message(id: "sent-" + o.id, dir: "out", text: m.text, at: m.at, author: nil, attachments: nil, translation: nil, replyTo: m.replyTo)
                if let i = state.conversations.firstIndex(where: { $0.id == convId }) { state.conversations[i].messages.append(m) }
                outbox[convId]?.removeAll { $0.id == o.id }
                continue
            }
            // при повторе снимок прежний: если прошлая попытка всё-таки дошла, второй раз не отправим
            if let k = outbox[convId]?.firstIndex(where: { $0.id == o.id }) {
                if o.known == nil { outbox[convId]?[k].known = Set(messages(convId).map(\.id)) }
                else if o.delivered(in: messages(convId)) { outbox[convId]?.remove(at: k); continue }
            }
            do {
                try await deliver(convId, text: o.text, replyTo: o.replyTo?.id, translate: o.translate, quiet: true) { _ in
                    outbox[convId]?.removeAll { $0.id == o.id }
                }
            } catch {
                guard era == epoch else { return }
                await sendFailed(convId, o, error)
            }
        }
        if outbox[convId]?.isEmpty == true { outbox[convId] = nil }
    }

    private func sendFailed(_ convId: String, _ o: Outgoing, _ error: Error) async {
        // длинный текст ушёл частично: сервер вернул остаток, «Повторить» отправит только его
        struct Rest: Decodable { struct R: Decodable { let text: String?; let translated: Bool? }; let rest: R?; let state: AppState? }
        if let body = (error as? APIError)?.body, let r = try? await API.decodeOff(Rest.self, body), let rest = r.rest?.text, !rest.isEmpty {
            if let st = r.state { apply(st) }
            if let i = outbox[convId]?.firstIndex(where: { $0.id == o.id }) {
                outbox[convId]?[i].text = rest
                if r.rest?.translated == true { outbox[convId]?[i].translate = false }
                outbox[convId]?[i].known = nil
                withAnimation(Springs.ios) { outbox[convId]?[i].failed = true }
            }
            show(friendly(error), ok: false)
            return
        }
        // связь оборвалась: сообщение могло уйти, сперва сверяемся с сервером
        if !(error is APIError) { await loadState(force: true) }
        guard let i = outbox[convId]?.firstIndex(where: { $0.id == o.id }) else { return }
        if outbox[convId]?[i].delivered(in: messages(convId)) == true { outbox[convId]?.remove(at: i); return }
        withAnimation(Springs.ios) { outbox[convId]?[i].failed = true }
        haptic(.rigid)
        show(friendly(error), ok: false)
    }

    // MARK: - перевод входящих

    /// Есть ли входящий текст без перевода (сервер ставит отметку и тем, что уже на русском).
    func untranslated(_ convId: String) -> String? {
        (conversation(convId)?.messages ?? []).last { !$0.isOut && $0.translation == nil && $0.body.contains(where: \.isLetter) }?.id
    }

    /// Перевести входящие диалога (POST /api/translate — сервер берёт до 30 непереведённых).
    /// Зовётся при открытии чата и на каждое новое входящее; при сбое повторяет сам, потом показывает «Повторить».
    func translateIncoming(_ convId: String) async {
        guard !fixture, translateOn, aiConsent == true else { return }
        // уже переводим этот чат — после ответа пройдём ещё раз, новое не потеряется
        if translateBusy.contains(convId) { translateAgain.insert(convId); return }
        translateBusy.insert(convId)
        defer { translateBusy.remove(convId) }
        let era = epoch
        var attempt = 0
        while era == epoch {
            translateAgain.remove(convId)
            let before = untranslated(convId)
            if before != nil, translating[convId] != .working { withAnimation(Springs.ios) { translating[convId] = .working } }
            do {
                let my = nextTicket()
                // до 30 сообщений, у сервера до 25 с на каждый переводчик: обычных 30 с не хватало, и ответ терялся
                let st = try await fetchState("/api/translate/", json: ["conversationId": convId], timeout: 120)
                guard era == epoch else { return }
                if !apply(st, ticket: my) { await loadState(force: true) }
                etag = nil
                let left = untranslated(convId)
                if left == nil || (left == before && attempt >= 1) {
                    if translateAgain.contains(convId) { attempt = 0; continue }
                    withAnimation(Springs.ios) { translating[convId] = nil }
                    return
                }
                if left != before { attempt = 0 } else { attempt += 1; try? await Task.sleep(nanoseconds: 3_000_000_000) }
            } catch {
                guard era == epoch else { return }
                attempt += 1
                // 4xx повторять незачем: перевод выключен или чата нет
                let status = (error as? APIError)?.status ?? 0
                let giveUp = (400..<500).contains(status) && status != 408 && status != 429
                if attempt >= 4 || giveUp {
                    withAnimation(Springs.ios) { translating[convId] = before == nil ? nil : .failed(friendly(error)) }
                    return
                }
                try? await Task.sleep(nanoseconds: [2, 6, 15][attempt - 1] * 1_000_000_000)
            }
        }
    }

    /// Расшифровки, полученные в этой сессии (сервер их тоже хранит и отдаёт в сообщениях).
    var transcripts: [String: Transcript] = [:]

    /// Расшифровать голосовое или кружок. nil — ошибка (показана тостом).
    func transcribe(_ messageId: String) async -> Transcript? {
        if let t = transcripts[messageId] { return t }
        if fixture {
            let t = Transcript(text: "Добрый день! Хотела уточнить: можно ли перенести занятие на четверг, на семь вечера? И пришлите, пожалуйста, ссылку на оплату.", lang: "ru")
            transcripts[messageId] = t
            return t
        }
        guard await ensureAI(askAgain: true) else { return nil }
        do {
            let t = try await API.post(Transcript.self, "/api/media/transcribe/", json: ["messageId": messageId])
            transcripts[messageId] = t
            return t
        } catch {
            show(friendly(error), ok: false)
            return nil
        }
    }

    /// Удалить своё сообщение у клиента (Telegram, WhatsApp по QR) и из переписки.
    @discardableResult
    /// Изменить своё отправленное сообщение (текст или подпись) — у клиента тоже (Telegram, WhatsApp).
    func editMessage(_ messageId: String, text: String) async -> Bool {
        if fixture { show("Сообщение изменено"); return true }
        do {
            let r = try await API.post(ActionResponse.self, "/api/messages/edit/", json: ["messageId": messageId, "text": text])
            apply(r.state)
            etag = nil
            return true
        } catch {
            show(friendly(error), ok: false)
            return false
        }
    }

    func unsend(_ messageId: String, convId: String) async -> Bool {
        if fixture { show("Удалено у всех"); return true }
        do {
            let r = try await API.post(ActionResponse.self, "/api/messages/delete/", json: ["messageId": messageId])
            if var full = fullHistory[convId] {
                full.removeAll { $0.id == messageId }
                fullHistory[convId] = full
            }
            apply(r.state)
            etag = nil
            show("Удалено у всех")
            return true
        } catch {
            show(friendly(error), ok: false)
            return false
        }
    }

    /// Папка на экране меняется сразу; ответ сервера её подтвердит, ошибка — вернёт.
    func moveLocally(_ contactIds: [String], to folderId: String) {
        markLocalChange()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
            for i in state.contacts.indices where contactIds.contains(state.contacts[i].id) {
                state.contacts[i] = state.contacts[i].with(folderId: folderId)
            }
        }
    }

    /// Действия по клиенту с кнопкой «Отменить»: после выполнения сравниваем состояние до и после
    /// и собираем обратные действия (папка, метки, напоминания, оплаты/обещания).
    @discardableResult
    func perform(_ bodies: [[String: Any]], contactId: String, ok: String) async -> Bool {
        let before = state
        let oldFolder: String? = contact(contactId)?.folderId
        if !fixture, let f = bodies.first(where: { $0["type"] as? String == "move" })?["folderId"] as? String { moveLocally([contactId], to: f) }
        var done = 0
        for b in bodies {
            if await act(b) { done += 1 } else { break }
        }
        if done < bodies.count {
            // не сохранилось: папку на экране возвращаем сразу, не дожидаясь связи
            if done == 0, let oldFolder, contact(contactId)?.folderId != oldFolder { moveLocally([contactId], to: oldFolder) }
            Task { await loadState(force: true) }
        }
        guard done > 0 else { return false }
        let undo = Store.undoActions(before: before, after: state, contactId: contactId)
        if undo.isEmpty || fixture {
            show(ok)
        } else {
            show(ok, undo: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    var all = true
                    for b in undo {
                        let ok = await self.act(b)
                        if !ok { all = false }
                    }
                    if all { self.show("Отменено") }
                }
            })
        }
        return done == bodies.count
    }

    /// Обратные действия по разнице состояний одного клиента.
    static func undoActions(before: AppState, after: AppState, contactId: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let oldDeals: [String: Deal] = Dictionary(uniqueKeysWithValues: before.deals.filter { $0.contactId == contactId }.map { ($0.id, $0) })
        for d in after.deals where d.contactId == contactId {
            if let o = oldDeals[d.id] {
                if o.status != d.status || o.amount != d.amount {
                    var b: [String: Any] = ["type": "updateDeal", "id": d.id, "status": o.status]
                    if o.amount >= 1 { b["amount"] = Int(o.amount) }
                    out.append(b)
                }
            } else {
                out.append(["type": "removeDeal", "id": d.id])
            }
        }
        let oldRems: [String: Reminder] = Dictionary(uniqueKeysWithValues: before.reminders.filter { $0.contactId == contactId }.map { ($0.id, $0) })
        let newRemIds = Set(after.reminders.map(\.id))
        for r in after.reminders where r.contactId == contactId {
            if let o = oldRems[r.id] {
                if !o.done && r.done { out.append(["type": "remind", "contactId": contactId, "at": o.at, "text": o.text]) }
            } else {
                out.append(["type": "removeReminder", "id": r.id])
            }
        }
        for o in oldRems.values where !o.done && !newRemIds.contains(o.id) {
            out.append(["type": "remind", "contactId": contactId, "at": o.at, "text": o.text])
        }
        let oc = before.contacts.first { $0.id == contactId }
        let nc = after.contacts.first { $0.id == contactId }
        if let oc, let nc {
            let ot: [String] = oc.tags ?? []
            let nt: [String] = nc.tags ?? []
            if ot != nt { out.append(["type": "updateContact", "contactId": contactId, "tags": ot]) }
            if let f = oc.folderId, f != nc.folderId { out.append(["type": "move", "contactId": contactId, "folderId": f]) }
        }
        return out
    }

    // MARK: - выбор чатов и групповые действия

    /// «Без папки» на сервере нет: у клиента всегда одна папка. Базовая — «Новые» (key new, её нельзя удалить),
    /// поэтому «убрать из папки» = вернуть в неё.
    var baseFolder: Folder? { folder(key: "new") ?? state.folders.first }

    func canRemoveFromFolder(_ contactId: String) -> Bool {
        guard let base = baseFolder, let c = contact(contactId) else { return false }
        return c.folderId != base.id
    }

    func startSelecting(_ first: String? = nil) {
        withAnimation(.spring(response: 0.3)) {
            chatSelecting = true
            if let first { chatSelected = [first] } else { chatSelected = [] }
        }
    }

    func stopSelecting() {
        withAnimation(.spring(response: 0.3)) {
            chatSelecting = false
            chatSelected = []
        }
    }

    func toggleSelected(_ convId: String) {
        if chatSelected.contains(convId) { chatSelected.remove(convId) } else { chatSelected.insert(convId) }
    }

    /// Клиенты выбранных чатов (у клиента может быть несколько чатов — без повторов).
    func contactIds(of convIds: Set<String>) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for c in state.conversations where convIds.contains(c.id) && !seen.contains(c.contactId) {
            seen.insert(c.contactId); out.append(c.contactId)
        }
        return out
    }

    /// Убрать одного клиента из папки (вернуть в базовую) с «Отменить».
    func removeFromFolder(_ contactId: String) async {
        guard let base = baseFolder, let c = contact(contactId), c.folderId != base.id else { return }
        let from: String = folder(c.folderId)?.name ?? "папки"
        await perform([["type": "move", "contactId": contactId, "folderId": base.id]], contactId: contactId, ok: "Убран из «\(from)» — теперь в «\(base.name)»")
    }

    /// Переложить нескольких клиентов в папку; «Отменить» возвращает каждого в его прежнюю папку.
    @discardableResult
    func moveMany(_ contactIds: [String], to folderId: String, ok: String? = nil) async -> Bool {
        let before: [String: String] = Dictionary(uniqueKeysWithValues: state.contacts.compactMap { (c: Contact) -> (String, String)? in
            guard let f = c.folderId else { return nil }
            return (c.id, f)
        })
        let todo: [String] = contactIds.filter { contact($0)?.folderId != folderId }
        guard !todo.isEmpty else { show("Они уже в этой папке"); return false }
        moveLocally(todo, to: folderId)
        var done: [String] = []
        for cid in todo {
            if await act(["type": "move", "contactId": cid, "folderId": folderId]) { done.append(cid) } else { break }
        }
        if done.count < todo.count {
            // кого не переложили, сразу возвращаем на место
            for cid in todo where !done.contains(cid) { if let f = before[cid] { moveLocally([cid], to: f) } }
            Task { await loadState(force: true) }
        }
        guard !done.isEmpty else { return false }
        var back: [[String: Any]] = []
        for cid in done {
            if let f = before[cid] { back.append(["type": "move", "contactId": cid, "folderId": f]) }
        }
        let text: String = ok ?? "В «\(folder(folderId)?.name ?? "папку")»: " + ruCount(done.count, "клиент", "клиента", "клиентов")
        if fixture || back.isEmpty { show(text); return true }
        show(text, undo: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                var all = true
                for b in back {
                    let r = await self.act(b)
                    if !r { all = false }
                }
                if all { self.show("Отменено") }
            }
        })
        return done.count == todo.count
    }

    /// Убрать нескольких клиентов из их папок (в базовую).
    func removeManyFromFolders(_ contactIds: [String]) async {
        guard let base = baseFolder else { return }
        let todo: [String] = contactIds.filter { contact($0)?.folderId != base.id }
        guard !todo.isEmpty else { show("Они и так без папки — в «\(base.name)»"); return }
        await moveMany(todo, to: base.id, ok: "Убрано из папок: " + ruCount(todo.count, "клиент", "клиента", "клиентов") + " — теперь в «\(base.name)»")
    }

    /// Прочитать несколько чатов. Сервер не умеет «непрочитано», поэтому отметка уходит после тоста (5 с) —
    /// до этого «Отменить» просто возвращает счётчики.
    func markReadMany(_ convIds: [String]) {
        commitPendingRead()
        var old: [String: Int] = [:]
        for id in convIds {
            if let i = state.conversations.firstIndex(where: { $0.id == id }), state.conversations[i].unread > 0 {
                old[id] = state.conversations[i].unread
            }
        }
        guard !old.isEmpty else { show("Эти чаты уже прочитаны"); return }
        withAnimation(.spring(response: 0.3)) {
            for (id, _) in old {
                if let i = state.conversations.firstIndex(where: { $0.id == id }) { state.conversations[i].unread = 0 }
            }
        }
        let ids = Set(old.keys)
        pendingRead = ids
        readTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_300_000_000)
            if Task.isCancelled { return }
            self?.commitPendingRead()
        }
        show("Прочитано: \(ruCount(old.count, "чат", "чата", "чатов"))", undo: { [weak self] in
            guard let self else { return }
            self.readTask?.cancel()
            self.readTask = nil
            self.pendingRead.subtract(ids)
            withAnimation(.spring(response: 0.3)) {
                for (id, n) in old {
                    if let i = self.state.conversations.firstIndex(where: { $0.id == id }) { self.state.conversations[i].unread = n }
                }
            }
            self.show("Отменено")
        })
    }

    /// Отправить отложенные «прочитано» на сервер.
    func commitPendingRead() {
        readTask?.cancel()
        readTask = nil
        let ids = pendingRead
        pendingRead = []
        guard !ids.isEmpty, !fixture else { return }
        Task { [weak self] in
            for id in ids { await self?.act(["type": "read", "conversationId": id]) }
        }
    }

    /// Закрепить выбранные (если все уже закреплены — открепить) с «Отменить».
    func pinMany(_ convIds: [String]) {
        guard !convIds.isEmpty else { return }
        let old = pinned
        let allOn: Bool = convIds.allSatisfy { pinned.contains($0) }
        for id in convIds { setFlag(id, "pinned", !allOn) }
        let n: String = ruCount(convIds.count, "чат", "чата", "чатов")
        show(allOn ? "Откреплено: \(n)" : "Закреплено сверху: \(n)", undo: { [weak self] in
            guard let self else { return }
            for id in convIds { self.setFlag(id, "pinned", old.contains(id)) }
        })
    }

    /// Повторить загрузку при плохой сети: первый вход не должен кончаться пустым экраном.
    func firstLoad() async {
        for wait in [0, 2, 5] as [UInt64] {
            if wait > 0 { try? await Task.sleep(nanoseconds: wait * 1_000_000_000) }
            await loadState(force: true)
            if lastError == nil || phase == .login { return }
        }
    }

    func markRead(_ convId: String) {
        guard let c = conversation(convId), c.unread > 0 else { return }
        if let i = state.conversations.firstIndex(where: { $0.id == convId }) { state.conversations[i].unread = 0 }
        Task { await act(["type": "read", "conversationId": convId]) }
    }


    // MARK: - живые обновления

    func startLive() {
        guard !fixture else { return }
        stopLive()
        eventsTask = Task { [weak self] in await self?.eventsLoop() }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                tick += 1
                guard let self else { return }
                // поток событий молчит — опрашиваем чаще; живой — раз в минуту на всякий случай
                if Date().timeIntervalSince(self.lastEventAt) > 40 || tick % 4 == 0 { await self.loadState() }
            }
        }
    }

    func stopLive() {
        eventsTask?.cancel(); eventsTask = nil
        pollTask?.cancel(); pollTask = nil
    }

    private func eventsLoop() async {
        var first = true
        while !Task.isCancelled {
            if !first { await loadState() }   // после обрыва — забрать пропущенное
            first = false
            lastEventAt = Date()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in await self?.readEvents() }
                group.addTask { [weak self] in
                    // сторож: сервер шлёт ping каждые 20 с; 45 с тишины — соединение мёртвое, переподключаемся
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        guard let self else { return }
                        if await Date().timeIntervalSince(self.lastEventAt) > 45 { return }
                    }
                }
                await group.next()
                group.cancelAll()
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func readEvents() async {
            do {
                var req = URLRequest(url: API.url("/api/events/"))
                req.timeoutInterval = 600
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let (bytes, resp) = try await API.live.bytes(for: req)
                if (resp as? HTTPURLResponse)?.statusCode == 200 {
                    deltaPending = false
                    var event = "message"
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        lastEventAt = Date()
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            handleEvent(event, String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                            event = "message"
                        }
                    }
                }
            } catch {}
    }

    // MARK: - локальные настройки

    func setWall(_ w: Wall) {
        withAnimation(.easeInOut(duration: 0.35)) { wall = w }
        UserDefaults.standard.set(w.rawValue, forKey: "wall")
    }

    func togglePin(_ convId: String) {
        setFlag(convId, "pinned", !pinned.contains(convId))
    }

    /// Закрепить/открепить с «Отменить».
    func togglePinUndoable(_ convId: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { togglePin(convId) }
        let on = pinned.contains(convId)
        show(on ? "Закреплён сверху" : "Откреплён", undo: { [weak self] in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self?.togglePin(convId) }
        })
    }

    func hideHint(_ convId: String, lastMessageId: String) {
        hintOff.insert(convId + "|" + lastMessageId)
        UserDefaults.standard.set(Array(hintOff.suffix(300)), forKey: "hintOff")
    }

    func addLabel(_ name: String) {
        guard !labels.contains(name) else { return }
        extraLabels.append(name)
        UserDefaults.standard.set(extraLabels, forKey: "labels")
    }

    func removeExtraLabel(_ name: String) {
        extraLabels.removeAll { $0 == name }
        UserDefaults.standard.set(extraLabels, forKey: "labels")
    }

    func setPush(_ on: Bool) {
        pushOn = on
        UserDefaults.standard.set(on, forKey: "push")
        if on {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                Task { @MainActor in
                    if !granted {
                        self.pushOn = false
                        UserDefaults.standard.set(false, forKey: "push")
                        self.show("Уведомления выключены в настройках iPhone", ok: false)
                    } else {
                        Push.register()
                        self.scheduleReminderNotifications()
                    }
                }
            }
        } else {
            unregisterDevice()
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        }
    }

    /// Прокси вкл/выкл: выбор запоминается на телефоне, связь сразу переподключается.
    func setRelay(_ on: Bool) {
        guard on != relayOn else { return }
        relayOn = on
        UserDefaults.standard.set(on, forKey: Relay.key)
        guard !fixture else { return }
        API.reconnect()
        lastError = nil
        toast = nil
        guard phase == .ready else { return }
        startLive()
        // есть недошедшие действия: повторяем их новым путём, итог покажут они сами
        if !retryWaiters.isEmpty {
            answerRetry(true)
            afterLogin()
            return
        }
        Task {
            await loadState(force: true)
            if let e = lastError { show(e, ok: false) } else {
                show(on ? "Прокси включён, связь есть" : "Прокси выключен, связь есть")
                afterLogin()
            }
        }
    }

    func setQuiet(_ on: Bool) {
        quietOn = on
        UserDefaults.standard.set(on, forKey: "quiet")
        scheduleReminderNotifications()
    }

    func setFace(_ on: Bool) {
        faceOn = on
        UserDefaults.standard.set(on, forKey: "face")
    }

    /// Экран блокировки: вместе с ним убираем тост (кнопку «Отменить» нельзя нажать из-под замка).
    func lock() {
        locked = true
        toastTask?.cancel()
        toast = nil
    }

    /// Включить/выключить Face ID — только после успешной проверки владельца телефона.
    /// Раньше выключить было нельзя: системное окно Face ID переводит сцену в .inactive, обработчик ставил замок,
    /// экран блокировки запускал вторую проверку и срывал первую — настройка оставалась включённой.
    func requestFace(_ on: Bool) {
        guard !authenticating else { return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            show("На этом телефоне нет Face ID или код-пароля", ok: false)
            return
        }
        authenticating = true
        wentBackground = false
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: on ? "Включить вход по Face ID" : "Выключить вход по Face ID") { ok, _ in
            Task { @MainActor in
                if ok {
                    self.setFace(on)
                    // снимаем замок, только если он поставлен не уходом в фон
                    if !self.wentBackground { self.locked = false }
                    self.show(on ? "Вход по Face ID включён" : "Вход по Face ID выключен")
                } else {
                    self.show("Не подтверждено — настройка не изменилась", ok: false)
                }
                // сцена возвращается в .active чуть позже колбэка — снимаем флаг с запасом
                try? await Task.sleep(nanoseconds: 800_000_000)
                self.authenticating = false
            }
        }
    }

    /// Напоминания кабинета → локальные уведомления (тихие часы 23:00–08:00 переносят на 08:00).
    func scheduleReminderNotifications() {
        guard pushOn, !fixture else { return }
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        let cal = Calendar.current
        let upcoming = openReminders.filter { $0.date > Date() }.sorted { $0.date < $1.date }.prefix(60)
        for r in upcoming {
            var at = r.date
            if quietOn {
                let h = cal.component(.hour, from: at)
                if h >= 23 || h < 8 {
                    var day = cal.startOfDay(for: at)
                    if h >= 23 { day = cal.date(byAdding: .day, value: 1, to: day) ?? day }
                    at = cal.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? at
                }
            }
            let content = UNMutableNotificationContent()
            content.title = contact(r.contactId)?.name ?? "Напоминание"
            content.body = r.text.isEmpty ? "Написать клиенту" : r.text
            content.sound = .default
            content.userInfo = ["contactId": r.contactId]
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: at)
            let req = UNNotificationRequest(identifier: "rem-" + r.id, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            center.add(req)
        }
    }

    // MARK: - тосты

    func show(_ text: String, ok: Bool = true, undo: (() -> Void)? = nil, title: String = "Отменить") {
        // под экраном блокировки тост с действием не показываем
        var action: (() -> Void)? = locked ? nil : undo
        var title = title
        // уже висит «Не сохранилось, нет связи»: вторая плашка про то же не нужна
        if !ok, retryAsk, Relay.hints.contains(text) || text == "Нет интернета" { return }
        if !ok {
            // запрос снят при переключении прокси — это не ошибка
            if text == "Отменено" { return }
            // связь рвётся: предлагаем прокси прямо из плашки (или выключить, если не помог)
            if action == nil, !locked, Relay.hints.contains(text) {
                let on = !relayOn
                title = on ? "Включить прокси" : "Выключить прокси"
                action = { [weak self] in self?.setRelay(on) }
            }
        }
        if !ok, let t = toast, t.text == text, t.action == title {
            // та же ошибка ещё раз: плашка остаётся одна, только держится дольше
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { toast = Toast(text: text, ok: ok, undo: action, action: title) }
        }
        if !ok { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        toastTask?.cancel()
        let wait: UInt64 = action == nil ? 2_600_000_000 : (ok ? 5_000_000_000 : 8_000_000_000)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.25)) { self?.toast = nil }
        }
    }

    var path: [Route] {
        get {
            switch tab {
            case .chats: return chatsPath
            case .schedule: return schedulePath
            case .payments: return paymentsPath
            case .summary: return summaryPath
            case .profile: return profilePath
            }
        }
        set {
            switch tab {
            case .chats: chatsPath = newValue
            case .schedule: schedulePath = newValue
            case .payments: paymentsPath = newValue
            case .summary: summaryPath = newValue
            case .profile: profilePath = newValue
            }
        }
    }

    func open(_ route: Route) {
        switch tab {
        case .chats: chatsPath.append(route)
        case .schedule: schedulePath.append(route)
        case .payments: paymentsPath.append(route)
        case .summary: summaryPath.append(route)
        case .profile: profilePath.append(route)
        }
    }

    func pop() {
        switch tab {
        case .chats: if !chatsPath.isEmpty { chatsPath.removeLast() }
        case .schedule: if !schedulePath.isEmpty { schedulePath.removeLast() }
        case .payments: if !paymentsPath.isEmpty { paymentsPath.removeLast() }
        case .summary: if !summaryPath.isEmpty { summaryPath.removeLast() }
        case .profile: if !profilePath.isEmpty { profilePath.removeLast() }
        }
    }

    var currentPathEmpty: Bool {
        switch tab {
        case .chats: return chatsPath.isEmpty
        case .schedule: return schedulePath.isEmpty
        case .payments: return paymentsPath.isEmpty
        case .summary: return summaryPath.isEmpty
        case .profile: return profilePath.isEmpty
        }
    }
}

/// «1 чат», «3 чата», «5 чатов».
func ruCount(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let m10 = n % 10, m100 = n % 100
    let w: String
    if m10 == 1 && m100 != 11 { w = one }
    else if (2...4).contains(m10) && !(12...14).contains(m100) { w = few }
    else { w = many }
    return "\(n) \(w)"
}
