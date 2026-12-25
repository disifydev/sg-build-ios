import SwiftUI
import UIKit

// Вкладка «Оплаты», платёж, новая оплата, счёт в чат, «Реквизиты и услуги» (PAYMENTS-SPEC.md, макет opay/ios-*).

struct PaymentsView: View {
    @Environment(Store.self) private var store
    @State private var filter = "all"
    @State private var open: Deal?
    @State private var newPay = false
    @State private var invoice = false
    @State private var goalEdit = false
    @State private var goalText = ""

    private var deals: [Deal] {
        store.state.deals.filter { d in
            switch filter {
            case "paid": return d.status == "paid"
            case "wait": return d.status == "promised" && !store.isOverdue(d)
            case "late": return store.isOverdue(d)
            default: return true
            }
        }
        .sorted { $0.day > $1.day }
    }

    private struct DayGroup: Identifiable { let id: String; let title: String; let items: [Deal] }

    private var groups: [DayGroup] {
        var out: [DayGroup] = []
        let cal = Calendar.current
        for d in deals {
            let key = dayStamp(d.day)
            if let i = out.firstIndex(where: { $0.id == key }) {
                out[i] = DayGroup(id: key, title: out[i].title, items: out[i].items + [d])
            } else {
                let t: String = cal.isDateInToday(d.day) ? "Сегодня" : (cal.isDateInYesterday(d.day) ? "Вчера" : Fmt.dayLong(d.day) + ".")
                out.append(DayGroup(id: key, title: t, items: [d]))
            }
        }
        return out
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                summaryCard
                GlassSegment(items: [("all", "Все"), ("paid", "Оплачены"), ("wait", "Ждём"), ("late", "Просрочены")], selection: $filter)
                    .padding(.top, 16)
                if groups.isEmpty {
                    VStack(spacing: 8) {
                        EyeView(size: 120)
                        Text(filter == "all" ? "Платежей пока нет" : "Здесь пусто").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
                        Text("Выставьте счёт из чата (скрепка → «Счёт») или запишите оплату кнопкой «+».")
                            .font(Typo.body(15)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 32).padding(.horizontal, 16)
                    .card().padding(.top, 24)
                }
                ForEach(groups) { g in
                    Cap(g.title)
                    VStack(spacing: 0) {
                        ForEach(Array(g.items.enumerated()), id: \.element.id) { i, d in
                            PaymentRow(deal: d, first: i == 0) { open = d }
                        }
                    }
                    .card()
                }
                Color.clear.frame(height: 24)
            }
            .padding(.horizontal, 16)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: filter)
        }
        .refreshable { await store.loadState(force: true) }
        .screenBackground(store.wall)
        .tabHeader {
            TabHeader(title: "Оплаты") {
                Menu {
                    Button { invoice = true } label: { Label("Выставить счёт", icon: "doc.text") }
                    Button { newPay = true } label: { Label("Записать оплату", icon: "checkmark.circle") }
                    Divider()
                    Button { store.open(.billing) } label: { Label("Реквизиты и услуги", icon: "slider.horizontal.3") }
                } label: {
                    Image(icon: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Pal.onAcc)
                        .frame(width: 44, height: 44).background(Circle().fill(Pal.acc)).contentShape(Circle())
                }
                .accessibilityLabel("Добавить оплату или счёт")
                .accessibilityIdentifier("pay-add")
            }
        }
        .sheet(item: $open) { d in PaymentSheet(dealId: d.id) }
        .sheet(isPresented: $newPay) { NewPaymentSheet() }
        .sheet(isPresented: $invoice) { InvoiceSheet(convId: nil) }
        .alert("Цель на месяц", isPresented: $goalEdit) {
            TextField("Например, 120000", text: $goalText).keyboardType(.numberPad)
            Button("Сохранить") { PayBook.shared.setGoal(Double(PayMethod.digits(goalText)) ?? 0) }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Полоса на карточке покажет, сколько уже получено") }
        .onAppear {
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments
            if a.contains("-paysheet"), let d = store.state.deals.first { open = d }
            if a.contains("-newpay") { newPay = true }
            if a.contains("-invoice") { invoice = true }
            #endif
        }
    }

    private var summaryCard: some View {
        let cal = Calendar.current
        let m0 = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
        let paid = store.state.deals.filter { $0.status == "paid" && $0.day >= m0 }.reduce(0) { $0 + $1.amount }
        let wait = store.state.deals.filter { $0.status == "promised" }.reduce(0) { $0 + $1.amount }
        let goal = PayBook.shared.goal
        let months = ["январе", "феврале", "марте", "апреле", "мае", "июне", "июле", "августе", "сентябре", "октябре", "ноябре", "декабре"]
        let mi = max(0, cal.component(.month, from: Date()) - 1)
        let frac: Double = goal > 0 ? paid / goal : (paid + wait > 0 ? paid / (paid + wait) : 0)
        let cur = store.currency
        return Button { goalText = goal > 0 ? String(Int(goal)) : ""; goalEdit = true } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Получено в " + months[mi]).font(Typo.body(13)).foregroundStyle(.white.opacity(0.75))
                Text(Fmt.money(paid, currency: cur)).font(Typo.display(34)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(Color(hex: 0xA8EDCB)).frame(width: max(8, g.size.width * min(1, frac)))
                    }
                }
                .frame(height: 8)
                .padding(.top, 6)
                HStack {
                    Text("Ожидаем " + Fmt.money(wait, currency: cur))
                    Spacer()
                    Text(goal > 0 ? "Цель " + Fmt.money(goal, currency: cur) : "Задать цель")
                }
                .font(Typo.body(13, .medium)).foregroundStyle(.white.opacity(0.85))
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1D6A6F), Color(hex: 0x103F44)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .buttonStyle(PressStyle())
        .padding(.top, 8)
    }
}

/// Строка платежа: аватар с сетью, имя, «услуга · способ», сумма и статус.
struct PaymentRow: View {
    @Environment(Store.self) private var store
    let deal: Deal
    var first = false
    let action: () -> Void

    var body: some View {
        let c = store.contact(deal.contactId)
        let conv = store.mainConversation(of: deal.contactId)
        let method = store.dealMethod(deal)
        let sub: String = [store.serviceName(deal), method?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        Button { haptic(); action() } label: {
            GroupRow(first: first, sep: 74) {
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: store.name(c), hue: c?.displayHue ?? 200, url: c?.avatar, size: 44)
                    if let conv { NetBadge(net: conv.network).scaleEffect(0.8).offset(x: 3, y: 3) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(store.name(c)).font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                        if store.surveyOn, store.surveySent(deal.contactId) { SurveyBadge() }
                    }
                    Text(sub.isEmpty ? Fmt.whenFull(deal.day) : sub).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(Fmt.money(deal.amount, currency: store.currency)).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).monospacedDigit()
                    StatusPill(deal: deal)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityIdentifier("pay-row")
        .contextMenu {
            if store.surveyOn {
                let sent = store.surveySent(deal.contactId)
                Button { Task { await store.toggleSurvey(deal.contactId) } } label: {
                    Label(sent ? "Снять «Анкета отправлена»" : "Анкета отправлена", icon: sent ? "doc.badge.ellipsis" : "doc.text")
                }
            }
        }
    }
}

struct StatusPill: View {
    @Environment(Store.self) private var store
    let deal: Deal
    var body: some View {
        let (t, c): (String, Color) = deal.status == "paid" ? ("Оплачено", Pal.green)
            : (deal.status == "refund" ? ("Возврат", Pal.gray) : (store.isOverdue(deal) ? ("Просрочено", Pal.red) : ("Ждём оплату", Pal.orange)))
        Text(t).font(Typo.body(12, .semibold)).foregroundStyle(c)
            .padding(.horizontal, 7).frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(c.opacity(0.14)))
    }
}

// MARK: - платёж

struct PaymentSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let dealId: String
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Group {
                if let d = store.state.deals.first(where: { $0.id == dealId }) {
                    content(d)
                } else {
                    EmptyNote(text: "Платёж удалён")
                }
            }
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle("Платёж")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(icon: "xmark").foregroundStyle(Pal.fg) }
                }
            }
        }
        .presentationDetents([.large])
        .sheetNotices()
        .presentationDragIndicator(.visible)
    }

    private func content(_ d: Deal) -> some View {
        let c = store.contact(d.contactId)
        let conv = store.mainConversation(of: d.contactId)
        let method = store.dealMethod(d)
        return ScrollView {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: store.name(c), hue: c?.displayHue ?? 200, url: c?.avatar, size: 72)
                    if let conv { NetBadge(net: conv.network).offset(x: 2, y: 2) }
                }
                .padding(.top, 8)
                Text(Fmt.money(d.amount, currency: store.currency)).font(Typo.display(34)).foregroundStyle(Pal.fg).padding(.top, 10)
                if let s = store.serviceName(d) { Text(s).font(Typo.body(15)).foregroundStyle(Pal.fg2) }
                StatusPill(deal: d).padding(.top, 6)

                VStack(spacing: 0) {
                    NavRow(first: true, icon: nil, title: "Клиент", value: store.name(c), chevron: conv != nil) {
                        if let conv { dismiss(); store.tab = .chats; store.chatsPath = [.client(conv.contactId)] }
                    }
                    infoRow("Дата", Fmt.whenFull(d.day))
                    infoRow("Услуга", store.serviceName(d) ?? "—")
                    infoRow("Способ", method.map { $0.name + " · " + $0.masked } ?? "—")
                    if d.status == "promised", let due = parseISO(d.dueAt) { infoRow("Напомнить", Fmt.whenFull(due)) }
                }
                .card().padding(.top, 24)

                VStack(spacing: 0) {
                    if d.status == "paid" {
                        if store.surveyOn {
                            let sent = store.surveySent(d.contactId)
                            action(first: true, sent ? "Анкета отправлена ✓ — снять" : "Отметить: анкета отправлена", sent ? "doc.text.fill" : "doc.text") {
                                Task { await store.toggleSurvey(d.contactId) }
                            }
                        }
                        action(first: !store.surveyOn, "Вернуть в «Ждём оплату»", "clock.arrow.circlepath") { Task { await store.markUnpaid(d) } }
                    } else {
                        action(first: true, "Отметить оплаченным", "checkmark.circle") { Task { await store.markPaid(d) } }
                        if let conv {
                            action(first: false, "Напомнить клиенту", "bell") {
                                let text = "Напоминаю про счёт на " + Fmt.money(d.amount, currency: store.currency) + (method.map { "\n" + $0.clientText } ?? "")
                                Task { _ = await store.send(conv.id, text: text); store.show("Напоминание отправлено") }
                            }
                        }
                    }
                    if let method {
                        action(first: false, "Скопировать реквизиты", "doc.on.doc") {
                            UIPasteboard.general.string = method.clientText
                            store.show("Реквизиты скопированы")
                        }
                    }
                    if let conv {
                        action(first: false, "Открыть чат", "bubble.left") { dismiss(); store.tab = .chats; store.chatsPath = [.chat(conv.id)] }
                    }
                }
                .card().padding(.top, 24)

                VStack(spacing: 0) {
                    action(first: true, "Изменить", "pencil") { editing = true }
                    action(first: false, "Удалить платёж", "trash", color: Pal.red) { confirmDelete = true }
                }
                .card().padding(.top, 24)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .sheet(isPresented: $editing) { NewPaymentSheet(editing: d) }
        .confirmationDialog("Удалить платёж?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { Task { await store.removeDeal(d); dismiss() } }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Платёж пропадёт из «Оплат» и сводки. Вернуть будет нельзя.") }
    }

    private func infoRow(_ t: String, _ v: String) -> some View {
        GroupRow(first: false) {
            Text(t).foregroundStyle(Pal.fg)
            Spacer(minLength: 8)
            Text(v).foregroundStyle(Pal.fg2).lineLimit(1)
        }
    }

    private func action(first: Bool, _ t: String, _ icon: String, color: Color = Pal.acc, _ run: @escaping () -> Void) -> some View {
        Button { haptic(); run() } label: {
            GroupRow(first: first) {
                Text(t).foregroundStyle(color)
                Spacer()
                Image(icon: icon).font(.system(size: 16)).foregroundStyle(color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

// MARK: - поля форм

struct FormLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Typo.body(13)).foregroundStyle(Pal.fg2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4).padding(.top, 16).padding(.bottom, 6)
    }
}

struct FormField: View {
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var bad = false
    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Pal.fg3))
            .font(Typo.body(17))
            .keyboardType(keyboard)
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Pal.red, lineWidth: bad ? 1.5 : 0))
    }
}

struct ChoiceChip: View {
    let text: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button { haptic(); action() } label: {
            Text(text).font(Typo.body(15, .medium)).lineLimit(1)
                .foregroundStyle(on ? Pal.onAcc : Pal.fg)
                .padding(.horizontal, 14).frame(height: 36)
                .background(Capsule().fill(on ? Pal.acc : Pal.card2))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Строка выбора способа оплаты: меню поверх листа, лист не закрывается.
struct MethodPicker: View {
    @Binding var methodId: String?
    var allowDefault = false
    var body: some View {
        let book = PayBook.shared
        let cur = methodId.flatMap { book.method($0) } ?? (allowDefault ? nil : book.defaultMethod)
        Menu {
            if allowDefault {
                Button { methodId = nil } label: { Label("Основной способ", icon: methodId == nil ? "checkmark" : "star") }
            }
            ForEach(book.methods) { m in
                Button { methodId = m.id } label: {
                    if cur?.id == m.id && !(allowDefault && methodId == nil) { Label(m.name + " · " + m.masked, icon: "checkmark") }
                    else { Text(m.name + " · " + m.masked) }
                }
            }
        } label: {
            HStack {
                Text(allowDefault && methodId == nil ? "Основной способ" : (cur.map { $0.name + " · " + $0.masked } ?? "Нет способа оплаты"))
                    .font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                Spacer()
                Image(icon: "chevron.up.chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
            }
            .padding(.horizontal, 16).frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
        }
        .accessibilityIdentifier("method-picker")
    }
}

/// Нижняя главная кнопка листа.
struct SheetPrimary: View {
    let title: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button { haptic(); action() } label: {
            Text(title).font(Typo.body(17, .semibold))
                .frame(maxWidth: .infinity).frame(height: 52)
                .foregroundStyle(Pal.onAcc)
                .background(Capsule().fill(Pal.acc.opacity(disabled ? 0.4 : 1)))
        }
        .buttonStyle(PressStyle())
        .disabled(disabled)
    }
}

// MARK: - счёт в чат

struct InvoiceSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// чат, из которого открыт счёт; nil — клиент выбирается
    let convId: String?
    @State private var pickedConv: String?
    @State private var productId: String?
    @State private var custom = false
    @State private var amount = ""
    @State private var methodId: String?
    @State private var comment = ""
    @State private var sending = false
    @State private var billing = false
    @FocusState private var amountFocus: Bool

    private var conv: Conversation? { (convId ?? pickedConv).flatMap { store.conversation($0) } }
    private var product: Product? { store.product(productId) }
    private var method: PayMethod? { PayBook.shared.method(methodId) ?? PayBook.shared.defaultMethod }
    private var sum: Double { Double(PayMethod.digits(amount)) ?? 0 }

    var body: some View {
        NavigationStack {
            Group {
                if PayBook.shared.methods.isEmpty {
                    noMethods
                } else {
                    form
                }
            }
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle("Счёт на оплату")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(icon: "xmark").foregroundStyle(Pal.fg) }
                }
            }
            .navigationDestination(isPresented: $billing) { BillingView(inSheet: true) }
        }
        .presentationDetents([.large])
        .sheetNotices()
        .presentationDragIndicator(.visible)
    }

    private var noMethods: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(icon: "creditcard.and.123").font(.system(size: 40)).foregroundStyle(Pal.acc)
            Text("Добавьте реквизиты").font(Typo.display(22)).foregroundStyle(Pal.fg)
            Text("Счёт уходит клиенту вместе с номером для перевода, картой или ссылкой на оплату. Добавьте способ один раз, дальше он подставится сам.")
                .font(Typo.body(15)).foregroundStyle(Pal.fg2).multilineTextAlignment(.center).padding(.horizontal, 24)
            Spacer()
            SheetPrimary(title: "Добавить способ оплаты") { billing = true }
                .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    private var form: some View {
        let services = PayBook.shared.sorted(store.state.products)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if convId == nil {
                    FormLabel("Клиент")
                    Menu {
                        ForEach(store.state.conversations.filter { !$0.isArchived }.prefix(60)) { c in
                            Button(store.name(store.contact(c.contactId)) + " · " + NetInfo.of(c.network).name) { pickedConv = c.id }
                        }
                    } label: {
                        HStack {
                            Text(conv.map { store.name(store.contact($0.contactId)) } ?? "Выберите клиента").font(Typo.body(17))
                                .foregroundStyle(conv == nil ? Pal.fg3 : Pal.fg)
                            Spacer()
                            Image(icon: "chevron.up.chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
                        }
                        .padding(.horizontal, 16).frame(height: 50)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    }
                } else if let conv {
                    HStack {
                        Text("Клиент").foregroundStyle(Pal.fg)
                        Spacer()
                        Text(store.name(store.contact(conv.contactId))).foregroundStyle(Pal.fg2)
                    }
                    .font(Typo.body(17)).padding(.horizontal, 16).frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    .padding(.top, 8)
                }

                FormLabel("Услуга")
                FlowLayout(spacing: 8) {
                    ForEach(services) { p in
                        let ex = PayBook.shared.extra(p.id)
                        ChoiceChip(text: p.name + " · " + (ex.priceFrom ? "от " : "") + Fmt.money(p.price, currency: store.currency), on: productId == p.id && !custom) {
                            pick(p)
                        }
                    }
                    ChoiceChip(text: "Своя сумма", on: custom || (productId == nil && services.isEmpty)) {
                        custom = true; productId = nil; amount = ""; amountFocus = true
                    }
                }

                FormLabel("Сумма, " + Fmt.symbol(store.currency))
                FormField(placeholder: "0", text: $amount, keyboard: .numberPad)
                    .focused($amountFocus)

                FormLabel("Способ оплаты")
                MethodPicker(methodId: $methodId)
                Button { billing = true } label: {
                    Text("Настроить реквизиты и услуги").font(Typo.body(15, .medium)).foregroundStyle(Pal.acc)
                        .padding(.horizontal, 4).padding(.top, 10)
                }

                FormLabel("Комментарий")
                FormField(placeholder: "Необязательно, например «до пятницы»", text: $comment)

                FormLabel("Клиент увидит")
                Text(preview)
                    .font(Typo.body(15)).foregroundStyle(Pal.onBubOut)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Pal.bubOut))
                    .textSelection(.enabled)

                SheetPrimary(title: sending ? "Отправляю…" : "Отправить в чат", disabled: sending || sum < 1 || conv == nil) { submit() }
                    .padding(.top, 24)
                Text("Деньги приходят вам напрямую по реквизитам — Sguardo их не проводит.")
                    .font(Typo.body(13)).foregroundStyle(Pal.fg2).padding(.horizontal, 4).padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if productId == nil && !custom, let p = services.first { pick(p) }
            #if DEBUG
            if store.fixture, convId == nil, pickedConv == nil { pickedConv = store.state.conversations.first?.id }
            #endif
        }
    }

    private var preview: String {
        let name = conv.map { store.name(store.contact($0.contactId)) } ?? "клиент"
        return store.invoiceText(service: custom ? nil : product?.name, amount: sum, method: method, clientName: name, comment: comment)
    }

    private func pick(_ p: Product) {
        custom = false
        productId = p.id
        let ex = PayBook.shared.extra(p.id)
        amount = ex.priceFrom ? "" : String(Int(p.price))
        if let m = ex.methodId, PayBook.shared.method(m) != nil { methodId = m } else { methodId = nil }
        if ex.priceFrom { amountFocus = true }
    }

    private func submit() {
        guard let conv, sum >= 1 else { return }
        sending = true
        let pid = custom ? nil : productId
        let name = custom ? nil : product?.name
        let m = method
        Task {
            let ok = await store.sendInvoice(convId: conv.id, productId: pid, service: name, amount: sum, method: m, comment: comment)
            sending = false
            if ok { dismiss() }
        }
    }
}

// MARK: - записать оплату / изменить платёж

struct NewPaymentSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var editing: Deal? = nil
    var contactId: String? = nil
    @State private var pickedContact: String?
    @State private var productId: String?
    @State private var amount = ""
    @State private var paid = true
    @State private var methodId: String?
    @State private var saving = false

    private var cid: String? { editing?.contactId ?? contactId ?? pickedContact }
    private var sum: Double { Double(PayMethod.digits(amount)) ?? 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FormLabel("Клиент")
                    if editing != nil || contactId != nil {
                        Text(store.name(store.contact(cid))).font(Typo.body(17)).foregroundStyle(Pal.fg)
                            .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    } else {
                        Menu {
                            ForEach(store.state.contacts.prefix(80)) { c in
                                Button(store.name(c)) { pickedContact = c.id }
                            }
                        } label: {
                            HStack {
                                Text(cid.map { store.name(store.contact($0)) } ?? "Выберите клиента").font(Typo.body(17))
                                    .foregroundStyle(cid == nil ? Pal.fg3 : Pal.fg)
                                Spacer()
                                Image(icon: "chevron.up.chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
                            }
                            .padding(.horizontal, 16).frame(height: 50)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                        }
                    }
                    FormLabel("Услуга")
                    FlowLayout(spacing: 8) {
                        ForEach(PayBook.shared.sorted(store.state.products)) { p in
                            ChoiceChip(text: p.name, on: productId == p.id) {
                                productId = productId == p.id ? nil : p.id
                                if productId != nil, !PayBook.shared.extra(p.id).priceFrom { amount = String(Int(p.price)) }
                            }
                        }
                        ChoiceChip(text: "Без услуги", on: productId == nil) { productId = nil }
                    }
                    FormLabel("Сумма, " + Fmt.symbol(store.currency))
                    FormField(placeholder: "0", text: $amount, keyboard: .numberPad)
                    if editing == nil {
                        FormLabel("Статус")
                        GlassSegment(items: [(true, "Оплачено"), (false, "Ждём оплату")], selection: $paid)
                    }
                    if !PayBook.shared.methods.isEmpty {
                        FormLabel("Способ оплаты")
                        MethodPicker(methodId: $methodId)
                    }
                    SheetPrimary(title: editing == nil ? "Записать" : "Сохранить", disabled: saving || sum < 1 || cid == nil) { save() }
                        .padding(.top, 24)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Новая оплата" : "Изменить платёж")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(icon: "xmark").foregroundStyle(Pal.fg) }
                }
            }
        }
        .presentationDetents([.large])
        .sheetNotices()
        .presentationDragIndicator(.visible)
        .onAppear {
            if let d = editing {
                productId = d.productId
                amount = String(Int(d.amount))
                methodId = d.methodId ?? PayBook.shared.dealMethod[d.id]
            }
        }
    }

    private func save() {
        guard let cid, sum >= 1 else { return }
        saving = true
        let name = store.product(productId)?.name
        Task {
            if let d = editing {
                await store.updateDeal(d, amount: sum, productId: productId, method: methodId ?? PayBook.shared.defaultMethod?.id)
                saving = false
                dismiss()
            } else {
                let ok = await store.recordPayment(contactId: cid, productId: productId, amount: sum, paid: paid,
                                                   method: methodId ?? PayBook.shared.defaultMethod?.id, service: name)
                saving = false
                if ok { dismiss() }
            }
        }
    }
}

// MARK: - реквизиты и услуги

struct BillingView: View {
    @Environment(Store.self) private var store
    var inSheet = false
    @State private var editMethod: PayMethod?
    @State private var newMethod = false
    @State private var editService: Product?
    @State private var newService = false
    @State private var deleting: PayMethod?

    var body: some View {
        let book = PayBook.shared
        let services = book.sorted(store.state.products)
        VStack(spacing: 0) {
            if !inSheet {
                TopBar(back: { store.pop() }, center: { Text("Реквизиты и услуги").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg) },
                       trailing: { Color.clear.frame(width: 44, height: 44) })
            }
            List {
                Section {
                    ForEach(book.methods) { m in
                        Button { editMethod = m } label: {
                            HStack(spacing: 14) {
                                RowIcon(system: m.icon, color: m.color)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.name).font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                                    Text(m.line).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                if m.isDefault { Text("Основной").font(Typo.body(15)).foregroundStyle(Pal.fg2) }
                                Image(icon: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg3)
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { deleting = m } label: { Label("Удалить", icon: "trash") }
                            if !m.isDefault {
                                Button { book.makeDefault(m) } label: { Label("Основной", icon: "star") }.tint(Pal.orange)
                            }
                        }
                    }
                    Button { newMethod = true } label: {
                        Label("Добавить способ оплаты", icon: "plus").font(Typo.body(17)).foregroundStyle(Pal.acc)
                    }
                    .accessibilityIdentifier("pm-add")
                } header: {
                    Text("Способы оплаты")
                } footer: {
                    Text("Эти реквизиты уходят клиенту вместе с суммой счёта. Номера карт и счетов в приложении скрыты. Хранятся на этом телефоне.")
                }
                Section {
                    ForEach(services) { p in
                        let ex = book.extra(p.id)
                        Button { editService = p } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.name).font(Typo.body(17)).foregroundStyle(Pal.fg).lineLimit(1)
                                    Text(serviceLine(ex)).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                Text((ex.priceFrom ? "от " : "") + Fmt.money(p.price, currency: store.currency)).font(Typo.body(17)).foregroundStyle(Pal.fg).monospacedDigit()
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { Task { await store.removeService(p) } } label: { Label("Удалить", icon: "trash") }
                        }
                    }
                    .onMove { from, to in
                        var ids = services.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        book.setOrder(ids)
                        if !store.fixture { Task { await store.act(["type": "reorderProducts", "ids": ids]) } }
                    }
                    Button { newService = true } label: {
                        Label("Создать услугу", icon: "plus").font(Typo.body(17)).foregroundStyle(Pal.acc)
                    }
                    .accessibilityIdentifier("svc-add")
                } header: {
                    Text("Услуги")
                } footer: {
                    Text("Услуга подставляет в счёт название, сумму и способ оплаты. Порядок меняется перетаскиванием: зажмите строку.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Pal.page.ignoresSafeArea())
        .navigationTitle(inSheet ? "Реквизиты и услуги" : "")
        .sheet(item: $editMethod) { m in PayMethodSheet(editing: m) }
        .sheet(isPresented: $newMethod) { PayMethodSheet(editing: nil) }
        .sheet(item: $editService) { p in ServiceSheet(editing: p) }
        .sheet(isPresented: $newService) { ServiceSheet(editing: nil) }
        .confirmationDialog("Удалить способ оплаты?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let m = deleting {
                Button("Удалить «\(m.name)»", role: .destructive) { book.remove(m); deleting = nil; store.show("Способ оплаты удалён") }
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        }
        .onAppear {
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments
            if a.contains("-pmnew") { newMethod = true }
            if a.contains("-svcnew") { newService = true }
            #endif
        }
    }

    private func serviceLine(_ ex: ServiceExtra) -> String {
        var p: [String] = []
        if let n = ex.sessions, n > 1 { p.append("\(n) зан.") }
        let m = PayBook.shared.method(ex.methodId) ?? PayBook.shared.defaultMethod
        if let m { p.append(m.name + (ex.methodId == nil ? " (основной)" : "")) }
        return p.isEmpty ? "Способ оплаты не выбран" : p.joined(separator: " · ")
    }
}

struct PayMethodSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let editing: PayMethod?
    @State private var kind: PayMethod.Kind = .sbp
    @State private var data: [String: String] = [:]
    @State private var name = ""
    @State private var isDefault = false
    @State private var bad: String?
    @State private var problemText: String?

    private func field(_ key: String, _ label: String, _ ph: String, _ kb: UIKeyboardType = .default) -> some View {
        VStack(spacing: 0) {
            FormLabel(label)
            FormField(placeholder: ph, text: Binding(get: { data[key] ?? "" }, set: { data[key] = $0; if bad == key { bad = nil; problemText = nil } }),
                      keyboard: kb, bad: bad == key)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FormLabel("Тип")
                    FlowLayout(spacing: 8) {
                        ForEach(PayMethod.Kind.allCases, id: \.self) { k in
                            ChoiceChip(text: title(k), on: kind == k) { withAnimation(.spring(response: 0.3)) { kind = k; bad = nil; problemText = nil } }
                        }
                    }
                    switch kind {
                    case .sbp:
                        field("phone", "Телефон", "+7 900 000-00-00", .phonePad)
                        field("bank", "Банк", "Например, Сбер")
                        field("who", "Получатель", "Имя и первая буква фамилии")
                    case .card:
                        field("card", "Номер карты", "0000 0000 0000 0000", .numberPad)
                        field("bank", "Банк", "Например, Т-Банк")
                        field("who", "Получатель", "Имя и первая буква фамилии")
                    case .account:
                        field("who", "Получатель", "ИП Иванова Анна Сергеевна")
                        field("inn", "ИНН", "10 или 12 цифр", .numberPad)
                        field("acc", "Расчётный счёт", "20 цифр", .numberPad)
                        field("bik", "БИК", "9 цифр", .numberPad)
                        field("bank", "Банк", "Например, Т-Банк")
                    case .link:
                        field("url", "Ссылка на оплату", "https://…", .URL)
                    }
                    FormLabel("Название в списке")
                    FormField(placeholder: kind == .link ? "Например, «Т-Касса»" : "Например, «Сбер, Анастасия»", text: $name)
                    HStack {
                        Text("Основной способ").font(Typo.body(17)).foregroundStyle(Pal.fg)
                        Spacer()
                        GlassSwitch(isOn: $isDefault)
                    }
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    .padding(.top, 16)
                    if let problemText {
                        Text(problemText).font(Typo.body(13)).foregroundStyle(Pal.red).padding(.horizontal, 4).padding(.top, 10)
                    }
                    SheetPrimary(title: editing == nil ? "Добавить" : "Сохранить") { save() }
                        .padding(.top, 24)
                        .accessibilityIdentifier("pm-save")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Новый способ оплаты" : "Способ оплаты")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(icon: "xmark").foregroundStyle(Pal.fg) }
                }
            }
        }
        .presentationDetents([.large])
        .sheetNotices()
        .presentationDragIndicator(.visible)
        .onAppear {
            if let m = editing { kind = m.kind; data = m.data; name = m.name; isDefault = m.isDefault }
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments
            if editing == nil, a.contains("-pmbad") {
                kind = .card; data = ["card": "4111 1111 1111 1112", "bank": "Т-Банк", "who": "Анастасия В."]
                save()
            }
            #endif
        }
    }

    private func title(_ k: PayMethod.Kind) -> String {
        switch k {
        case .sbp: return "Перевод по номеру (СБП)"
        case .card: return "Карта"
        case .account: return "Счёт ИП / самозанятого"
        case .link: return "Ссылка на оплату"
        }
    }

    private func save() {
        if let p = PayMethod.problem(kind: kind, data: data) {
            withAnimation { bad = p.0; problemText = p.1 }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        var title = name.trimmingCharacters(in: .whitespaces)
        if title.isEmpty {
            let bank = (data["bank"] ?? "").trimmingCharacters(in: .whitespaces)
            let who = (data["who"] ?? "").trimmingCharacters(in: .whitespaces)
            title = kind == .link ? PayMethod.shortURL(data["url"] ?? "") : [bank, who].filter { !$0.isEmpty }.joined(separator: ", ")
            if title.isEmpty { title = self.title(kind) }
        }
        let keep: [String] = {
            switch kind {
            case .sbp: return ["phone", "bank", "who"]
            case .card: return ["card", "bank", "who"]
            case .account: return ["who", "inn", "acc", "bik", "bank"]
            case .link: return ["url"]
            }
        }()
        var clean: [String: String] = [:]
        for k in keep { clean[k] = (data[k] ?? "").trimmingCharacters(in: .whitespaces) }
        let m = PayMethod(id: editing?.id ?? "pm" + String(Int(Date().timeIntervalSince1970 * 1000)), kind: kind, name: title, data: clean, isDefault: isDefault)
        PayBook.shared.save(m)
        store.show(editing == nil ? "Способ оплаты добавлен" : "Способ оплаты сохранён")
        dismiss()
    }
}

struct ServiceSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let editing: Product?
    @State private var name = ""
    @State private var price = ""
    @State private var priceFrom = false
    @State private var sessions = ""
    @State private var methodId: String?
    @State private var about = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FormLabel("Название")
                    FormField(placeholder: "Например, «Занятие 60 мин»", text: $name)
                    FormLabel("Цена, " + Fmt.symbol(store.currency))
                    FormField(placeholder: "0", text: $price, keyboard: .numberPad)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Цена «от»").font(Typo.body(17)).foregroundStyle(Pal.fg)
                            Text("Сумма вводится при отправке счёта").font(Typo.body(13)).foregroundStyle(Pal.fg2)
                        }
                        Spacer()
                        GlassSwitch(isOn: $priceFrom)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card2))
                    .padding(.top, 12)
                    FormLabel("Занятий в пакете (необязательно)")
                    FormField(placeholder: "Например, 4", text: $sessions, keyboard: .numberPad)
                    if !PayBook.shared.methods.isEmpty {
                        FormLabel("Способ оплаты")
                        MethodPicker(methodId: $methodId, allowDefault: true)
                    }
                    FormLabel("Описание для клиента (необязательно)")
                    FormField(placeholder: "Что входит в услугу", text: $about)
                    SheetPrimary(title: saving ? "Сохраняю…" : (editing == nil ? "Создать" : "Сохранить"),
                                 disabled: saving || name.trimmingCharacters(in: .whitespaces).isEmpty) { save() }
                        .padding(.top, 24)
                        .accessibilityIdentifier("svc-save")
                    if let p = editing {
                        Button(role: .destructive) { Task { await store.removeService(p); dismiss() } } label: {
                            Text("Удалить услугу").font(Typo.body(17)).foregroundStyle(Pal.red).frame(maxWidth: .infinity).frame(height: 48)
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Pal.page.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Новая услуга" : "Услуга")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(icon: "xmark").foregroundStyle(Pal.fg) }
                }
            }
        }
        .presentationDetents([.large])
        .sheetNotices()
        .presentationDragIndicator(.visible)
        .onAppear {
            if let p = editing {
                let ex = PayBook.shared.extra(p.id)
                name = p.name; price = String(Int(p.price)); priceFrom = ex.priceFrom
                sessions = ex.sessions.map { String($0) } ?? ""; methodId = ex.methodId; about = ex.about
            }
            #if DEBUG
            if editing == nil, ProcessInfo.processInfo.arguments.contains("-svcnew") { name = "Пробное занятие"; price = "1500" }
            #endif
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        saving = true
        let ex = ServiceExtra(priceFrom: priceFrom, sessions: Int(PayMethod.digits(sessions)), methodId: methodId, about: about)
        let pr = Double(PayMethod.digits(price)) ?? 0
        Task {
            let ok = await store.saveService(id: editing?.id, name: n, price: pr, extra: ex)
            saving = false
            if ok { dismiss() }
        }
    }
}
