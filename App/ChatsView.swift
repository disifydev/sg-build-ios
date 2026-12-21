import SwiftUI

/// Список чатов по макету v22: «Изм.» (папки или чаты), заголовок по центру, сети справа, поиск,
/// полоса «Все · Ждут ответа · папки», у репетиторов — полоса классов.
struct ChatsView: View {
    @Environment(Store.self) private var store
    /// фильтр: all, сеть (telegram) или один аккаунт «ch:<id>» — когда у сети несколько аккаунтов (два Telegram). Запоминается.
    @AppStorage("chatsNet") private var net = "all"
    @State private var q = ""
    @State private var folderSheetFor: String?
    @State private var showArchive = false
    @State private var showFolders = false
    @State private var newChat = false
    @State private var found: [SearchItem] = []
    @State private var deleting: Conversation?
    @State private var deletingMany = false
    /// Системный фильтр: all / waiting (папка — в store.chatFolder).
    @State private var quick = "all"
    /// переименование папки из полосы (долгое нажатие на папку)
    @State private var renamingFolder: Folder?
    @State private var folderName = ""

    private func matches(_ c: Conversation, query: String) -> Bool {
        let contact: Contact? = store.contact(c.contactId)
        if c.isArchived { return false }
        if store.chatFolder != "all" && contact?.folderId != store.chatFolder { return false }
        if quick == "waiting" && !waits(c) { return false }
        if !netMatches(c) { return false }
        if store.tutorOn && !store.matchesCollection(contact) { return false }
        if query.isEmpty { return true }
        var parts: [String] = [store.name(contact), contact?.name ?? "", contact?.handle ?? "", contact?.phone ?? ""]
        parts.append(contentsOf: c.messages.map { $0.body })
        let hay: String = parts.joined(separator: " ").lowercased()
        return hay.contains(query)
    }

    /// Ждёт ответа: последнее слово за клиентом или есть непрочитанное.
    private func waits(_ c: Conversation) -> Bool { c.last?.isOut == false || c.unread > 0 }

    private var rows: [Conversation] {
        let query: String = q.trimmingCharacters(in: .whitespaces).lowercased()
        var list: [Conversation] = store.state.conversations.filter { matches($0, query: query) }
        list.sort { (a: Conversation, b: Conversation) -> Bool in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.isPinned && a.pinnedAt != b.pinnedAt { return a.pinnedAt > b.pinnedAt }
            return lastDate(a) > lastDate(b)
        }
        return list
    }

    private var archived: [Conversation] {
        store.state.conversations.filter { $0.isArchived }.sorted { lastDate($0) > lastDate($1) }
    }

    /// Таб-бар прячется в режиме выбора и в открытой переписке или карточке клиента.
    private var hideTabBar: Bool {
        if store.chatSelecting { return true }
        switch store.chatsPath.last {
        case .chat?, .client?: return true
        default: return false
        }
    }

    private func lastDate(_ c: Conversation) -> Date { c.last?.date ?? store.contact(c.contactId)?.first ?? .distantPast }

    private var title: String {
        guard store.chatSelecting else { return "Чаты" }
        let n: Int = store.chatSelected.count
        return n == 0 ? "Выберите чаты" : "Выбрано: \(n)"
    }

    /// Сети, в которых у кабинета есть чаты (для меню справа).
    private var nets: [String] {
        var seen: [String] = []
        for c in store.state.conversations where !seen.contains(c.network) { seen.append(c.network) }
        return seen
    }

    /// Аккаунты сети, по которым есть чаты (например, два Telegram) — в меню их можно выбрать по отдельности.
    private func accounts(_ network: String) -> [Channel] {
        let used = Set(store.state.conversations.filter { $0.network == network }.compactMap(\.channelId))
        return store.state.channels.filter { used.contains($0.id) }
    }

    private func netMatches(_ c: Conversation) -> Bool {
        if net == "all" { return true }
        if net.hasPrefix("ch:") {
            let id = String(net.dropFirst(3))
            // аккаунт отключили — запомненный фильтр не должен прятать все чаты
            if !store.state.channels.contains(where: { $0.id == id }) { return true }
            return c.channelId == id
        }
        return c.network == net
    }

    /// Сеть выбранного фильтра (для логотипа) и подпись: «Все», «Telegram» или имя аккаунта.
    private var netNetwork: String {
        if net.hasPrefix("ch:") { let id = String(net.dropFirst(3)); return store.state.channels.first { $0.id == id }?.type ?? "telegram" }
        return net
    }
    private var netTitle: String {
        if net == "all" { return "Все" }
        if net.hasPrefix("ch:") { let id = String(net.dropFirst(3)); return store.state.channels.first { $0.id == id }?.name ?? "Аккаунт" }
        return NetInfo.of(net).name
    }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            header
            search
            folderStrip
            if store.tutorOn && (!store.classes.isEmpty || !store.groups.isEmpty) && !store.chatSelecting { classStrip }
            list
        }
        .background(Pal.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(hideTabBar ? .hidden : .automatic, for: .tabBar)
        .overlay(alignment: .bottom) {
            if store.chatSelecting {
                SelectionBar(onDelete: { deletingMany = true })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: Binding(get: { folderSheetFor.map(IDBox.init) }, set: { folderSheetFor = $0?.id })) { box in
            FolderSheet(contactId: box.id)
        }
        // «Изменить папки» открывается листом поверх чатов: закрыл и остался в чатах
        .sheet(isPresented: $showFolders) {
            FoldersView(onClose: { showFolders = false })
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $newChat) { NewChatSheet() }
        .sheet(isPresented: $store.chatBatchFolderSheet) {
            BatchFolderSheet(convIds: store.chatSelected)
        }
        .alert("Название папки", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
            TextField("Название", text: $folderName)
            Button("Сохранить") {
                let n = folderName.trimmingCharacters(in: .whitespaces)
                if let f = renamingFolder, !n.isEmpty, n != f.name {
                    Task { await store.act(["type": "updateFolder", "id": f.id, "name": String(n.prefix(60))], ok: "Папка «\(n)»") }
                }
                renamingFolder = nil
            }
            Button("Отмена", role: .cancel) { renamingFolder = nil }
        }
        .confirmationDialog("Удалить " + ruCount(store.chatSelected.count, "чат", "чата", "чатов") + "?", isPresented: $deletingMany, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                let ids = Array(store.chatSelected)
                store.stopSelecting()
                Task { for id in ids { await store.deleteChat(id, everyone: false) } }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Клиенты и переписка пропадут из Sguardo. Вернуть будет нельзя.")
        }
        .task(id: q) {
            let t = q.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2 else { found = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let r = await store.search(t)
            withAnimation(.easeOut(duration: 0.2)) { found = Array(r.prefix(15)) }
        }
        .chatDeleteDialog($deleting)
        .onChange(of: store.chatFolder, initial: true) { _, f in
            // «Показать всех» на сводке открывает список на «Ждут ответа»
            if f == "waiting" { quick = "waiting"; store.chatFolder = "all" }
        }
        #if DEBUG
        .onAppear {
            let a = ProcessInfo.processInfo.arguments
            if a.contains("-newchat") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { newChat = true } }
            if a.contains("-quick-waiting") { quick = "waiting" }
        }
        #endif
    }

    // MARK: шапка

    @ViewBuilder private var header: some View {
        if store.chatSelecting { selectHeader } else { normalHeader }
    }

    private var normalHeader: some View {
        TabHeader(title: title, subtitle: headerLine) {
            HStack(spacing: 8) {
                Menu {
                    Button { showFolders = true } label: { Label("Изменить папки", systemImage: "folder.badge.gearshape") }
                    Button { store.startSelecting() } label: { Label("Изменить чаты", systemImage: "checkmark.circle") }
                    if !archived.isEmpty {
                        Button { store.open(.archive) } label: { Label("Архив", systemImage: "archivebox") }
                    }
                } label: {
                    GlassIcon(system: "ellipsis")
                }
                .accessibilityLabel("Папки, выбор чатов, архив")
                .accessibilityIdentifier("chats-edit")
                Menu {
                    Button { haptic(); net = "all" } label: { Label("Все сети", systemImage: net == "all" ? "checkmark" : "circle.grid.2x2") }
                    ForEach(nets, id: \.self) { n in
                        let accs = accounts(n)
                        if accs.count > 1 {
                            // несколько аккаунтов одной сети: «все аккаунты» и каждый отдельно — переключение как в Telegram
                            Section(NetInfo.of(n).name) {
                                Button { haptic(); net = n } label: {
                                    if net == n { Label("Все аккаунты", systemImage: "checkmark") } else { Text("Все аккаунты") }
                                }
                                ForEach(accs) { ch in
                                    Button { haptic(); net = "ch:" + ch.id } label: {
                                        if net == "ch:" + ch.id { Label(ch.name, systemImage: "checkmark") } else { Text(ch.name) }
                                    }
                                }
                            }
                        } else {
                            Button { haptic(); net = n } label: {
                                if net == n { Label(NetInfo.of(n).name, systemImage: "checkmark") } else { Text(NetInfo.of(n).name) }
                            }
                        }
                    }
                } label: {
                    ZStack {
                        if net == "all" {
                            HStack(spacing: -4) {
                                Circle().fill(Color(hex: 0x2AABEE)).frame(width: 12, height: 12)
                                Circle().fill(Color(hex: 0x25D366)).frame(width: 12, height: 12)
                            }
                        } else {
                            NetLogo(net: netNetwork, size: 22)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .glass(.light, in: Circle(), interactive: true)
                }
                .accessibilityLabel("Сеть: " + netTitle)
                Button { haptic(); newChat = true } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 18, weight: .semibold)).foregroundStyle(Pal.onAcc)
                        .frame(width: 44, height: 44).background(Circle().fill(Pal.acc)).contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Новый чат")
                .accessibilityIdentifier("chats-new")
            }
        }
    }

    /// Под заголовком: выбранная сеть или сколько непрочитанных.
    private var headerLine: String? {
        if net != "all" { return netTitle }
        let n = store.totalUnread
        return n > 0 ? ruCount(n, "непрочитанное", "непрочитанных", "непрочитанных") : nil
    }

    private var selectHeader: some View {
        let visible: [String] = rows.map(\.id)
        let all: Bool = !visible.isEmpty && visible.allSatisfy { store.chatSelected.contains($0) }
        return ZStack {
            Text(title).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).contentTransition(.numericText())
            HStack(spacing: 8) {
                PillButton(action: { store.stopSelecting() }) { Text("Готово").font(Typo.body(17, .semibold)).foregroundStyle(Pal.acc) }
                Spacer()
                PillButton(action: {
                    withAnimation(.spring(response: 0.3)) {
                        if all { store.chatSelected.subtract(visible) } else { store.chatSelected.formUnion(visible) }
                    }
                }) {
                    Text(all ? "Снять" : "Все").font(Typo.body(17))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(Pal.fg2)
            TextField("", text: $q, prompt: Text("Поиск").foregroundColor(Pal.fg2))
                .font(Typo.body(17))
                .foregroundStyle(Pal.fg)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !q.isEmpty {
                Button { q = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Pal.fg3) }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Capsule().fill(Pal.fill))
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    // MARK: полосы фильтров

    private var folderStrip: some View {
        let base: [Conversation] = store.state.conversations.filter { !$0.isArchived && netMatches($0) }
        let waiting: Int = base.filter { waits($0) }.count
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    stripChip("Все", count: 0, on: quick == "all" && store.chatFolder == "all") { quick = "all"; store.chatFolder = "all" }
                        .id("all")
                    stripChip("Ждут ответа", count: waiting, on: quick == "waiting") { quick = "waiting"; store.chatFolder = "all" }
                        .id("waiting")
                    ForEach(store.folders) { f in
                        let n: Int = base.filter { $0.unread > 0 && store.contact($0.contactId)?.folderId == f.id }.count
                        stripChip(f.name, count: n, dot: Color(css: f.color), on: store.chatFolder == f.id) {
                            quick = "all"; store.chatFolder = f.id
                        }
                        .contextMenu {
                            if store.user?.isOwner == true {
                                Button { folderName = f.name; renamingFolder = f } label: { Label("Переименовать", systemImage: "pencil") }
                            }
                            Button { showFolders = true } label: { Label("Изменить папки", systemImage: "folder.badge.gearshape") }
                        }
                        .id(f.id)
                    }
                }
                .padding(3)
                .glassCapsule()
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .onChange(of: store.chatFolder) { _, id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: quick) { _, k in if k != "all" { withAnimation { proxy.scrollTo(k, anchor: .center) } } }
        }
        .padding(.top, 10)
    }

    /// Классы и группы — прямо во вкладке «Чаты» (функции репетитора).
    private var classStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                classChip("Все классы", key: "all")
                ForEach(store.classes, id: \.self) { k in classChip(classTitle(k), key: "class:" + k) }
                ForEach(store.groups, id: \.self) { g in classChip(g, key: "group:" + g) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .padding(.top, 8)
    }

    private func classChip(_ text: String, key: String) -> some View {
        let on: Bool = store.collectionFilter == key
        return Button {
            haptic()
            withAnimation(.spring(response: 0.3)) { store.collectionFilter = on && key != "all" ? "all" : key }
        } label: {
            Text(text).font(Typo.body(15, on ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(on ? Pal.onAcc : Pal.fg)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Capsule().fill(on ? Pal.acc : Pal.fill))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }

    private func stripChip(_ text: String, count: Int, dot: Color? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            haptic()
            withAnimation(.spring(response: 0.3)) { action() }
        } label: {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
                Text(text).font(Typo.body(15, on ? .semibold : .regular)).foregroundStyle(Pal.fg).lineLimit(1)
                if count > 0 { Text("\(count)").font(Typo.body(13, .semibold)).foregroundStyle(Pal.fg2).monospacedDigit() }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background { if on { Capsule().fill(Pal.card2).shadow(color: .black.opacity(0.1), radius: 3, y: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }

    // MARK: список

    private var emptyText: String {
        if store.state.conversations.isEmpty {
            return store.lastError ?? "Чатов пока нет. Подключите WhatsApp или Telegram в веб-версии — переписки появятся тут."
        }
        if !q.isEmpty { return "Ничего не нашли по запросу «\(q)»" }
        if quick == "waiting" { return "Все ответили, отличная работа" }
        return "В этой папке пока нет чатов. Перенесите сюда чаты долгим нажатием."
    }

    private var list: some View {
        let items = rows
        let selecting: Bool = store.chatSelecting
        let arch = archived
        return List {
            if showArchive && !arch.isEmpty && !selecting && q.isEmpty && store.chatFolder == "all" && quick == "all" {
                Button { store.open(.archive) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "archivebox.fill").font(.system(size: 22)).foregroundStyle(Pal.fg2)
                            .frame(width: 60, height: 60).background(Circle().fill(Pal.fill))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Архив").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
                            Text(arch.map { store.name(store.contact($0.contactId)) }.joined(separator: ", ")).font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            ForEach(items) { conv in
                ChatRow(conv: conv, selecting: selecting, selected: store.chatSelected.contains(conv.id))
                    .contextMenu { menu(conv) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if !selecting {
                            Button { store.togglePinUndoable(conv.id) } label: {
                                Label(conv.isPinned ? "Открепить" : "Закрепить", systemImage: conv.isPinned ? "pin.slash.fill" : "pin.fill")
                            }
                            .tint(Pal.green)
                            if conv.unread > 0 {
                                Button { store.markRead(conv.id) } label: { Label("Прочитано", systemImage: "checkmark.message.fill") }
                                    .tint(Pal.gray)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if !selecting { swipes(conv) }
                    }
            }
            if !found.isEmpty {
                Text("В СООБЩЕНИЯХ").font(Typo.body(13)).foregroundStyle(Pal.fg2)
                    .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                ForEach(found) { f in
                    Button { store.open(.chat(f.conversationId)) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "text.magnifyingglass").font(.system(size: 16)).foregroundStyle(Pal.acc)
                                .frame(width: 44, height: 44).background(Circle().fill(Pal.acc.opacity(0.12)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name ?? "Клиент").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                                Text(f.snippet ?? "").font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if let d = parseISO(f.at) { Text(Fmt.when(d)).font(Typo.body(15)).foregroundStyle(Pal.fg2) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                }
            }
            if items.isEmpty && found.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: q.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass").font(.system(size: 30)).foregroundStyle(Pal.fg3)
                    Text(emptyText).font(Typo.body(15)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 32)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 6, for: .scrollContent)
        .contentMargins(.bottom, selecting ? 96 : 24, for: .scrollContent)
        .refreshable {
            // как в Telegram: потянуть список вниз — открыть скрытый архив
            if !archived.isEmpty { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showArchive = true } }
            await store.loadState(force: true)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: items.map(\.id))
        .padding(.top, 6)
    }

    @ViewBuilder private func menu(_ conv: Conversation) -> some View {
        let isPinned: Bool = store.pinned.contains(conv.id)
        Button { store.togglePinUndoable(conv.id) } label: {
            Label(isPinned ? "Открепить" : "Закрепить сверху", systemImage: isPinned ? "pin.slash" : "pin")
        }
        Button { store.toggleMute(conv.id) } label: {
            Label(conv.isMuted ? "Включить звук" : "Без звука", systemImage: conv.isMuted ? "bell" : "bell.slash")
        }
        Button { store.toggleArchive(conv.id) } label: { Label("В архив", systemImage: "archivebox") }
        if conv.unread > 0 {
            Button { store.markRead(conv.id) } label: { Label("Прочитано", systemImage: "checkmark.message") }
        }
        if store.surveyOn {
            let sent = store.surveySent(conv.contactId)
            Button { Task { await store.toggleSurvey(conv.contactId) } } label: {
                Label(sent ? "Снять «Анкета отправлена»" : "Анкета отправлена", systemImage: sent ? "doc.badge.ellipsis" : "doc.text")
            }
        }
        Button { folderSheetFor = conv.contactId } label: { Label("Переложить в папку", systemImage: "folder") }
        if store.canRemoveFromFolder(conv.contactId) {
            let name: String = store.folder(store.contact(conv.contactId)?.folderId)?.name ?? "папки"
            Button { Task { await store.removeFromFolder(conv.contactId) } } label: {
                Label("Убрать из «\(name)»", systemImage: "folder.badge.minus")
            }
        }
        if !store.chatSelecting {
            Button { store.startSelecting(conv.id) } label: { Label("Выбрать несколько", systemImage: "checkmark.circle") }
        }
        Button { store.open(.client(conv.contactId)) } label: { Label("Карточка клиента", systemImage: "person.crop.circle") }
        Button(role: .destructive) { deleting = conv } label: { Label("Удалить чат", systemImage: "trash") }
    }

    /// Влево, как в макете: в архив (полный свайп), удалить, без звука; и папка, как просила владелица.
    @ViewBuilder private func swipes(_ conv: Conversation) -> some View {
        Button { store.toggleArchive(conv.id) } label: { Label("В архив", systemImage: "archivebox.fill") }
            .tint(Pal.gray)
        Button { deleting = conv } label: { Label("Удалить", systemImage: "trash.fill") }
            .tint(Pal.red)
        Button { store.toggleMute(conv.id) } label: {
            Label(conv.isMuted ? "Звук" : "Без звука", systemImage: conv.isMuted ? "bell.fill" : "bell.slash.fill")
        }
        .tint(Pal.orange)
        if store.chatFolder != "all" && store.canRemoveFromFolder(conv.contactId) {
            Button { Task { await store.removeFromFolder(conv.contactId) } } label: { Label("Убрать", systemImage: "folder.badge.minus") }
                .tint(Pal.indigo)
        }
        Button { folderSheetFor = conv.contactId } label: { Label("Папка", systemImage: "folder.fill") }
            .tint(Pal.blue)
    }
}

/// Панель групповых действий вместо таб-бара в режиме выбора: прочитать, закрепить, в папку, в архив, удалить.
struct SelectionBar: View {
    @Environment(Store.self) private var store
    var onDelete: () -> Void = {}

    var body: some View {
        let sel: Set<String> = store.chatSelected
        let ids: [String] = Array(sel)
        let none: Bool = sel.isEmpty
        let allPinned: Bool = !none && ids.allSatisfy { store.pinned.contains($0) }
        HStack(spacing: 2) {
            item("checkmark.message", "Прочитать", disabled: none) {
                store.stopSelecting()
                store.markReadMany(ids)
            }
            item(allPinned ? "pin.slash" : "pin", allPinned ? "Открепить" : "Закрепить", disabled: none) {
                store.stopSelecting()
                store.pinMany(ids)
            }
            item("folder", "В папку", disabled: none) {
                store.chatBatchFolderSheet = true
            }
            item("archivebox", "В архив", disabled: none) {
                store.stopSelecting()
                for id in ids { store.setFlag(id, "archived", true) }
                let st = store
                st.show("В архиве: " + ruCount(ids.count, "чат", "чата", "чатов"), undo: {
                    for id in ids { st.setFlag(id, "archived", false) }
                })
            }
            item("trash", "Удалить", disabled: none, tint: Pal.red) { onDelete() }
        }
        .padding(4)
        .frame(height: 64)
        .glass(.bar, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func item(_ icon: String, _ title: String, disabled: Bool, tint: Color = Pal.fg, action: @escaping () -> Void) -> some View {
        Button {
            haptic()
            action()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19)).frame(height: 24)
                Text(title).font(Typo.body(11, .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(tint.opacity(disabled ? 0.35 : 0.92))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(disabled)
    }
}

struct IDBox: Identifiable { let id: String }

struct ChatRow: View {
    @Environment(Store.self) private var store
    let conv: Conversation
    var selecting = false
    var selected = false

    var body: some View {
        let contact = store.contact(conv.contactId)
        let name = store.name(contact)
        let m = conv.last
        Button {
            if selecting {
                haptic()
                withAnimation(.spring(response: 0.25)) { store.toggleSelected(conv.id) }
            } else {
                store.open(.chat(conv.id))
            }
        } label: {
            HStack(spacing: 12) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 23))
                        .foregroundStyle(selected ? Pal.acc : Pal.fg3)
                        .transition(.scale.combined(with: .opacity))
                }
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: name, hue: contact?.displayHue ?? 200, url: contact?.avatar, size: 60)
                    NetBadge(net: conv.network).offset(x: 2, y: 2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(name).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                        if conv.isMuted {
                            Image(systemName: "speaker.slash.fill").font(.system(size: 11)).foregroundStyle(Pal.fg3)
                        }
                        if store.tutorOn, let k = contact?.classes.first {
                            Text(classTitle(k)).font(Typo.body(12, .semibold)).foregroundStyle(Pal.acc)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Pal.acc.opacity(0.12)))
                                .fixedSize()
                        }
                        if store.surveyOn, store.surveySent(conv.contactId) { SurveyBadge(compact: true) }
                        Spacer(minLength: 4)
                        if m?.isOut == true {
                            ReadTicks(read: m.map { ChatView.isRead($0, conv) } ?? false, size: 11).foregroundStyle(Pal.acc)
                        }
                        Text(Fmt.when(m?.date ?? contact?.first ?? Date())).font(Typo.body(14, conv.unread > 0 && !conv.isMuted ? .semibold : .regular))
                            .foregroundStyle(conv.unread > 0 && !conv.isMuted ? Pal.acc : Pal.fg2)
                    }
                    HStack(alignment: .top, spacing: 8) {
                        previewLine(m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if conv.unread > 0 {
                            Text("\(conv.unread)").font(Typo.body(14, .semibold)).monospacedDigit().contentTransition(.numericText()).foregroundStyle(conv.isMuted ? .white : Pal.onAcc)
                                .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
                                .background(Capsule().fill(conv.isMuted ? Pal.gray : Pal.acc))
                                .transition(.scale)
                        } else if conv.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 12)).foregroundStyle(Pal.fg3).rotationEffect(.degrees(45))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 76)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Pal.line).frame(height: 0.5).padding(.leading, selecting ? 123 : 88)
            }
            .background(selecting && selected ? Pal.acc.opacity(0.08) : (conv.isPinned ? Pal.fill.opacity(0.35) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier("chat-row")
    }
}

extension ChatRow {
    @ViewBuilder func previewLine(_ m: Message?) -> some View {
        if let t = store.typing[conv.id], Date().timeIntervalSince(t.at) < 5 {
            Text(t.kind == "recording" ? "записывает голосовое…" : "печатает…").font(Typo.body(15)).foregroundStyle(Pal.acc).lineLimit(1)
        } else if let d = store.drafts[conv.id], !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            (Text("Черновик: ").foregroundColor(Pal.red) + Text(d).foregroundColor(Pal.fg2)).font(Typo.body(15)).lineLimit(2)
        } else if let m, m.isOut {
            (Text("Вы: ").foregroundColor(Pal.fg) + Text(m.preview).foregroundColor(Pal.fg2)).font(Typo.body(15)).lineLimit(2)
        } else {
            Text(rowPreview(m)).font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(2)
        }
    }
}

/// Чип-меню «Классы и группы» в ряду фильтров.
struct CollectionMenu: View {
    @Environment(Store.self) private var store
    var body: some View {
        let f = store.collectionFilter
        let title: String = f == "all" ? "Классы" : (f.hasPrefix("class:") ? classTitle(String(f.dropFirst(6))) : String(f.dropFirst(6)))
        Menu {
            Button { store.collectionFilter = "all" } label: { Label("Все ученики", systemImage: f == "all" ? "checkmark" : "person.2") }
            if !store.classes.isEmpty {
                Section("Классы") {
                    ForEach(store.classes, id: \.self) { k in
                        Button { store.collectionFilter = "class:" + k } label: {
                            if f == "class:" + k { Label(classTitle(k), systemImage: "checkmark") } else { Text(classTitle(k)) }
                        }
                    }
                }
            }
            if !store.groups.isEmpty {
                Section("Группы") {
                    ForEach(store.groups, id: \.self) { g in
                        Button { store.collectionFilter = "group:" + g } label: {
                            if f == "group:" + g { Label(g, systemImage: "checkmark") } else { Text(g) }
                        }
                    }
                }
            }
            Divider()
            Button { store.open(.lists) } label: { Label("Настроить классы и группы", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "graduationcap").font(.system(size: 13, weight: .semibold))
                Text(title).font(Typo.body(14, .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(f == "all" ? Pal.fg : Pal.onAcc)
            .padding(.horizontal, 14).frame(height: 36)
            .background { if f != "all" { Capsule().fill(Pal.acc) } }
            .glassCapsule(interactive: true)
        }
    }
}

/// Вопрос перед удалением чата: в Telegram — «у меня и у собеседника» или «только у меня».
struct ChatDeleteDialog: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var target: Conversation?

    func body(content: Content) -> some View {
        let c = target
        let name = store.name(store.contact(c?.contactId))
        content.confirmationDialog("Удалить чат «\(name)»?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), titleVisibility: .visible) {
            if let c {
                if c.network == "telegram" || c.network == "whatsapp" {
                    Button("Удалить у меня и у собеседника", role: .destructive) { Task { await store.deleteChat(c.id, everyone: true) } }
                    Button("Удалить только у меня", role: .destructive) { Task { await store.deleteChat(c.id, everyone: false) } }
                } else {
                    Button("Удалить чат", role: .destructive) { Task { await store.deleteChat(c.id, everyone: false) } }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Клиент и переписка пропадут из Sguardo. Вернуть будет нельзя.")
        }
    }
}

extension View {
    func chatDeleteDialog(_ target: Binding<Conversation?>) -> some View { modifier(ChatDeleteDialog(target: target)) }
}

/// Архив: чаты, убранные из списка. Новые сообщения в них приходят без звука.
struct ArchiveView: View {
    @Environment(Store.self) private var store
    @State private var deleting: Conversation?

    var body: some View {
        let list = store.state.conversations.filter { $0.isArchived }.sorted { ($0.last?.at ?? "") > ($1.last?.at ?? "") }
        VStack(spacing: 0) {
            ScreenHeader(title: "Архив")
            List {
                if list.isEmpty {
                    EmptyNote(text: "Архив пуст. Смахни чат влево и нажми «В архив».")
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(list) { conv in
                    ChatRow(conv: conv)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { deleting = conv } label: { Label("Удалить", systemImage: "trash.fill") }.tint(Color(hex: 0xB3261E))
                            Button { store.toggleArchive(conv.id) } label: { Label("Вернуть", systemImage: "tray.and.arrow.up.fill") }.tint(Color(hex: 0x7E8B88))
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(Pal.bg.ignoresSafeArea())
        .chatDeleteDialog($deleting)
    }
}

func rowPreview(_ m: Message?) -> String {
    guard let m else { return "" }
    return m.isOut ? "Вы: " + m.preview : m.preview
}

struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Pal.fg.opacity(configuration.isPressed ? 0.06 : 0))
    }
}
