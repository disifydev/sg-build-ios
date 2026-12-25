import Foundation

/// Обрыв связи: запрос не дошёл или не вернулся ответ. Отказ сервера сюда не относится.
func isLinkError(_ e: Error) -> Bool { (e as NSError).domain == NSURLErrorDomain }

/// Что было до действия. По нему видно, выполнилось ли действие, если ответ сервера потерялся:
/// повтор не должен записать вторую оплату, второе напоминание или вторую папку.
struct ActionMark {
    /// действия, где сервер сам ходит в мессенджер или правит много записей: им ждём дольше
    static let slow: Set<String> = ["updateContact", "blockContact", "merge", "removeContact", "renameCollection", "deleteCollection", "removeFolder"]

    let type: String
    let body: [String: Any]
    private let ids: Set<String>
    private let order: [String]

    init(_ body: [String: Any], _ s: AppState) {
        self.body = body
        type = body["type"] as? String ?? ""
        order = s.folders.map(\.id)
        switch type {
        case "pay": ids = Set(s.deals.filter { $0.status == "paid" }.map(\.id))
        case "remind": ids = Set(s.reminders.map(\.id))
        case "addFolder": ids = Set(s.folders.map(\.id))
        case "addTemplate": ids = Set(s.templates.map(\.id))
        case "addProduct": ids = Set(s.products.map(\.id))
        default: ids = []
        }
    }

    private func text(_ k: String) -> String { body[k] as? String ?? "" }
    private var amount: Double { (body["amount"] as? NSNumber)?.doubleValue ?? 0 }
    private func same(_ iso: String?, _ k: String) -> Bool {
        guard let a = parseISO(iso), let b = parseISO(text(k)) else { return false }
        return abs(a.timeIntervalSince(b)) < 2
    }

    /// Новые оплаты этого клиента на ту же сумму.
    func paid(in s: AppState) -> [Deal] {
        guard type == "pay" else { return [] }
        return s.deals.filter { $0.status == "paid" && $0.contactId == text("contactId") && $0.amount == amount && !ids.contains($0.id) }
    }

    /// Повтор такого действия добавил бы лишнюю запись, поэтому сначала смотрим, не выполнилось ли оно.
    /// Остальные (папка клиента, метки, удаление…) от повтора не меняются — их просто шлём снова.
    var once: Bool { ["pay", "promise", "remind", "addFolder", "addTemplate", "addProduct", "moveFolder", "merge"].contains(type) }

    /// Действие уже выполнено на сервере.
    func landed(in s: AppState) -> Bool {
        switch type {
        case "pay": return !paid(in: s).isEmpty
        case "promise": return s.deals.contains { $0.status == "promised" && $0.contactId == text("contactId") && $0.amount == amount && same($0.dueAt, "remindAt") }
        case "remind": return s.reminders.contains { !ids.contains($0.id) && $0.contactId == text("contactId") && $0.text == text("text") && same($0.at, "at") }
        case "addFolder": return s.folders.contains { !ids.contains($0.id) && $0.name == text("name") }
        case "addTemplate": return s.templates.contains { !ids.contains($0.id) && $0.title == text("title") && $0.text == text("text") }
        case "addProduct": return s.products.contains { !ids.contains($0.id) && $0.name == text("name") }
        case "moveFolder": return s.folders.map(\.id) != order
        case "merge": return !s.contacts.contains { $0.id == text("dropId") }
        default: return false
        }
    }
}

/// Действие с повтором при обрыве. Перед каждым повтором спрашиваем у сервера, не выполнилось ли оно в прошлый раз.
/// nil — человек отказался от повтора. Отказ сервера выбрасывается как есть.
@MainActor
func resend(_ mark: ActionMark, send: (_ again: Bool) async throws -> AppState, fresh: () async throws -> AppState,
            ask: (Error) async -> Bool) async throws -> (state: AppState, again: Bool)? {
    var again = false
    while true {
        do {
            if again, mark.once {
                let s = try await fresh()
                if mark.landed(in: s) { return (s, true) }
            }
            return (try await send(again), again)
        } catch {
            guard isLinkError(error), !Task.isCancelled else { throw error }
            guard await ask(error) else { return nil }
            again = true
        }
    }
}
