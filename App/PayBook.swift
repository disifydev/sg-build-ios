import Foundation
import Observation
import Security
import SwiftUI

// Реквизиты и услуги (PAYMENTS-SPEC.md). Деньги через приложение не идут: это счёт за услуги вне приложения.
//
// Реквизиты живут на сервере (/api/payment-methods, общие с сайтом); на телефоне — только копия в связке ключей
// на случай, если сервер ещё не обновлён (404) или нет сети. Услуги — /api/services и state.products,
// счёт — POST /api/invoices (текст счёта собирает сервер), «Напомнить» — /api/invoices/:id/remind.

struct PayMethod: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable { case sbp, card, account, link }
    var id: String
    var kind: Kind
    var name: String
    var data: [String: String]
    var isDefault: Bool

    var kindTitle: String {
        switch kind {
        case .sbp: return "СБП"
        case .card: return "Карта"
        case .account: return "Счёт"
        case .link: return "Ссылка"
        }
    }

    var icon: String {
        switch kind {
        case .sbp: return "phone.fill"
        case .card: return "creditcard.fill"
        case .account: return "building.columns.fill"
        case .link: return "link"
        }
    }

    var color: Color {
        switch kind {
        case .sbp: return Pal.green
        case .card: return Pal.blue
        case .account: return Pal.indigo
        case .link: return Pal.orange
        }
    }

    func v(_ k: String) -> String { (data[k] ?? "").trimmingCharacters(in: .whitespaces) }

    /// Номер карты или счёта в интерфейсе скрыт: «•• 4821».
    var masked: String {
        switch kind {
        case .card: return "•• " + String(PayMethod.digits(v("card")).suffix(4))
        case .account: return "р/с •• " + String(PayMethod.digits(v("acc")).suffix(4))
        case .sbp: return v("phone")
        case .link: return PayMethod.shortURL(v("url"))
        }
    }

    /// Подпись в списке: «СБП · +7 916 204-18-55 · Сбер».
    var line: String {
        let parts: [String] = [kindTitle == "Ссылка" ? "Ссылка" : kindTitle, masked, kind == .link ? "" : v("bank")]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Строка для клиента, полностью (уходит в мессенджер обычным текстом).
    var clientText: String {
        let who = [v("bank"), v("who")].filter { !$0.isEmpty }.joined(separator: ", ")
        let tail = who.isEmpty ? "" : " (" + who + ")"
        switch kind {
        case .sbp: return "Оплата по СБП: " + v("phone") + tail
        case .card: return "Оплата на карту: " + PayMethod.groupCard(v("card")) + tail
        case .account:
            var l: [String] = ["Реквизиты для оплаты:"]
            if !v("who").isEmpty { l.append("Получатель: " + v("who")) }
            if !v("inn").isEmpty { l.append("ИНН: " + v("inn")) }
            if !v("acc").isEmpty { l.append("Р/с: " + v("acc")) }
            if !v("bik").isEmpty { l.append("БИК: " + v("bik")) }
            if !v("bank").isEmpty { l.append("Банк: " + v("bank")) }
            return l.joined(separator: "\n")
        case .link: return "Оплатить: " + v("url")
        }
    }

    static func digits(_ s: String) -> String { String(s.filter(\.isNumber)) }

    static func groupCard(_ s: String) -> String {
        let d = Array(digits(s))
        return stride(from: 0, to: d.count, by: 4).map { String(d[$0..<min($0 + 4, d.count)]) }.joined(separator: " ")
    }

    static func shortURL(_ s: String) -> String {
        s.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    /// Алгоритм Луна для номера карты.
    static func luhn(_ s: String) -> Bool {
        let d = digits(s).compactMap { Int(String($0)) }
        guard d.count >= 13 && d.count <= 19 else { return false }
        var sum = 0
        for (i, x) in d.reversed().enumerated() {
            if i % 2 == 1 { let y = x * 2; sum += y > 9 ? y - 9 : y } else { sum += x }
        }
        return sum % 10 == 0
    }

    /// Ошибка ввода по полю или nil (PAYMENTS-SPEC, раздел 2).
    static func problem(kind: Kind, data: [String: String]) -> (String, String)? {
        func g(_ k: String) -> String { (data[k] ?? "").trimmingCharacters(in: .whitespaces) }
        switch kind {
        case .sbp:
            if digits(g("phone")).count != 11 { return ("phone", "Телефон — 11 цифр, например +7 916 204-18-55") }
            if g("bank").isEmpty { return ("bank", "Укажите банк") }
        case .card:
            if !luhn(g("card")) { return ("card", "Номер карты с ошибкой — проверьте цифры") }
        case .account:
            if g("who").isEmpty { return ("who", "Укажите получателя") }
            let inn = digits(g("inn")).count
            if inn != 10 && inn != 12 { return ("inn", "ИНН — 10 или 12 цифр") }
            if digits(g("acc")).count != 20 { return ("acc", "Расчётный счёт — 20 цифр") }
            if digits(g("bik")).count != 9 { return ("bik", "БИК — 9 цифр") }
        case .link:
            if !g("url").lowercased().hasPrefix("https://") || g("url").count < 12 { return ("url", "Ссылка должна начинаться с https://") }
        }
        return nil
    }
}

/// Поля услуги, которых ещё нет на сервере.
struct ServiceExtra: Codable, Hashable {
    var priceFrom = false
    var sessions: Int? = nil
    var methodId: String? = nil
    var about = ""
}

@Observable
final class PayBook {
    static let shared = PayBook()

    var methods: [PayMethod] = []
    var extras: [String: ServiceExtra] = [:]
    var order: [String] = []
    /// способ оплаты, по которому выставлен счёт (сервер пока не хранит)
    var dealMethod: [String: String] = [:]
    /// услуга счёта, если её нет среди товаров на сервере
    var dealNote: [String: String] = [:]
    var goal: Double = 0
    /// nil — ещё не спрашивали, true — реквизиты на сервере, false — сервер без /api/payment-methods (старый)
    var server: Bool?
    @ObservationIgnored weak var store: Store?
    @ObservationIgnored private var demo = false

    private init() {
        methods = PayBook.loadMethods()
        let ud = UserDefaults.standard
        if let d = ud.data(forKey: "svcExtras"), let e = try? JSONDecoder().decode([String: ServiceExtra].self, from: d) { extras = e }
        order = ud.stringArray(forKey: "svcOrder") ?? []
        dealMethod = ud.dictionary(forKey: "dealMethod") as? [String: String] ?? [:]
        dealNote = ud.dictionary(forKey: "dealNote") as? [String: String] ?? [:]
        goal = ud.double(forKey: "payGoal")
    }

    var defaultMethod: PayMethod? { methods.first { $0.isDefault } ?? methods.first }
    func method(_ id: String?) -> PayMethod? { id.flatMap { i in methods.first { $0.id == i } } }

    @MainActor
    func extra(_ productId: String) -> ServiceExtra {
        if let p = store?.state.products.first(where: { $0.id == productId }),
           p.priceFrom != nil || p.sessions != nil || p.methodId != nil || p.description != nil {
            return ServiceExtra(priceFrom: p.priceFrom ?? false, sessions: p.sessions, methodId: p.methodId, about: p.description ?? "")
        }
        return extras[productId] ?? ServiceExtra()
    }

    // MARK: сервер

    /// Ключи полей на сервере: получатель holder, карта number, счёт account (у приложения who / card / acc).
    private static let toServer = ["who": "holder", "card": "number", "acc": "account"]

    private static func serverData(_ d: [String: String]) -> [String: String] {
        var o: [String: String] = [:]
        for (k, v) in d where !v.isEmpty { o[toServer[k] ?? k] = v }
        return o
    }

    private static func fromServer(_ item: [String: Any]) -> PayMethod? {
        guard let id = item["id"] as? String, let k = item["kind"] as? String, let kind = PayMethod.Kind(rawValue: k) else { return nil }
        var data: [String: String] = [:]
        let back = Dictionary(uniqueKeysWithValues: toServer.map { ($1, $0) })
        for (key, v) in (item["data"] as? [String: Any]) ?? [:] {
            if let sv = v as? String { data[back[key] ?? key] = sv }
        }
        return PayMethod(id: id, kind: kind, name: item["name"] as? String ?? "", data: data, isDefault: item["isDefault"] as? Bool ?? false)
    }

    private func apply(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = obj["items"] as? [[String: Any]] else { return }
        methods = items.compactMap(PayBook.fromServer)
        persistMethods()
    }

    /// Загрузить реквизиты с сервера. Если на сервере пусто, а на телефоне есть — перенести их на сервер один раз.
    @MainActor
    func sync(_ store: Store) async {
        self.store = store
        guard !demo, !store.fixture else { return }
        do {
            let (data, _) = try await API.send("GET", "/api/payment-methods/")
            server = true
            let local = methods
            apply(data)
            if methods.isEmpty, !local.isEmpty, !UserDefaults.standard.bool(forKey: "pmMigrated") {
                for m in local {
                    _ = try? await API.send("POST", "/api/payment-methods/", json: ["kind": m.kind.rawValue, "name": m.name, "data": PayBook.serverData(m.data), "isDefault": m.isDefault])
                }
                UserDefaults.standard.set(true, forKey: "pmMigrated")
                if let (d2, _) = try? await API.send("GET", "/api/payment-methods/") { apply(d2) }
            }
        } catch let e as APIError where e.status == 404 {
            server = false
        } catch {}
    }

    /// Запрос к /api/payment-methods; при ошибке — сообщение и список с сервера заново.
    private func remote(_ method: String, _ path: String, _ json: [String: Any]?) {
        guard server == true, !demo else { return }
        Task { @MainActor in
            do {
                let (data, _) = try await API.send(method, path, json: json)
                apply(data)
            } catch {
                store?.show(friendly(error), ok: false)
                if let store { await sync(store) }
            }
        }
    }

    /// Услуги в порядке пользователя.
    func sorted(_ products: [Product]) -> [Product] {
        products.sorted { a, b in
            let ia = order.firstIndex(of: a.id) ?? Int.max, ib = order.firstIndex(of: b.id) ?? Int.max
            return ia == ib ? a.name < b.name : ia < ib
        }
    }

    // MARK: изменение

    func save(_ m: PayMethod) {
        let known = methods.contains { $0.id == m.id }
        let body: [String: Any] = ["kind": m.kind.rawValue, "name": m.name, "data": PayBook.serverData(m.data), "isDefault": m.isDefault || methods.isEmpty]
        if known { remote("PATCH", "/api/payment-methods/\(m.id)/", body) } else { remote("POST", "/api/payment-methods/", body) }
        var m = m
        if methods.isEmpty { m.isDefault = true }
        if m.isDefault { for i in methods.indices { methods[i].isDefault = false } }
        if let i = methods.firstIndex(where: { $0.id == m.id }) { methods[i] = m } else { methods.append(m) }
        if !methods.contains(where: \.isDefault), !methods.isEmpty { methods[0].isDefault = true }
        persistMethods()
    }

    func remove(_ m: PayMethod) {
        remote("DELETE", "/api/payment-methods/\(m.id)/", nil)
        methods.removeAll { $0.id == m.id }
        if !methods.contains(where: \.isDefault), !methods.isEmpty { methods[0].isDefault = true }
        for (k, v) in extras where v.methodId == m.id { extras[k]?.methodId = nil }
        persistMethods(); persistExtras()
    }

    func makeDefault(_ m: PayMethod) {
        remote("PATCH", "/api/payment-methods/\(m.id)/", ["isDefault": true])
        for i in methods.indices { methods[i].isDefault = methods[i].id == m.id }
        persistMethods()
    }

    func setExtra(_ productId: String, _ e: ServiceExtra) { extras[productId] = e; persistExtras() }

    func setOrder(_ ids: [String]) {
        order = ids
        guard !demo else { return }
        UserDefaults.standard.set(ids, forKey: "svcOrder")
        Task { _ = try? await API.send("POST", "/api/services/order/", json: ["ids": ids]) }
    }

    func setDeal(_ dealId: String, method: String?, note: String?) {
        if let method { dealMethod[dealId] = method }
        if let note, !note.isEmpty { dealNote[dealId] = note }
        if !demo {
            UserDefaults.standard.set(dealMethod, forKey: "dealMethod")
            UserDefaults.standard.set(dealNote, forKey: "dealNote")
        }
    }

    func setGoal(_ v: Double) { goal = max(0, v); if !demo { UserDefaults.standard.set(goal, forKey: "payGoal") } }

    func reset() {
        methods = []; extras = [:]; order = []; dealMethod = [:]; dealNote = [:]; goal = 0
        server = nil
        UserDefaults.standard.removeObject(forKey: "pmMigrated")
        PayBook.keychainDelete()
        for k in ["svcExtras", "svcOrder", "dealMethod", "dealNote", "payGoal"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    /// Демо-данные для снимков (PAYMENTS-SPEC, раздел 6): ничего не пишет на телефон.
    func seedDemo() {
        demo = true
        methods = [
            PayMethod(id: "pm1", kind: .sbp, name: "Сбер, Анастасия", data: ["phone": "+7 916 204-18-55", "bank": "Сбер", "who": "Анастасия В."], isDefault: true),
            PayMethod(id: "pm2", kind: .link, name: "Т-Касса", data: ["url": "https://pay.tbank.ru/sguardo-demo"], isDefault: false),
        ]
        extras = [
            "p2": ServiceExtra(priceFrom: false, sessions: 4, methodId: nil, about: ""),
            "p3": ServiceExtra(priceFrom: false, sessions: 8, methodId: nil, about: ""),
            "p4": ServiceExtra(priceFrom: true, sessions: nil, methodId: "pm2", about: "Разбор задачи и план занятий"),
        ]
        order = ["p1", "p2", "p3", "p4"]
        dealMethod = ["d1": "pm1", "d2": "pm1", "d3": "pm2", "d4": "pm1", "d5": "pm1"]
        goal = 120_000
    }

    private func persistMethods() {
        guard !demo, let d = try? JSONEncoder().encode(methods) else { return }
        PayBook.keychainSave(d)
    }

    private func persistExtras() {
        guard !demo, let d = try? JSONEncoder().encode(extras) else { return }
        UserDefaults.standard.set(d, forKey: "svcExtras")
    }

    // MARK: Keychain (реквизиты не попадают в резервные копии открытым текстом)

    private static let account = "payMethods"

    private static func loadMethods() -> [PayMethod] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let list = try? JSONDecoder().decode([PayMethod].self, from: d) else { return [] }
        return list
    }

    private static func keychainSave(_ d: Data) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        let upd: [String: Any] = [kSecValueData as String: d]
        if SecItemUpdate(q as CFDictionary, upd as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func keychainDelete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - счёт и платежи поверх действий сервера

extension Store {
    var currency: String? { state.workspace?.currency }

    /// «Анкета отправлена» — только в кабинете Ксении (её просьба 07.12.2026).
    var surveyOn: Bool {
        user?.workspaceId == "ws_8fAvc_TAcPfB" || user?.email.lowercased() == "ksenia@accent-don.ru"
    }

    func surveySent(_ contactId: String?) -> Bool { contact(contactId)?.tags?.contains(surveyTag) == true }

    /// Поставить или снять «Анкета отправлена» (с «Отменить»).
    func toggleSurvey(_ contactId: String) async {
        guard let c = contact(contactId) else { return }
        var tags = c.tags ?? []
        let had = tags.contains(surveyTag)
        if had { tags.removeAll { $0 == surveyTag } } else { tags.append(surveyTag) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await perform([["type": "updateContact", "contactId": contactId, "tags": tags]], contactId: contactId,
                      ok: had ? "Пометка «Анкета отправлена» снята" : "Анкета отправлена — отмечено")
    }

    /// Записать оплату клиента: закрывает его «Ждём оплату», если оно есть.
    @discardableResult
    func recordPayment(_ contactId: String, amount: Int) async -> Bool {
        guard amount > 0 else { return false }
        var body: [String: Any] = ["type": "pay", "contactId": contactId, "productId": NSNull(), "amount": amount]
        if let promised = deals(of: contactId).last(where: { $0.status == "promised" }) { body["dealId"] = promised.id }
        let ok = await perform([body], contactId: contactId, ok: "Оплата \(Fmt.money(Double(amount), currency: currency)) — в «Оплатил»")
        if ok {
            dealDraft[contactId] = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        return ok
    }

    func product(_ id: String?) -> Product? { id.flatMap { i in state.products.first { $0.id == i } } }

    /// Название услуги платежа: товар с сервера или запомненная услуга счёта.
    func serviceName(_ d: Deal) -> String? { product(d.productId)?.name ?? d.note ?? PayBook.shared.dealNote[d.id] }

    /// Реквизиты, по которым выставлен счёт.
    func dealMethod(_ d: Deal) -> PayMethod? { PayBook.shared.method(d.methodId ?? PayBook.shared.dealMethod[d.id]) }

    /// Оплата, созданная этим сообщением со счётом: по messageId, иначе «Ждём оплату» того же клиента, записанная в ту же минуту.
    func invoiceDeal(for m: Message, conv: Conversation) -> Deal? {
        if let d = state.deals.first(where: { $0.messageId == m.id }) { return d }
        guard m.isOut else { return nil }
        return state.deals.first { $0.contactId == conv.contactId && $0.messageId == nil && abs($0.day.timeIntervalSince(m.date)) < 120 }
    }

    /// «Напомнить»: те же реквизиты ещё раз в тот же диалог.
    func remindInvoice(_ d: Deal) async {
        if fixture { show("Напоминание об оплате отправлено"); return }
        do {
            _ = try await API.send("POST", "/api/invoices/\(d.id)/remind/", json: [:])
            show("Напоминание об оплате отправлено")
            await loadState(force: true)
        } catch { show(friendly(error), ok: false) }
    }

    func isOverdue(_ d: Deal) -> Bool { d.status == "promised" && (parseISO(d.dueAt) ?? .distantFuture) < Date() }

    /// Текст счёта, который уходит клиенту обычным сообщением (PAYMENTS-SPEC, раздел 4).
    func invoiceText(service: String?, amount: Double, method: PayMethod?, clientName: String, comment: String) -> String {
        let title = (service?.isEmpty == false ? service! : "Оплата")
        var l: [String] = ["Счёт: " + title + " — " + Fmt.money(amount, currency: currency)]
        if let method { l.append(method.clientText) }
        l.append("Назначение: " + title + ", " + clientName)
        let c = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { l.append(c) }
        return l.joined(separator: "\n")
    }

    /// Отправить счёт в чат и записать платёж «Ждём оплату» (напоминание через сутки).
    @discardableResult
    func sendInvoice(convId: String, productId: String?, service: String?, amount: Double, method: PayMethod?, comment: String) async -> Bool {
        guard let conv = conversation(convId) else { return false }
        if !fixture && PayBook.shared.server == true {
            var body: [String: Any] = ["conversationId": convId, "amount": amount]
            if let productId { body["productId"] = productId }
            if let method { body["methodId"] = method.id }
            let c = comment.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.isEmpty { body["comment"] = c }
            do {
                _ = try await API.send("POST", "/api/invoices/", json: body)
                show("Счёт на " + Fmt.money(amount, currency: currency) + " отправлен в " + NetInfo.of(conv.network).name)
                await loadState(force: true)
                return true
            } catch let e as APIError where e.status == 409 {
                show("Добавьте реквизиты: Оплаты → Реквизиты", ok: false)
                return false
            } catch let e as APIError where e.status != 404 {
                show(friendly(e), ok: false)
                return false
            } catch {}
        }
        let text = invoiceText(service: service, amount: amount, method: method, clientName: name(contact(conv.contactId)), comment: comment)
        guard await send(convId, text: text) else { return false }
        let before = Set(state.deals.map(\.id))
        var body: [String: Any] = ["type": "promise", "contactId": conv.contactId, "amount": amount,
                                   "remindAt": isoString(Date().addingTimeInterval(86400))]
        body["productId"] = productId ?? NSNull()
        if fixture {
            let id = "d\(Int.random(in: 100...999))"
            state.deals.append(Deal(id: id, contactId: conv.contactId, productId: productId, amount: amount, status: "promised",
                                    date: isoString(Date()), dueAt: isoString(Date().addingTimeInterval(86400))))
            PayBook.shared.setDeal(id, method: method?.id, note: service)
            show("Счёт на " + Fmt.money(amount, currency: currency) + " отправлен в " + NetInfo.of(conv.network).name)
            return true
        }
        let ok = await act(body)
        if ok, let d = state.deals.first(where: { !before.contains($0.id) && $0.contactId == conv.contactId })
            ?? state.deals.last(where: { $0.contactId == conv.contactId && $0.status == "promised" }) {
            PayBook.shared.setDeal(d.id, method: method?.id, note: service)
        }
        show(ok ? "Счёт на " + Fmt.money(amount, currency: currency) + " отправлен в " + NetInfo.of(conv.network).name
                : "Счёт отправлен, но платёж не записался", ok: ok)
        return true
    }

    /// Отметить оплаченным (закрывает «Ждём оплату»).
    func markPaid(_ d: Deal) async {
        if fixture {
            if let i = state.deals.firstIndex(where: { $0.id == d.id }) {
                state.deals[i] = Deal(id: d.id, contactId: d.contactId, productId: d.productId, amount: d.amount, status: "paid", date: isoString(Date()), dueAt: nil)
            }
            show("Отмечено оплаченным", undo: { [weak self] in Task { await self?.markUnpaid(d) } })
            return
        }
        var body: [String: Any] = ["type": "pay", "contactId": d.contactId, "amount": d.amount, "dealId": d.id]
        body["productId"] = d.productId ?? NSNull()
        if await act(body) { show("Отмечено оплаченным", undo: { [weak self] in Task { await self?.markUnpaid(d) } }) }
    }

    func markUnpaid(_ d: Deal) async {
        if fixture {
            if let i = state.deals.firstIndex(where: { $0.id == d.id }) {
                state.deals[i] = Deal(id: d.id, contactId: d.contactId, productId: d.productId, amount: d.amount, status: "promised", date: d.date,
                                      dueAt: isoString(Date().addingTimeInterval(86400)))
            }
            return
        }
        await act(["type": "updateDeal", "id": d.id, "status": "promised", "dueAt": isoString(Date().addingTimeInterval(86400))], ok: "Платёж снова ждёт оплату")
    }

    func updateDeal(_ d: Deal, amount: Double, productId: String?, method: String?) async {
        PayBook.shared.setDeal(d.id, method: method, note: nil)
        if fixture {
            if let i = state.deals.firstIndex(where: { $0.id == d.id }) {
                state.deals[i] = Deal(id: d.id, contactId: d.contactId, productId: productId, amount: amount, status: d.status, date: d.date, dueAt: d.dueAt)
            }
            show("Платёж изменён"); return
        }
        var body: [String: Any] = ["type": "updateDeal", "id": d.id, "amount": amount]
        body["productId"] = productId ?? NSNull()
        if PayBook.shared.server == true { body["methodId"] = method ?? NSNull() }
        await act(body, ok: "Платёж изменён")
    }

    func removeDeal(_ d: Deal) async {
        if fixture { state.deals.removeAll { $0.id == d.id }; show("Платёж удалён"); return }
        await act(["type": "removeDeal", "id": d.id], ok: "Платёж удалён")
    }

    /// Записать оплату вручную (без счёта в чат).
    func recordPayment(contactId: String, productId: String?, amount: Double, paid: Bool, method: String?, service: String?) async -> Bool {
        if fixture {
            let id = "d\(Int.random(in: 100...999))"
            state.deals.append(Deal(id: id, contactId: contactId, productId: productId, amount: amount, status: paid ? "paid" : "promised",
                                    date: isoString(Date()), dueAt: paid ? nil : isoString(Date().addingTimeInterval(86400))))
            PayBook.shared.setDeal(id, method: method, note: service)
            show(paid ? "Оплата записана" : "Платёж ждёт оплату")
            return true
        }
        let before = Set(state.deals.map(\.id))
        var body: [String: Any] = paid
            ? ["type": "pay", "contactId": contactId, "amount": amount]
            : ["type": "promise", "contactId": contactId, "amount": amount, "remindAt": isoString(Date().addingTimeInterval(86400))]
        body["productId"] = productId ?? NSNull()
        let ok = await act(body, ok: paid ? "Оплата записана" : "Платёж ждёт оплату")
        if ok, let d = state.deals.first(where: { !before.contains($0.id) && $0.contactId == contactId }) {
            PayBook.shared.setDeal(d.id, method: method, note: service)
        }
        return ok
    }

    // MARK: услуги (товары на сервере)

    func saveService(id: String?, name: String, price: Double, extra: ServiceExtra) async -> Bool {
        var body: [String: Any] = ["name": name, "price": price, "priceFrom": extra.priceFrom, "description": extra.about]
        body["sessions"] = extra.sessions ?? NSNull()
        body["methodId"] = PayBook.shared.server == true ? (extra.methodId ?? NSNull()) : NSNull()
        if fixture {
            let pid = id ?? "p\(Int.random(in: 100...999))"
            if let i = state.products.firstIndex(where: { $0.id == pid }) { state.products[i] = Product(id: pid, name: name, price: price) }
            else { state.products.append(Product(id: pid, name: name, price: price)) }
            PayBook.shared.setExtra(pid, extra)
            show(id == nil ? "Услуга «\(name)» создана" : "Услуга сохранена")
            return true
        }
        let before = Set(state.products.map(\.id))
        if let id {
            body["type"] = "updateProduct"; body["id"] = id
            guard await act(body, ok: "Услуга сохранена") else { return false }
            PayBook.shared.setExtra(id, extra)
        } else {
            body["type"] = "addProduct"
            if price < 1 { body["price"] = 1 }
            guard await act(body, ok: "Услуга «\(name)» создана") else { return false }
            if let p = state.products.first(where: { !before.contains($0.id) }) { PayBook.shared.setExtra(p.id, extra) }
        }
        return true
    }

    func removeService(_ p: Product) async {
        if fixture { state.products.removeAll { $0.id == p.id }; show("Услуга удалена"); return }
        await act(["type": "removeProduct", "id": p.id], ok: "Услуга удалена")
    }
}
