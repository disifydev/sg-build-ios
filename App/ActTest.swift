#if DEBUG
import Foundation

/// Проверка «нажал — не дошло — повторил» на настоящем Store: вместо сети поддельный сервер, который теряет запросы и ответы.
/// Запуск в симуляторе: -fixture -acttest. Итог — Documents/acttest.txt. В сборку для людей не попадает.
final class FakeNet: URLProtocol {
    enum Mode { case ok, dropped, lost, late, forbidden, hang }
    nonisolated(unsafe) static var on = false
    nonisolated(unsafe) static var state = AppState.empty
    nonisolated(unsafe) static var script: [Mode] = []
    nonisolated(unsafe) static var posts = 0
    nonisolated(unsafe) static var delayed: [String: Any]?

    override class func canInit(with request: URLRequest) -> Bool { on }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func reply(_ code: Int, _ data: Data) {
        let r = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        let whole = { try! JSONEncoder().encode(ActionResponse(state: Self.state)) }
        let path = request.url?.path ?? ""
        if path.contains("/events") { return } // живой поток молчит
        if path.contains("/state") { return reply(200, whole()) }
        guard path.contains("/actions") else { return reply(404, Data("{}".utf8)) }
        Self.posts += 1
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); var buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { body.append(contentsOf: buf[0..<n]) }
            s.close()
        }
        let a = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let timeout = URLError(.timedOut)
        switch Self.script.isEmpty ? .ok : Self.script.removeFirst() {
        case .ok:
            Self.perform(a)
            if let d = Self.delayed { Self.delayed = nil; Self.perform(d) }
            reply(200, whole())
        case .dropped: client?.urlProtocol(self, didFailWithError: timeout)
        case .lost: Self.perform(a); client?.urlProtocol(self, didFailWithError: timeout)
        case .late: Self.delayed = a; client?.urlProtocol(self, didFailWithError: timeout)
        case .forbidden: reply(403, Data(#"{"error":"Нельзя"}"#.utf8))
        case .hang: break
        }
    }

    /// Как на сервере (addPayment, moveContact, addReminder, removeDeal).
    private static func perform(_ a: [String: Any]) {
        let c = a["contactId"] as? String ?? ""
        func move(_ f: String) { for i in state.contacts.indices where state.contacts[i].id == c { state.contacts[i] = state.contacts[i].with(folderId: f) } }
        switch a["type"] as? String {
        case "pay":
            let had = state.deals.contains { $0.contactId == c && $0.status == "paid" }
            let sum = (a["amount"] as? NSNumber)?.doubleValue ?? 0
            state.deals.append(Deal(id: UUID().uuidString, contactId: c, productId: nil, amount: sum, status: "paid", date: isoString(Date()), dueAt: nil))
            move(had ? "f_repeat" : "f_paid")
        case "move": move(a["folderId"] as? String ?? "")
        case "remind": state.reminders.append(Reminder(id: UUID().uuidString, contactId: c, at: a["at"] as? String ?? "", text: a["text"] as? String ?? "", done: false))
        case "removeDeal": state.deals.removeAll { $0.id == a["id"] as? String }
        default: break
        }
    }
}

@MainActor
enum ActTest {
    static func run(_ store: Store) async {
        var out: [String] = []
        let start = store.state
        FakeNet.on = true
        store.fixture = false
        API.reconnect()
        let c = "c6" // без прошлых оплат
        func check(_ n: String, _ ok: Bool, _ info: String = "") { out.append((ok ? "ok   " : "FAIL ") + n + (ok ? "" : " · " + info)) }
        func reset(_ m: [FakeNet.Mode]) {
            FakeNet.state = start; FakeNet.script = m; FakeNet.posts = 0; FakeNet.delayed = nil
            store.state = start; store.toast = nil; store.dealDraft = [c: 700]
        }
        func until(_ f: () -> Bool) async -> Bool {
            for _ in 0..<60 { if f() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
            return f()
        }
        func sums() -> Int { FakeNet.state.deals.filter { $0.contactId == c && $0.status == "paid" && $0.amount == 700 }.count }
        func folder() -> String { store.contact(c)?.folderId ?? "-" }
        func pay() -> Task<Bool, Never> { Task { await store.recordPayment(c, amount: 700) } }
        let base = sums(), oldFolder = folder()

        reset([.ok])
        var t = pay(); var r = await t.value
        check("связь есть: одна оплата, папка сменилась", r && sums() == base + 1 && folder() != oldFolder && store.dealDraft[c] == nil, "\(r) \(sums()) \(folder())")

        reset([.dropped])
        t = pay()
        check("не дошло: видна плашка, сумма на месте", await until { store.retryAsk } && store.dealDraft[c] == 700)
        store.answerRetry(true); r = await t.value
        check("повтор: ровно одна оплата", r && sums() == base + 1 && FakeNet.posts == 2 && store.toast?.ok == true, "\(r) \(sums()) \(FakeNet.posts)")

        reset([.lost])
        t = pay(); _ = await until { store.retryAsk }
        store.answerRetry(true); r = await t.value
        check("ответ потерялся: повтор не пишет вторую", r && sums() == base + 1 && FakeNet.posts == 1, "\(r) \(sums()) \(FakeNet.posts)")

        reset([.dropped, .dropped, .lost])
        t = pay()
        for _ in 0..<3 { _ = await until { store.retryAsk }; store.answerRetry(true) }
        r = await t.value
        check("три обрыва подряд: одна оплата", r && sums() == base + 1 && FakeNet.posts == 3, "\(r) \(sums()) \(FakeNet.posts)")

        reset([.dropped])
        t = pay(); _ = await until { store.retryAsk }
        store.answerRetry(false); r = await t.value
        check("закрыл плашку: оплаты нет, сумма осталась", !r && sums() == base && store.dealDraft[c] == 700 && !store.retryAsk)

        reset([.forbidden])
        r = await pay().value
        check("отказ сервера: без плашки связи", !r && !store.retryAsk && store.toast?.ok == false && FakeNet.posts == 1)

        reset([.dropped])
        let m = Task { await store.perform([["type": "move", "contactId": c, "folderId": "f_rejected"]], contactId: c, ok: "ок") }
        _ = await until { store.retryAsk }
        store.answerRetry(false); _ = await m.value
        check("папка не сохранилась: клиент сразу на старом месте", folder() == oldFolder, folder())

        reset([.lost])
        let at = isoString(Date().addingTimeInterval(3600))
        let rem = Task { await store.perform([["type": "remind", "contactId": c, "at": at, "text": "Проверка"]], contactId: c, ok: "ок") }
        _ = await until { store.retryAsk }
        store.answerRetry(true); _ = await rem.value
        check("напоминание не задвоилось", FakeNet.state.reminders.filter { $0.text == "Проверка" }.count == 1)

        reset([.dropped])
        t = pay(); _ = await until { store.retryAsk }
        let was = store.relayOn
        store.retryWithRelay(); r = await t.value
        check("«Включить прокси» сам повторяет оплату", r && store.relayOn != was && sums() == base + 1, "\(r) \(sums())")
        store.setRelay(was)
        _ = await until { !store.loading }

        reset([.hang])
        t = pay(); _ = await until { FakeNet.posts == 1 }
        store.setRelay(!was); r = await t.value
        check("прокси включили посреди запроса: нажатие не потерялось", r && sums() == base + 1, "\(r) \(sums())")
        store.setRelay(was)
        _ = await until { !store.loading }
        try? await Task.sleep(nanoseconds: 500_000_000)

        reset([.late])
        t = pay(); _ = await until { store.retryAsk }
        store.answerRetry(true); r = await t.value
        let told = await until { store.toast?.text == "Оплата записалась дважды" }
        check("первый запрос дошёл позже: об этом сказано", r && told && sums() == base + 2, "\(r) \(sums()) \(store.toast?.text ?? "-")")
        store.toast?.undo?()
        _ = await until { sums() == base + 1 && folder() == "f_paid" }
        check("«Убрать» оставляет одну оплату", sums() == base + 1 && folder() == "f_paid", "\(sums()) \(folder())")

        out.append(out.contains { $0.hasPrefix("FAIL") } ? "ИТОГ: есть ошибки" : "ИТОГ: всё прошло")
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? out.joined(separator: "\n").write(to: dir.appendingPathComponent("acttest.txt"), atomically: true, encoding: .utf8)
        FakeNet.on = false
        store.stopLive()
        store.dealDraft = [:]
        store.fixture = true
        store.state = start
    }
}
#endif
