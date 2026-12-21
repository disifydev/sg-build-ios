import SwiftUI
import Contacts

/// Карандаш в «Чатах»: написать новому человеку по @имени или номеру либо выбрать из контактов телефона.
struct NewChatSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var people: [BookPerson] = []
    /// кого и где сейчас ищем (крутилка на этой кнопке)
    @State private var busy: String?
    @State private var error: String?
    @FocusState private var focused: Bool

    /// Номер из строки: 11 цифр с восьмёрки — российский, меняем на 7.
    static func phone(_ s: String) -> String? {
        guard PhoneBook.looksLikePhone(s) else { return nil }
        var d = s.filter(\.isNumber)
        guard d.count >= 10 else { return nil }
        if d.count == 11, d.hasPrefix("8") { d = "7" + d.dropFirst() }
        if d.count == 10, d.hasPrefix("9"), !s.contains("+") { d = "7" + d }
        return "+" + d
    }

    /// @имя Telegram: латиница, цифры и «_», от 4 знаков; ссылка t.me/имя тоже подходит.
    static func username(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces)
        for p in ["https://t.me/", "http://t.me/", "t.me/", "@"] where t.lowercased().hasPrefix(p) { t = String(t.dropFirst(p.count)); break }
        guard (4...32).contains(t.count), t.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) != nil else { return nil }
        return t
    }

    private var filtered: [BookPerson] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return people }
        let digits = q.filter(\.isNumber)
        return people.filter { $0.name.lowercased().contains(q) || (digits.count >= 3 && $0.phone.filter(\.isNumber).contains(digits)) }
    }

    private func connected(_ type: String) -> Bool {
        store.state.channels.contains { $0.type == type && $0.status == "connected" && ($0.mode == nil || $0.mode == (type == "telegram" ? "mtproto" : "qr")) }
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Text("Новый чат").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(Pal.fg).frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .buttonStyle(PressStyle()).glass(.light, in: Circle(), interactive: true)
                    .accessibilityLabel("Закрыть")
                    Spacer()
                }
            }
            .padding(.top, 14)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Pal.fg2)
                TextField("", text: $query, prompt: Text("Имя, номер или @имя в Telegram").foregroundColor(Pal.fg2))
                    .font(Typo.body(17)).foregroundStyle(Pal.fg)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused)
                    .onChange(of: query) { _, _ in error = nil }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(Capsule().fill(Pal.fill))
            if let error {
                Text(error).font(Typo.body(14)).foregroundStyle(Pal.danger).multilineTextAlignment(.center).transition(.opacity)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let p = Self.phone(query) {
                        personRow(BookPerson(id: "typed", name: p, phone: p), typed: true)
                    } else if let u = Self.username(query) {
                        HStack(spacing: 12) {
                            Avatar(name: u, hue: Double(stableHash(u)), url: nil, size: 44)
                            Text("@" + u).font(Typo.body(16, .medium)).foregroundStyle(Pal.fg).lineLimit(1)
                            Spacer(minLength: 0)
                            netButton("telegram", key: "typed-telegram") { await store.startChat(network: "telegram", username: u) }
                        }
                        .frame(minHeight: 60)
                    }
                    if store.bookAccess != true && !store.fixture {
                        Button {
                            PhoneBook.request { ok in store.refreshBook(); if ok { load() } else { error = "Доступ к контактам можно включить в Настройках iPhone" } }
                        } label: {
                            Label("Показать контакты телефона", systemImage: "person.crop.circle").font(Typo.body(16, .semibold)).foregroundStyle(Pal.acc)
                                .frame(maxWidth: .infinity).frame(height: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                    }
                    ForEach(filtered) { personRow($0) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, 16)
        .background(Pal.page.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .animation(Springs.ios, value: error)
        .onAppear { load(); focused = !store.fixture }
    }

    private func personRow(_ p: BookPerson, typed: Bool = false) -> some View {
        HStack(spacing: 12) {
            Avatar(name: p.name, hue: Double(stableHash(p.name)), url: nil, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(Typo.body(16, .medium)).foregroundStyle(Pal.fg).lineLimit(1)
                if !typed { Text(p.phone).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1) }
            }
            Spacer(minLength: 0)
            ForEach(["telegram", "whatsapp"], id: \.self) { n in
                netButton(n, key: p.id + "-" + n) { await store.startChat(network: n, phone: Self.phone(p.phone) ?? p.phone, name: typed ? nil : p.name) }
            }
        }
        .frame(minHeight: 60)
        .overlay(alignment: .bottom) { Rectangle().fill(Pal.line).frame(height: 0.5).padding(.leading, 56) }
    }

    private func netButton(_ net: String, key: String, run: @escaping () async -> String?) -> some View {
        let on = connected(net)
        return Button {
            guard busy == nil else { return }
            guard on else { error = NetInfo.of(net).name + " не подключён"; return }
            haptic()
            focused = false
            busy = key
            Task {
                let e = await run()
                busy = nil
                if let e { error = e } else { dismiss() }
            }
        } label: {
            ZStack {
                if busy == key { ProgressView() } else { NetLogo(net: net, size: 26).opacity(on ? 1 : 0.35) }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Написать в " + NetInfo.of(net).name)
    }

    private func load() {
        if store.fixture {
            people = [BookPerson(id: "1", name: "Анна Петрова", phone: "+7 900 000-00-01"), BookPerson(id: "2", name: "Борис Иванов", phone: "8 900 000-00-02")]
            return
        }
        guard PhoneBook.authorized else { return }
        Task { people = await Task.detached { PhoneBook.loadPeople() }.value }
    }
}

struct BookPerson: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let phone: String
}

extension PhoneBook {
    /// Контакты с номерами по алфавиту (читается в фоне).
    static func loadPeople() -> [BookPerson] {
        guard authorized else { return [] }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        var out: [BookPerson] = []
        var seen = Set<String>()
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            var name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            if name.isEmpty { name = c.organizationName }
            guard !name.isEmpty else { return }
            for (i, p) in c.phoneNumbers.enumerated() {
                let n = p.value.stringValue
                guard key(n).count >= 7, seen.insert(key(n)).inserted else { continue }
                out.append(BookPerson(id: c.identifier + "-\(i)", name: name, phone: n))
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
