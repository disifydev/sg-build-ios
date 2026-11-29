import SwiftUI
import UIKit

// Экраны из «Ещё»: клиенты, каналы, шаблоны, уведомления, оформление, конфиденциальность (Face ID, устройства, ИИ, удаление).

extension Store {
    /// Репетиторские функции: явный выбор в «Ещё», иначе — у тех, у кого уже есть классы или группы.
    var tutorOn: Bool { tutorPref ?? (!classes.isEmpty || !groups.isEmpty) }

    func setTutor(_ on: Bool) {
        tutorPref = on
        UserDefaults.standard.set(on, forKey: "tutor")
        if !on { collectionFilter = "all" }
    }

    func setAIConsent(_ on: Bool) {
        aiConsent = on
        UserDefaults.standard.set(on, forKey: "aiConsent")
    }
}

/// Шапка вложенного экрана: стеклянная «назад», заголовок 17 semibold по центру.
struct ScreenHeader<Trailing: View>: View {
    @Environment(Store.self) private var store
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        ZStack {
            Text(title).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).lineLimit(1).padding(.horizontal, 70)
            HStack {
                CircleButton(system: "chevron.left", iconSize: 18) { store.pop() }
                Spacer()
                trailing()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String) { self.init(title: title, trailing: { EmptyView() }) }
}

/// Подпись под группой: 13 pt, 8 от карточки.
struct Foot: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Typo.body(13)).foregroundStyle(Pal.fg2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 8)
    }
}

// MARK: - клиенты

struct ClientsView: View {
    @Environment(Store.self) private var store
    @State private var q = ""

    private struct Letter: Identifiable { let id: String; let items: [Contact] }

    private var letters: [Letter] {
        let query = q.trimmingCharacters(in: .whitespaces).lowercased()
        let list = store.state.contacts
            .filter { c in
                if !store.matchesCollection(c) { return false }
                if query.isEmpty { return true }
                return (store.name(c) + " " + (c.handle ?? "") + " " + (c.phone ?? "")).lowercased().contains(query)
            }
            .sorted { store.name($0).localizedCaseInsensitiveCompare(store.name($1)) == .orderedAscending }
        var out: [Letter] = []
        for c in list {
            let first = store.name(c).first.map { String($0).uppercased() } ?? "#"
            let key = first.rangeOfCharacter(from: .letters) != nil ? first : "#"
            if let i = out.firstIndex(where: { $0.id == key }) { out[i] = Letter(id: key, items: out[i].items + [c]) }
            else { out.append(Letter(id: key, items: [c])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Клиенты")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(Pal.fg2)
                TextField("", text: $q, prompt: Text("Поиск").foregroundColor(Pal.fg2))
                    .font(Typo.body(17)).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !q.isEmpty { Button { q = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Pal.fg3) } }
            }
            .padding(.horizontal, 14).frame(height: 44)
            .glassCapsule()
            .padding(.horizontal, 16)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.tutorOn && (!store.classes.isEmpty || !store.groups.isEmpty) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ChoiceChip(text: "Все", on: store.collectionFilter == "all") { store.collectionFilter = "all" }
                                ForEach(store.classes, id: \.self) { k in
                                    ChoiceChip(text: classTitle(k), on: store.collectionFilter == "class:" + k) { store.collectionFilter = "class:" + k }
                                }
                                ForEach(store.groups, id: \.self) { g in
                                    ChoiceChip(text: g, on: store.collectionFilter == "group:" + g) { store.collectionFilter = "group:" + g }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.top, 16)
                    }
                    if letters.isEmpty { EmptyNote(text: q.isEmpty ? "Клиентов пока нет" : "Ничего не нашлось") }
                    ForEach(letters) { l in
                        Cap(l.id).padding(.horizontal, 16)
                        VStack(spacing: 0) {
                            ForEach(Array(l.items.enumerated()), id: \.element.id) { i, c in
                                clientRow(c, first: i == 0)
                            }
                        }
                        .card()
                        .padding(.horizontal, 16)
                    }
                    Color.clear.frame(height: 32)
                }
            }
        }
        .screenBackground(store.wall)
    }

    private func clientRow(_ c: Contact, first: Bool) -> some View {
        let conv = store.mainConversation(of: c.id)
        let folder = store.folder(c.folderId)
        let sub: String = [folder?.name, conv.map { NetInfo.of($0.network).name }, c.classes.first.map { classTitle($0) }]
            .compactMap { $0 }.joined(separator: " · ")
        return Button { haptic(); store.open(.client(c.id)) } label: {
            GroupRow(first: first, sep: 74) {
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: store.name(c), hue: c.displayHue, url: c.avatar, size: 44)
                    if let conv { NetBadge(net: conv.network).scaleEffect(0.8).offset(x: 3, y: 3) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.name(c)).font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                    Text(sub).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg3)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

// MARK: - каналы (только просмотр: подключение — на сайте)

struct ChannelsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Каналы")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 0) {
                        if store.state.channels.isEmpty {
                            GroupRow(first: true) { Text("Пока ничего не подключено").foregroundStyle(Pal.fg2); Spacer() }
                        }
                        ForEach(Array(store.state.channels.enumerated()), id: \.element.id) { i, ch in
                            let n = NetInfo.of(ch.type)
                            let ok = ch.status == "connected"
                            GroupRow(first: i == 0, sep: 60) {
                                Image(systemName: n.symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(n.color))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(n.name).foregroundStyle(Pal.fg)
                                    Text(ch.name).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                Text(ok ? "Работает" : (ch.status == "error" ? "Ошибка" : "Ждёт"))
                                    .font(Typo.body(15)).foregroundStyle(ok ? Pal.green : (ch.status == "error" ? Pal.red : Pal.orange))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .card()
                    Foot("Переписки из этих мессенджеров приходят в «Чаты». Подключают и отключают каналы в кабинете на компьютере.")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .screenBackground(store.wall)
    }
}

// MARK: - шаблоны ответов

struct TemplatesView: View {
    @Environment(Store.self) private var store
    @State private var editing: Template?
    @State private var creating = false

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Шаблоны ответов") {
                CircleButton(system: "plus", iconSize: 18) { creating = true }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if store.state.templates.isEmpty {
                        VStack(spacing: 8) {
                            Text("Шаблонов пока нет").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
                            Text("Частые ответы — цены, адрес, реквизиты — сохраните один раз и вставляйте в чат через скрепку.")
                                .font(Typo.body(15)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center)
                            SheetPrimary(title: "Создать шаблон") { creating = true }.padding(.top, 8)
                        }
                        .padding(20).card()
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(store.state.templates.enumerated()), id: \.element.id) { i, t in
                                Button { editing = t } label: {
                                    GroupRow(first: i == 0) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(t.title).font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                                            Text(t.text).font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(2)
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg3)
                                    }
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RowPressStyle())
                            }
                        }
                        .card()
                        Foot("Шаблон вставляется в поле ввода: скрепка → «Шаблон».")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .screenBackground(store.wall)
        .sheet(item: $editing) { t in TemplateEditSheet(template: t) }
        .sheet(isPresented: $creating) { TemplateEditSheet(template: nil) }
    }
}

struct TemplateEditSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let template: Template?
    @State private var title = ""
    @State private var text = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FormLabel("Название")
                    FormField(placeholder: "Например, «Цены»", text: $title)
                    FormLabel("Текст")
                    TextField("", text: $text, prompt: Text("Что отправить клиенту").foregroundColor(Pal.fg3), axis: .vertical)
                        .font(Typo.body(17)).lineLimit(4...12)
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    SheetPrimary(title: template == nil ? "Создать" : "Сохранить",
                                 disabled: busy || title.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { save() }
                        .padding(.top, 24)
                    if let t = template {
                        Button {
                            Task { await store.act(["type": "removeTemplate", "id": t.id], ok: "Шаблон удалён"); dismiss() }
                        } label: {
                            Text("Удалить шаблон").font(Typo.body(17)).foregroundStyle(Pal.red).frame(maxWidth: .infinity).frame(height: 48)
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 32)
            }
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle(template == nil ? "Новый шаблон" : "Шаблон")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } }
            }
        }
        .presentationDetents([.large])
        .onAppear { if let t = template { title = t.title; text = t.text } }
    }

    private func save() {
        busy = true
        let t1 = String(title.trimmingCharacters(in: .whitespaces).prefix(60))
        let t2 = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        Task {
            let ok: Bool
            if let t = template {
                ok = await store.act(["type": "updateTemplate", "id": t.id, "title": t1, "text": t2], ok: "Шаблон сохранён")
            } else {
                ok = await store.act(["type": "addTemplate", "title": t1, "text": t2], ok: "Шаблон создан")
            }
            busy = false
            if ok { dismiss() }
        }
    }
}

// MARK: - уведомления

struct NotificationsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Уведомления")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Cap("Так выглядит уведомление").padding(.top, -16)
                    HStack(alignment: .top, spacing: 10) {
                        Image("BrandIcon").resizable().frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text("Sguardo").font(Typo.body(15, .semibold))
                                Spacer()
                                Text("сейчас").font(Typo.body(13)).foregroundStyle(Pal.fg2)
                            }
                            Text("Мария Козлова:").font(Typo.body(15, .semibold))
                            Text("Тогда записывайте меня на субботу").font(Typo.body(15))
                        }
                        .foregroundStyle(Pal.fg)
                    }
                    .padding(14)
                    .glassRect(22, .light)

                    Cap("Сообщения")
                    VStack(spacing: 0) {
                        ToggleRow(first: true, icon: "bell.fill", color: Pal.red, title: "Новые сообщения", subtitle: "пуш на этот телефон",
                                  isOn: Binding(get: { store.pushOn }, set: { store.setPush($0) }))
                    }
                    .card()
                    Foot("Если уведомления выключены в настройках iPhone, включите их там: Настройки → Sguardo → Уведомления.")

                    Cap("Оплаты и время")
                    VStack(spacing: 0) {
                        ToggleRow(first: true, icon: "moon.fill", color: Pal.indigo, title: "Тихие часы", subtitle: "23:00–08:00",
                                  isOn: Binding(get: { store.quietOn }, set: { store.setQuiet($0) }))
                    }
                    .card()
                    Foot("В тихие часы напоминания приходят без звука. О неоплаченном счёте Sguardo напомнит через сутки.")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .screenBackground(store.wall)
    }
}

// MARK: - оформление

struct AppearanceView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Оформление")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    preview
                    Cap("Цветовая тема")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Wall.themes, id: \.self) { w in
                                Button { haptic(); store.setWall(w) } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            Aurora(wall: w)
                                            VStack(alignment: .leading, spacing: 6) {
                                                Capsule().fill(Pal.bubIn).frame(width: 40, height: 9)
                                                Capsule().fill(Pal.bubOut).frame(width: 34, height: 9).frame(maxWidth: .infinity, alignment: .trailing)
                                                Capsule().fill(Pal.bubIn).frame(width: 30, height: 9)
                                            }
                                            .padding(10)
                                        }
                                        .frame(width: 78, height: 104)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(store.wall == w ? Pal.acc : Color.clear, lineWidth: 2.5))
                                        Text(w.title).font(Typo.body(13)).foregroundStyle(Pal.fg)
                                    }
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                        .padding(14)
                    }
                    .card()

                    Cap("Тема")
                    GlassSegment(items: [(ThemeMode.system, "Как в системе"), (ThemeMode.light, "Светлая"), (ThemeMode.dark, "Тёмная")],
                                 selection: Binding(get: { store.theme }, set: { store.setTheme($0) }))
                    Foot("«Как в системе» — тема меняется вместе с iPhone.")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .screenBackground(store.wall)
    }

    private var preview: some View {
        ZStack {
            Aurora(wall: store.wall)
            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Pal.acc).frame(width: 3)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Анна Соколова").font(Typo.body(13, .semibold)).foregroundStyle(Pal.acc)
                            Text("Есть окошко на субботу?").font(Typo.body(13)).foregroundStyle(Pal.fg)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text("Да, в 12:00 свободно").font(Typo.body(17)).foregroundStyle(Pal.fg)
                        Text("16:20").font(Typo.body(11)).foregroundStyle(Pal.fg2)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Pal.bubIn))
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text("Записываю вас 🙌").font(Typo.body(17)).foregroundStyle(Pal.onBubOut)
                    Text("16:21").font(Typo.body(11)).foregroundStyle(Pal.fg2)
                    DoubleCheck(size: 10).foregroundStyle(Pal.acc)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Pal.bubOut))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(16)
        }
        .frame(height: 170)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

// MARK: - конфиденциальность

struct DeviceSession: Codable, Identifiable, Hashable {
    let id: String
    let device: String?
    let userAgent: String?
    let ip: String?
    let lastSeenAt: String?
    let current: Bool?
}

private struct SessionsResponse: Codable { let items: [DeviceSession] }

struct PrivacyView: View {
    @Environment(Store.self) private var store
    @State private var sessions: [DeviceSession]?
    @State private var showDelete = false

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Конфиденциальность")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Cap("Вход").padding(.top, -16)
                    VStack(spacing: 0) {
                        ToggleRow(first: true, icon: "faceid", color: Pal.gray, title: "Вход по Face ID", subtitle: "При каждом открытии приложения",
                                  isOn: Binding(get: { store.faceOn }, set: { store.requestFace($0) }))
                    }
                    .card()

                    Cap("Устройства")
                    VStack(spacing: 0) {
                        if let list = sessions, !list.isEmpty {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                                GroupRow(first: i == 0, sep: 52) {
                                    Image(systemName: icon(s)).font(.system(size: 18)).foregroundStyle(Pal.fg2).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(s.device ?? "Устройство").foregroundStyle(Pal.fg).lineLimit(1)
                                        Text(s.current == true ? "Это устройство" : (parseISO(s.lastSeenAt).map { Fmt.when($0) } ?? "")).font(Typo.body(13)).foregroundStyle(Pal.fg2)
                                    }
                                    Spacer(minLength: 4)
                                    if s.current != true {
                                        Button("Завершить") { Task { await end(s.id) } }.font(Typo.body(15)).foregroundStyle(Pal.red)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        } else {
                            GroupRow(first: true, sep: 52) {
                                Image(systemName: "iphone").font(.system(size: 18)).foregroundStyle(Pal.fg2).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(UIDevice.current.name).foregroundStyle(Pal.fg)
                                    Text("Это устройство").font(Typo.body(13)).foregroundStyle(Pal.fg2)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        Button { Task { await end(nil) } } label: {
                            GroupRow { Text("Завершить другие сеансы").foregroundStyle(Pal.red); Spacer() }.contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                    }
                    .card()

                    Cap("ИИ")
                    VStack(spacing: 0) {
                        ToggleRow(first: true, icon: "sparkles", color: Pal.purple, title: "Перевод и расшифровка через ИИ",
                                  subtitle: "Текст и голосовые уходят ИИ-сервисам",
                                  isOn: Binding(get: { store.aiConsent == true }, set: { store.setAIConsent($0) }))
                    }
                    .card()
                    Foot("Для перевода и расшифровки текст сообщений и звук голосовых передаются сторонним ИИ-сервисам: Google (Gemini), DeepL, Groq, Cerebras, Mistral, OpenRouter, Anthropic. Выключить можно в любой момент.")

                    Cap("Аккаунт")
                    Button { showDelete = true } label: {
                        GroupRow(first: true) { Text("Удалить аккаунт").foregroundStyle(Pal.red); Spacer() }
                            .card().contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("delete-account")
                    Foot(store.user?.isOwner == false
                         ? "Удалится ваша учётная запись сотрудника. Кабинет останется у владельца."
                         : "Кабинет, переписки, клиенты и оплаты удалятся без возможности восстановления.")
                    Button { if let u = URL(string: "https://sguardo.ru/privacy") { UIApplication.shared.open(u) } } label: {
                        Text("Политика конфиденциальности").font(Typo.body(15)).foregroundStyle(Pal.acc).padding(.horizontal, 16).padding(.top, 16)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .screenBackground(store.wall)
        .sheet(isPresented: $showDelete) { DeleteSheet() }
        .task { await load() }
    }

    private func icon(_ s: DeviceSession) -> String {
        let t = ((s.device ?? "") + " " + (s.userAgent ?? "")).lowercased()
        if t.contains("iphone") || t.contains("android") || t.contains("mobile") { return "iphone" }
        if t.contains("ipad") { return "ipad" }
        return "laptopcomputer"
    }

    private func load() async {
        if store.fixture {
            sessions = [DeviceSession(id: "s1", device: "iPhone · Sguardo", userAgent: nil, ip: nil, lastSeenAt: nil, current: true),
                        DeviceSession(id: "s2", device: "MacBook Air · Safari", userAgent: nil, ip: nil, lastSeenAt: isoString(Date().addingTimeInterval(-86400)), current: false)]
            return
        }
        sessions = (try? await API.get(SessionsResponse.self, "/api/account/sessions/"))?.items
    }

    private func end(_ id: String?) async {
        if store.fixture { store.show(id == nil ? "Другие устройства вышли из кабинета" : "Сеанс завершён"); return }
        do {
            if let id {
                _ = try await API.send("DELETE", "/api/account/sessions/", query: [URLQueryItem(name: "id", value: id)])
                store.show("Сеанс завершён")
            } else {
                _ = try await API.send("DELETE", "/api/account/sessions/")
                store.show("Другие устройства вышли из кабинета")
            }
            await load()
        } catch { store.show(friendly(error), ok: false) }
    }
}

/// Устройства живут в «Конфиденциальности»; отдельный адрес — для ссылок.
struct DevicesView: View {
    var body: some View { PrivacyView() }
}
