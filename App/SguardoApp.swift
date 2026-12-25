import SwiftUI
import LocalAuthentication

@main
struct SguardoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = Store()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(store.colorScheme)
                .task {
                    delegate.store = store
                    await store.bootstrap()
                    if let u = delegate.pendingURL, store.phase == .ready { delegate.pendingURL = nil; store.openURL(u) }
                }
                .onChange(of: store.phase) { _, p in
                    if p == .ready, let u = delegate.pendingURL { delegate.pendingURL = nil; store.openURL(u) }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        if store.phase == .ready {
                            Task { await store.loadState() }
                            store.startLive()
                            store.refreshBook()
                        }
                    case .background:
                        store.stopLive()
                        store.commitPendingRead()
                        // в фоне блокируем всегда, даже посреди проверки Face ID
                        if store.authenticating { store.wentBackground = true }
                        if store.faceOn && store.phase == .ready { store.lock() }
                    case .inactive:
                        // закрыть содержимое и для снимка в переключателе приложений;
                        // .inactive от системного окна Face ID при включении/выключении — не блокируем
                        if store.faceOn && store.phase == .ready && !store.authenticating { store.lock() }
                    default: break
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @State private var splash = SplashView.wanted
    private var aiBinding: Binding<Bool> {
        Binding(get: { store.aiAsking }, set: { if !$0, store.aiContinuation != nil { store.answerAI(false) } })
    }

    var body: some View {
        ZStack {
            Pal.page.ignoresSafeArea()
            switch store.phase {
            case .launching:
                Color.clear
            case .login:
                LoginView()
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 1.04))))
            case .ready:
                MainView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
            if store.locked && store.phase == .ready {
                LockView().transition(.opacity).zIndex(5)
            }
            if splash {
                SplashView(ready: store.phase != .launching) { splash = false }.zIndex(8)
            }
            ToastView().zIndex(10)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: store.phase)
        .animation(.easeInOut(duration: 0.25), value: store.locked)
        .confirmationDialog("Отправлять сообщения в ИИ-сервисы?", isPresented: aiBinding, titleVisibility: .visible) {
            Button("Разрешить") { store.answerAI(true) }
            Button("Не разрешать", role: .cancel) { store.answerAI(false) }
        } message: {
            Text("Для перевода и расшифровки текст сообщений и звук голосовых передаются сторонним ИИ-сервисам: Google (Gemini), DeepL, Groq, Cerebras, Mistral, OpenRouter, OpenAI (Codex), Anthropic. Без разрешения перевода и расшифровки не будет.")
        }
    }
}

/// Пять вкладок системным `TabView`: на iOS 26 таб-бар сам становится плавающим Liquid Glass (линза, пружина).
/// Вид как в приложении Claude: четыре раздела значками в одной капсуле, «Ещё» — отдельным кругом справа.
struct MainView: View {
    @Environment(Store.self) private var store

    var body: some View {
        if #available(iOS 26.0, *) { floating } else { classic }
    }

    @available(iOS 26.0, *)
    private var floating: some View {
        @Bindable var store = store
        return TabView(selection: $store.tab) {
            SwiftUI.Tab(value: Tab.summary) {
                NavigationStack(path: $store.summaryPath) { SummaryView().destinations() }
            } label: { Image(icon: store.tab == .summary ? "square.grid.2x2.fill" : "square.grid.2x2").environment(\.symbolVariants, .none).accessibilityLabel("Сводка") }
            SwiftUI.Tab(value: Tab.chats) {
                NavigationStack(path: $store.chatsPath) { ChatsView().destinations() }
            } label: { Image(icon: store.tab == .chats ? "bubble.left.fill" : "bubble.left").environment(\.symbolVariants, .none).accessibilityLabel("Чаты") }
            .badge(store.totalUnread)
            SwiftUI.Tab(value: Tab.schedule) {
                NavigationStack(path: $store.schedulePath) { ScheduleView(root: true).destinations() }
            } label: { Image(icon: store.tab == .schedule ? "calendar.fill" : "calendar").environment(\.symbolVariants, .none).accessibilityLabel("Расписание") }
            SwiftUI.Tab(value: Tab.payments) {
                NavigationStack(path: $store.paymentsPath) { PaymentsView().destinations() }
            } label: { Image(icon: store.tab == .payments ? "creditcard.fill" : "creditcard").environment(\.symbolVariants, .none).accessibilityLabel("Оплаты") }
            // роль .search даёт системный отдельный круг справа от капсулы; поиска внутри нет
            SwiftUI.Tab(value: Tab.profile, role: .search) {
                NavigationStack(path: $store.profilePath) { ProfileView().destinations() }
            } label: { Image(icon: "ellipsis").environment(\.symbolVariants, .none).accessibilityLabel("Ещё") }
        }
        .tint(Pal.acc)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var classic: some View {
        @Bindable var store = store
        return TabView(selection: $store.tab) {
            NavigationStack(path: $store.summaryPath) { SummaryView().destinations() }
                .tabItem { Label("Сводка", icon: "square.grid.2x2.fill") }
                .tag(Tab.summary)
            NavigationStack(path: $store.chatsPath) { ChatsView().destinations() }
                .tabItem { Label("Чаты", icon: "bubble.left.fill") }
                .badge(store.totalUnread)
                .tag(Tab.chats)
            NavigationStack(path: $store.schedulePath) { ScheduleView(root: true).destinations() }
                .tabItem { Label("Расписание", icon: "calendar") }
                .tag(Tab.schedule)
            NavigationStack(path: $store.paymentsPath) { PaymentsView().destinations() }
                .tabItem { Label("Оплаты", icon: "creditcard.fill") }
                .tag(Tab.payments)
            NavigationStack(path: $store.profilePath) { ProfileView().destinations() }
                .tabItem { Label("Ещё", icon: "ellipsis.circle.fill") }
                .tag(Tab.profile)
        }
        .tint(Pal.acc)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

extension View {
    /// Переходы внутри вкладки. У вложенных экранов своя шапка (стеклянные кнопки), системная панель скрыта;
    /// в переписке и карточке клиента таб-бар прячется, как в Telegram.
    func destinations() -> some View {
        tabScrim().navigationDestination(for: Route.self) { route in
            Group {
                switch route {
                case .chat(let id): ChatView(convId: id).toolbar(.hidden, for: .tabBar)
                case .client(let id): ClientView(contactId: id).toolbar(.hidden, for: .tabBar)
                default: RouteScreen(route: route).tabScrim()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// Вложенные экраны, у которых таб-бар остаётся виден.
struct RouteScreen: View {
    let route: Route
    var body: some View {
        switch route {
        case .folders: FoldersView()
        case .archive: ArchiveView()
        case .schedule: ScheduleView(root: false)
        case .lists: ListsView()
        case .staff: StaffView()
        case .partners: PartnerDestination()
        case .partnerLead(let p, let k): PartnerLeadView(partner: p, lead: k)
        case .clients: ClientsView()
        case .billing: BillingView()
        case .appearance: AppearanceView()
        case .notifications: NotificationsView()
        case .privacy: PrivacyView()
        case .templates: TemplatesView()
        case .devices: DevicesView()
        case .channels: ChannelsView()
        case .chat, .client: EmptyView()
        }
    }
}

extension View {
    /// Мягкая подложка под таб-баром: значки читаются, даже когда под ними едет список.
    func tabScrim() -> some View { modifier(TabScrim()) }
}

struct TabScrim: ViewModifier {
    @Environment(Store.self) private var store
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if !store.chatSelecting {
                // у чатов фон белый, у остальных вкладок серый
                let base: Color = store.tab == .chats ? Pal.bg : Pal.page
                LinearGradient(stops: [.init(color: base.opacity(0), location: 0), .init(color: base.opacity(0.9), location: 0.4), .init(color: base.opacity(0.97), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .frame(height: 24)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct ToastView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack {
            Spacer()
            if store.retryAsk, !store.locked {
                RetryPanel()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if store.saving, !store.locked {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Сохраняю…").font(Typo.body(14, .medium)).foregroundStyle(Pal.fg)
                }
                .padding(.horizontal, 18).frame(height: 44)
                .background(Capsule().fill(Pal.card).shadow(color: .black.opacity(0.16), radius: 22, y: 8))
                .padding(.bottom, 96)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityIdentifier("saving")
            } else if let t = store.toast {
                HStack(spacing: 8) {
                    Image(icon: t.ok ? "checkmark" : "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(t.ok ? Pal.acc : Pal.danger)
                    Text(t.text).font(Typo.body(14)).foregroundStyle(Pal.fg).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if let undo = t.undo, !store.locked {
                        Button {
                            withAnimation { store.toast = nil }
                            haptic()
                            undo()
                        } label: {
                            Text(t.action).font(Typo.body(14, .semibold)).foregroundStyle(Pal.acc).lineLimit(1).fixedSize()
                                .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("toast-undo")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Pal.card)
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Pal.line, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.16), radius: 22, y: 8)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
                .onTapGesture { withAnimation { store.toast = nil } }
            }
        }
        .allowsHitTesting((store.toast != nil || store.retryAsk) && !store.locked)
    }
}

/// «Не сохранилось, нет связи»: нажатие не потеряно, его можно повторить. Висит, пока человек не ответит.
/// Показывается и поверх открытого листа: раньше ошибка пряталась под ним.
struct RetryPanel: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(icon: "wifi.exclamationmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(Pal.danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Не сохранилось, нет связи").font(Typo.body(16, .semibold)).foregroundStyle(Pal.fg)
                    Text(store.relayOn ? "Прокси включён. Повтори или попробуй без него." : "Повтори или включи прокси: связь пойдёт другим путём.")
                        .font(Typo.body(13)).foregroundStyle(Pal.fg2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { store.answerRetry(false) } label: {
                    Image(icon: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Pal.fg3).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .accessibilityLabel("Не сохранять")
                .accessibilityIdentifier("retry-close")
            }
            HStack(spacing: 8) {
                Button { haptic(); store.answerRetry(true) } label: {
                    Text("Повторить").font(Typo.body(15, .semibold)).frame(maxWidth: .infinity).frame(height: 44).primaryFill(15)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("retry-again")
                Button { haptic(); store.retryWithRelay() } label: {
                    Text(store.relayOn ? "Выключить прокси" : "Включить прокси").font(Typo.body(15, .semibold)).foregroundStyle(Pal.fg)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Pal.fill))
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("retry-relay")
            }
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Pal.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Pal.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 22, y: 8)
        }
    }
}

struct LockView: View {
    @Environment(Store.self) private var store
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        ZStack {
            Aurora(wall: .lavender)
            VStack(spacing: 18) {
                // пока кабинет закрыт, глаз спит; Face ID его будит
                EyeView(size: 190, look: .zero, closed: !busy)
                Text("Sguardo").font(Typo.display(26)).foregroundStyle(Pal.fg)
                if let message {
                    Text(message).font(Typo.body(14)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center).padding(.horizontal, 30)
                }
                Button { unlock() } label: {
                    Label("Войти по Face ID", icon: "faceid").font(Typo.body(16, .semibold))
                        .frame(maxWidth: 260).frame(height: 52).primaryFill()
                }
                .buttonStyle(PressStyle())
                .disabled(busy)
                Button { Task { await store.logout() } } label: {
                    Text("Войти заново (выйти из кабинета)").font(Typo.body(15, .medium)).foregroundStyle(Pal.acc).frame(height: 44)
                }
            }
        }
        .onAppear { unlock() }
    }

    /// Блокировка снимается только после успешной проверки; при любой ошибке экран остаётся.
    private func unlock() {
        guard !busy else { return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            message = "Face ID и код-пароль недоступны на этом телефоне. Войди заново по почте."
            return
        }
        busy = true
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Вход в кабинет Sguardo") { ok, _ in
            Task { @MainActor in
                busy = false
                if ok { store.locked = false } else { message = "Не получилось подтвердить — попробуй ещё раз" }
            }
        }
    }
}

// Свайп «назад» от края при скрытой навигационной панели.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
