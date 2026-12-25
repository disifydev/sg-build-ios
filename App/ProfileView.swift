import SwiftUI

/// «Ещё» по макету iOS 26: профиль, клиенты и партнёры, настройки работы, переключатели, оформление и защита, выход.
/// Тарифа, подключения соцсетей, рассылок и звонков в приложении нет (правила App Store).
struct ProfileView: View {
    @Environment(Store.self) private var store
    @State private var confirmLogout = false
    @State private var modules: CabinetModules.Flags?

    var body: some View {
        let user = store.user
        let version: String = appVersion()
        let owner = user?.isOwner == true
        let displayName: String = {
            if let n = user?.name, !n.isEmpty { return n }
            if let n = store.account?.name, !n.isEmpty { return n }
            return "Мой кабинет"
        }()
        let place: String = {
            if let w = store.account?.workspaceName, !w.isEmpty { return w }
            return user?.email ?? ""
        }()
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { haptic(); store.open(.privacy) } label: {
                    HStack(spacing: 14) {
                        Avatar(name: displayName, hue: 190, url: nil, size: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName).font(Typo.body(20, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                            Text(place + " · " + (owner ? "владелец" : "сотрудник"))
                                .font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(icon: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg3)
                    }
                    .padding(16)
                    .card()
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .padding(.top, 8)

                VStack(spacing: 0) {
                    NavRow(first: true, icon: "person.2.fill", color: Pal.blue, title: "Клиенты", value: "\(store.state.contacts.count)") { store.open(.clients) }
                    if canSeePartners {
                        NavRow(icon: "chart.line.uptrend.xyaxis", color: Pal.pink, title: "Партнёры") { store.open(.partners) }
                    }
                    if owner {
                        NavRow(icon: "person.crop.rectangle.stack.fill", color: Pal.indigo, title: "Сотрудники", value: "\(max(1, store.state.team.count))") { store.open(.staff) }
                    }
                }
                .card().padding(.top, 24)

                VStack(spacing: 0) {
                    NavRow(first: true, icon: "bell.fill", color: Pal.red, title: "Уведомления") { store.open(.notifications) }
                    NavRow(icon: "link", color: Pal.indigo, title: "Каналы", value: "\(store.state.channels.count)") { store.open(.channels) }
                    NavRow(icon: "creditcard.fill", color: Pal.green, title: "Реквизиты и услуги", value: "\(PayBook.shared.methods.count)") { store.open(.billing) }
                    NavRow(icon: "text.bubble.fill", color: Pal.orange, title: "Шаблоны ответов", value: "\(store.state.templates.count)") { store.open(.templates) }
                    NavRow(icon: "folder.fill", color: Pal.cyan, title: "Папки", value: "\(store.folders.count)") { store.open(.folders) }
                    if store.tutorOn {
                        NavRow(icon: "graduationcap.fill", color: Pal.purple, title: "Классы и типы встреч", value: classesSummary) { store.open(.lists) }
                    }
                }
                .card().padding(.top, 24)

                VStack(spacing: 0) {
                    ToggleRow(first: true, icon: "graduationcap.fill", color: Pal.purple, title: "Для репетиторов",
                              isOn: Binding(get: { store.tutorOn }, set: { store.setTutor($0) }))
                    ToggleRow(icon: "person.crop.circle.fill", color: Pal.green, title: "Имена из контактов",
                              isOn: Binding(get: { store.contactsOn && store.bookAccess != false }, set: { on in
                                  if store.bookAccess == false, let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } else { store.setContactsOn(on) }
                              }))
                }
                .card().padding(.top, 24)
                Text("Функции для репетиторов: классы, группы и предметы, фильтр «Все классы» в чатах. Имена из контактов — для номеров WhatsApp и MAX.")
                    .font(Typo.body(13)).foregroundStyle(Pal.fg2).padding(.horizontal, 16).padding(.top, 8)

                VStack(spacing: 0) {
                    NavRow(first: true, icon: "paintpalette.fill", color: Pal.pink, title: "Оформление", value: themeName) { store.open(.appearance) }
                    NavRow(icon: "lock.shield.fill", color: Pal.gray, title: "Конфиденциальность") { store.open(.privacy) }
                }
                .card().padding(.top, 24)

                RelayCard().padding(.top, 24)

                VStack(spacing: 0) {
                    NavRow(first: true, icon: "questionmark.circle.fill", color: Pal.blue, title: "Помощь") {
                        if let u = URL(string: "https://sguardo.ru/help") { UIApplication.shared.open(u) }
                    }
                    NavRow(icon: "info.circle.fill", color: Pal.gray, title: "О приложении", value: version, chevron: false) {}
                }
                .card().padding(.top, 24)

                Button { confirmLogout = true } label: {
                    Text("Выйти").font(Typo.body(17)).foregroundStyle(Pal.red)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .card()
                }
                .buttonStyle(PressStyle())
                .padding(.top, 24)

                Text("Sguardo для iPhone · \(version)")
                    .font(Typo.body(13)).foregroundStyle(Pal.fg2)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                if let e = store.lastError {
                    Text("Связь: \(e)").font(Typo.body(12)).foregroundStyle(Pal.danger).frame(maxWidth: .infinity).padding(.top, 4)
                }
                Color.clear.frame(height: 24)
            }
            .padding(.horizontal, 16)
        }
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-bottom") ? .bottom : .top)
        .refreshable { await store.loadState(force: true); await store.loadAccount() }
        .screenBackground(store.wall)
        .tabHeader { TabHeader(title: "Ещё") }
        .confirmationDialog("Выйти из кабинета на этом телефоне?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) { Task { await store.logout() } }
            Button("Отмена", role: .cancel) {}
        }
        .task {
            if store.account == nil { await store.loadAccount() }
            if !store.fixture { modules = try? await API.get(CabinetModules.self, "/api/me/modules/").modules }
        }
    }

    private var themeName: String {
        switch store.theme {
        case .system: return "Как в системе"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    private var canSeePartners: Bool { store.fixture || modules?.partners == true || store.user?.features?.partners == true }

    private var classesSummary: String {
        let c = store.classes.count, g = store.groups.count
        if c == 0 && g == 0 { return "" }
        return "\(c + g)"
    }
}

/// Переключатель прокси. Один и тот же в «Ещё» и на пустом экране чатов, когда связи нет.
struct RelayCard: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ToggleRow(first: true, icon: "globe", color: Pal.blue, title: "Прокси",
                      isOn: Binding(get: { store.relayOn }, set: { store.setRelay($0) }))
                .card()
                .accessibilityIdentifier("relay-toggle")
            Text("Включи, если Sguardo не загружается или пишет «Сервер долго не отвечает». Связь пойдёт через сервер в Москве, переписка остаётся зашифрованной.")
                .font(Typo.body(13)).foregroundStyle(Pal.fg2).padding(.horizontal, 16)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }
}

func appVersion() -> String {
    let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
    let short: String = info["CFBundleShortVersionString"] as? String ?? "1.0"
    let build: String = info["CFBundleVersion"] as? String ?? "1"
    return "\(short) (\(build))"
}

struct FoldersView: View {
    @Environment(Store.self) private var store
    /// открыто листом из чатов: закрываем лист, а не переходим по вкладкам
    var onClose: (() -> Void)? = nil
    private func close() { editingName = nil; if let onClose { onClose() } else { store.pop() } }
    @State private var names: [String: String] = [:]
    @State private var showLabel = false
    @State private var deleting: Folder?
    @State private var removingLabel: String?
    /// поле названия, в котором сейчас курсор: ушли из него — название сохраняется
    @FocusState private var editingName: String?

    private func askRemove(_ l: String) {
        let used = store.state.contacts.contains { ($0.tags ?? []).contains(l) }
        if used { removingLabel = l } else { store.removeExtraLabel(l); store.show("Метка «\(l)» удалена") }
    }

    /// Снять метку со всех клиентов (по одному действию на клиента) и из списка приложения.
    private func removeEverywhere(_ l: String) async {
        let owners = store.state.contacts.filter { ($0.tags ?? []).contains(l) }
        var failed = 0
        for c in owners {
            let tags: [String] = (c.tags ?? []).filter { $0 != l }
            let ok = await store.act(["type": "updateContact", "contactId": c.id, "tags": tags])
            if !ok { failed += 1 }
        }
        store.removeExtraLabel(l)
        if failed == 0 { store.show("Метка «\(l)» снята у \(owners.count) клиентов") }
    }

    var body: some View {
        let owner = store.user?.isOwner == true
        VStack(spacing: 0) {
            HStack {
                CircleButton(system: onClose == nil ? "chevron.left" : "xmark", iconSize: 18) { close() }
                Spacer()
                Button { close() } label: {
                    Text("Готово").font(Typo.body(15, .semibold)).padding(.horizontal, 16).frame(height: 40).primaryFill(20)
                }
                .buttonStyle(PressStyle())
            }
            .padding(.horizontal, 16).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Папки").font(Typo.display(30)).tracking(-0.9).foregroundStyle(Pal.fg).padding(.horizontal, 4).padding(.top, 14)
                    Text(owner ? "Папка — этап сделки, у клиента она одна. Нажми на название, чтобы переименовать." : "Папки настраивает владелец кабинета.")
                        .font(Typo.body(15)).foregroundStyle(Pal.fg2).lineSpacing(3).padding(.horizontal, 4).padding(.top, 8)
                    Cap("Мои папки")
                    VStack(spacing: 0) {
                        ForEach(Array(store.folders.enumerated()), id: \.element.id) { i, f in
                            GroupRow(first: i == 0) {
                                Button { cycleColor(f) } label: {
                                    Circle().fill(Color(css: f.color)).frame(width: 22, height: 22)
                                }
                                .disabled(!owner)
                                TextField("", text: Binding(get: { names[f.id] ?? f.name }, set: { names[f.id] = String($0.prefix(60)) }),
                                          prompt: Text("Название папки").foregroundColor(Pal.fg3))
                                    .font(Typo.body(16)).foregroundStyle(Pal.fg)
                                    .disabled(!owner)
                                    .submitLabel(.done)
                                    .focused($editingName, equals: f.id)
                                    .onSubmit { commit(f); editingName = nil }
                                Text("\(store.state.contacts.filter { $0.folderId == f.id }.count)").font(Typo.body(14)).foregroundStyle(Pal.fg2)
                                if owner {
                                    Button { editingName = f.id } label: {
                                        Image(icon: "pencil").font(.system(size: 15, weight: .semibold)).frame(width: 30, height: 30)
                                    }
                                    .foregroundStyle(editingName == f.id ? Pal.acc : Pal.fg.opacity(0.7))
                                    .accessibilityLabel("Переименовать «\(f.name)»")
                                    Button { Task { await store.act(["type": "moveFolder", "id": f.id, "dir": -1]) } } label: {
                                        Image(icon: "chevron.up").font(.system(size: 15, weight: .semibold)).frame(width: 30, height: 30)
                                    }
                                    .foregroundStyle(Pal.fg.opacity(i == 0 ? 0.2 : 0.7))
                                    .disabled(i == 0)
                                    Button { deleting = f } label: {
                                        Image(icon: "xmark").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30)
                                    }
                                    .foregroundStyle(Pal.fg.opacity(0.55))
                                }
                            }
                        }
                        if owner {
                            Button {
                                Task {
                                    let before = Set(store.folders.map(\.id))
                                    if await store.act(["type": "addFolder", "name": "Новая папка", "color": "#B9A9DE"], ok: "Папка добавлена — впиши название"),
                                       let added = store.folders.first(where: { !before.contains($0.id) }) {
                                        names[added.id] = ""
                                        editingName = added.id
                                    }
                                }
                            } label: {
                                GroupRow {
                                    Image(icon: "plus").font(.system(size: 17, weight: .semibold))
                                    Text("Новая папка").font(Typo.body(16, .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Pal.acc).contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                    }
                    .glassRect(24)
                    .buttonStyle(PressStyle())

                    Cap("Метки")
                    FlowLayout(spacing: 8) {
                        ForEach(store.labels.filter { tagIcon($0) == nil }, id: \.self) { l in
                            HStack(spacing: 4) {
                                Text(l).font(Typo.body(13, .semibold))
                                Button { askRemove(l) } label: { Image(icon: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 20, height: 20) }
                                    .accessibilityLabel("Удалить метку \(l)")
                            }
                            .foregroundStyle(Pal.ink)
                            .padding(.leading, 14).padding(.trailing, 6)
                            .frame(height: 32)
                            .background(Capsule().fill(labelColor(l)))
                        }
                        Button { showLabel = true } label: {
                            Text("+ Метка").font(Typo.body(13, .semibold)).foregroundStyle(Pal.fg)
                                .padding(.horizontal, 14).frame(height: 32)
                                .overlay(Capsule().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Pal.fg.opacity(0.4)))
                        }
                        .buttonStyle(PressStyle())
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassRect(24)
                    Text("Снять метку с одного клиента — крестик на метке в чате или нажатие в карточке. Крестик здесь удаляет метку у всех клиентов.")
                        .font(Typo.body(13)).foregroundStyle(Pal.fg3).lineSpacing(3).padding(.horizontal, 16).padding(.top, 8)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
        }
        .screenBackground(store.wall)
        // название сохраняется, как только ушли из поля (другая строка, «Готово», смахнули лист)
        .onChange(of: editingName) { old, _ in
            if let old, let f = store.folders.first(where: { $0.id == old }) { commit(f) }
        }
        .onDisappear { commitNames() }
        .sheet(isPresented: $showLabel) { LabelSheet(contactId: nil) }
        .confirmationDialog("Удалить метку «\(removingLabel ?? "")» у всех клиентов?", isPresented: Binding(get: { removingLabel != nil }, set: { if !$0 { removingLabel = nil } }), titleVisibility: .visible) {
            if let l = removingLabel {
                Button("Удалить у всех", role: .destructive) {
                    removingLabel = nil
                    Task { await removeEverywhere(l) }
                }
            }
            Button("Отмена", role: .cancel) { removingLabel = nil }
        }
        .confirmationDialog("Удалить папку «\(deleting?.name ?? "")»?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let f = deleting, let to = store.folders.first(where: { $0.id != f.id }) {
                Button("Удалить, клиентов — в «\(to.name)»", role: .destructive) {
                    Task { await store.act(["type": "removeFolder", "id": f.id, "moveTo": to.id], ok: "Папка удалена, клиенты — в «\(to.name)»") }
                    deleting = nil
                }
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        }
    }

    private func commit(_ f: Folder) {
        guard let n = names[f.id]?.trimmingCharacters(in: .whitespaces), !n.isEmpty, n != f.name else {
            // пустое поле — вернуть прежнее название
            if names[f.id]?.trimmingCharacters(in: .whitespaces).isEmpty == true { names[f.id] = nil }
            return
        }
        Task {
            if await store.act(["type": "updateFolder", "id": f.id, "name": String(n.prefix(60))], ok: "Папка «\(n)»") {
                names[f.id] = nil
            }
        }
    }

    private func commitNames() {
        for f in store.folders { commit(f) }
    }

    private func cycleColor(_ f: Folder) {
        let pal = Pal.folderHex
        let i = pal.firstIndex(of: (f.color ?? "").uppercased()) ?? -1
        let next = pal[(i + 1) % pal.count]
        Task { await store.act(["type": "updateFolder", "id": f.id, "color": next]) }
    }
}
