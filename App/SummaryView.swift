import SwiftUI

/// Сводка по макету iOS 26: сегменты Сегодня / Неделя / Месяц, плитки 2×2 (выручка залита акцентом),
/// встречи сегодня, «Написать сегодня», «Ждут ответа» (только на «Сегодня»), входящие по дням, каналы.
struct SummaryView: View {
    @Environment(Store.self) private var store
    @State private var period = "today"

    private struct NetShare: Identifiable { let net: String; let n: Int; var id: String { net } }
    private struct Todo: Identifiable { let id: String; let contactId: String; let text: String }

    private struct Stats {
        var leads = 0
        var leadsPrev = 0
        var waiting: [Conversation] = []
        var waitingLong = 0
        var revenue: Double = 0
        var revenuePrev: Double = 0
        var avgReply: TimeInterval?
        var avgReplyPrev: TimeInterval?
        var conversion: Int = 0
        var byDay: [Int] = Array(repeating: 0, count: 7)
        var nets: [NetShare] = []
        var msgs = 0
        var peak: Int?
    }

    private var span: (Date, Date) {
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        switch period {
        case "week": return (Store.monday(of: now), now)
        case "month":
            let m = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? today
            return (m, now)
        default: return (today, now)
        }
    }

    private var prevSpan: (Date, Date) {
        let cal = Calendar.current
        let (a, _) = span
        switch period {
        case "week": return (cal.date(byAdding: .day, value: -7, to: a) ?? a, a)
        case "month": return (cal.date(byAdding: .month, value: -1, to: a) ?? a, a)
        default: return (cal.date(byAdding: .day, value: -1, to: a) ?? a, a)
        }
    }

    private func inRange(_ d: Date, _ r: (Date, Date)) -> Bool { d >= r.0 && d < r.1.addingTimeInterval(1) }

    /// Среднее время ответа: от входящего до нашего следующего сообщения.
    private func avgReply(_ r: (Date, Date)) -> TimeInterval? {
        var sum: TimeInterval = 0
        var n = 0
        for c in store.state.conversations {
            var pendingIn: Date?
            for m in c.messages {
                if !m.isOut {
                    if pendingIn == nil { pendingIn = m.date }
                } else if let t = pendingIn {
                    if inRange(t, r) { sum += max(0, m.date.timeIntervalSince(t)); n += 1 }
                    pendingIn = nil
                }
            }
        }
        return n > 0 ? sum / Double(n) : nil
    }

    private func compute() -> Stats {
        let s = store.state
        let r = span, p = prevSpan
        var st = Stats()
        st.leads = s.contacts.filter { inRange($0.first, r) }.count
        st.leadsPrev = s.contacts.filter { inRange($0.first, p) }.count
        st.waiting = s.conversations
            .filter { !$0.isArchived && $0.last.map { !$0.isOut } == true }
            .sorted { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }
        st.waitingLong = st.waiting.filter { ($0.last?.date ?? Date()) < Date().addingTimeInterval(-3600) }.count
        st.revenue = s.deals.filter { $0.status == "paid" && inRange($0.day, r) }.reduce(0) { $0 + $1.amount }
        st.revenuePrev = s.deals.filter { $0.status == "paid" && inRange($0.day, p) }.reduce(0) { $0 + $1.amount }
        st.avgReply = avgReply(r)
        st.avgReplyPrev = avgReply(p)
        let paidContacts = Set(s.deals.filter { $0.status == "paid" && inRange($0.day, r) }.map(\.contactId))
        let newIds = Set(s.contacts.filter { inRange($0.first, r) }.map(\.id))
        st.conversion = newIds.isEmpty ? 0 : Int((Double(newIds.intersection(paidContacts).count) / Double(newIds.count) * 100).rounded())
        var nets: [String: Int] = [:]
        var hours = Array(repeating: 0, count: 24)
        let cal = Calendar.current
        for c in s.conversations {
            for m in c.messages where !m.isOut && inRange(m.date, r) {
                nets[c.network, default: 0] += 1
                st.msgs += 1
                hours[cal.component(.hour, from: m.date)] += 1
                let wd = (cal.component(.weekday, from: m.date) + 5) % 7
                st.byDay[wd] += 1
            }
        }
        st.nets = nets.sorted { $0.value > $1.value }.map { NetShare(net: $0.key, n: $0.value) }
        if st.msgs > 0 {
            var best = 0, bestH = 0
            for h in 0..<22 {
                let v = hours[h] + hours[h + 1] + hours[h + 2]
                if v > best { best = v; bestH = h }
            }
            st.peak = best > 0 ? bestH : nil
        }
        return st
    }

    private func delta(_ now: Double, _ prev: Double) -> String? {
        guard prev > 0 else { return nil }
        let p = Int(((now - prev) / prev * 100).rounded())
        return (p >= 0 ? "+" : "−") + "\(abs(p))%"
    }

    private var prevName: String {
        switch period {
        case "week": return "к прошлой неделе"
        case "month": return "к прошлому месяцу"
        default: return "к вчера"
        }
    }

    private var todos: [Todo] {
        let cur = store.state.workspace?.currency
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        var out: [Todo] = store.openReminders
            .filter { $0.date < endOfDay }
            .sorted { $0.date < $1.date }
            .map { Todo(id: "r" + $0.id, contactId: $0.contactId, text: $0.text) }
        for d in store.state.deals where d.status == "promised" {
            let overdue = (parseISO(d.dueAt) ?? .distantFuture) < Date()
            let text = overdue ? "Просрочен счёт на " + Fmt.money(d.amount, currency: cur) : "Счёт на " + Fmt.money(d.amount, currency: cur) + " ждёт оплаты"
            out.append(Todo(id: "d" + d.id, contactId: d.contactId, text: text))
        }
        return Array(out.prefix(6))
    }

    var body: some View {
        let st = compute()
        let cur = store.state.workspace?.currency
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                GlassSegment(items: [("today", "Сегодня"), ("week", "Неделя"), ("month", "Месяц")], selection: $period)
                    .padding(.top, 8)
                    .accessibilityIdentifier("summary-period")
                if !store.findings.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(store.findings.prefix(3)) { f in FindingCard(f: f) }
                    }
                    .padding(.top, 16)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: store.findings.count)
                }
                tiles(st, cur).padding(.top, 16)
                if period == "today" {
                    meetings
                    writeToday
                    waiting(st)
                } else {
                    chartCard(st)
                }
                netsCard(st)
                Color.clear.frame(height: 24)
            }
            .padding(.horizontal, 16)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: period)
        }
        .refreshable { await store.loadState(force: true); await store.loadLessons() }
        .screenBackground(store.wall)
        .navigationTitle("Сводка")
        .navigationBarTitleDisplayMode(.large)
        .task { if store.lessons.isEmpty { await store.loadLessons() } }
        .onAppear {
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-period"), i + 1 < a.count { period = a[i + 1] }
            #endif
        }
    }

    // MARK: плитки

    private func tiles(_ st: Stats, _ cur: String?) -> some View {
        let leadDiff = st.leads - st.leadsPrev
        let leadNote: String? = period == "today"
            ? (leadDiff == 0 ? "как вчера" : (leadDiff > 0 ? "+\(leadDiff) " : "−\(-leadDiff) ") + prevName)
            : delta(Double(st.leads), Double(st.leadsPrev))
        let revNote: String? = delta(st.revenue, st.revenuePrev).map { $0 + " " + prevName }
        var replyNote: String?
        var replyGood = true
        if let a = st.avgReply, let b = st.avgReplyPrev, abs(a - b) >= 60 {
            replyGood = a < b
            replyNote = (a < b ? "быстрее на " : "медленнее на ") + Fmt.duration(abs(a - b))
        }
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
            Tile(label: "Новые обращения", value: "\(st.leads)", note: leadNote, noteColor: leadDiff >= 0 ? Pal.green : Pal.red)
            Tile(label: "Ждут ответа", value: "\(st.waiting.count)",
                 note: st.waitingLong > 0 ? "\(st.waitingLong) дольше часа" : (st.waiting.isEmpty ? "всем ответили" : "все свежие"),
                 noteColor: st.waitingLong > 0 ? Pal.red : Pal.green)
            Tile(label: "Выручка", value: Fmt.money(st.revenue, currency: cur), note: revNote, filled: true)
            if period == "today" {
                Tile(label: "Ответ в среднем", value: st.avgReply.map { Fmt.duration($0) } ?? "—", note: replyNote, noteColor: replyGood ? Pal.green : Pal.red)
            } else {
                Tile(label: "Конверсия в оплату", value: "\(st.conversion)%", note: st.leads > 0 ? "из \(st.leads) новых" : nil)
            }
        }
    }

    // MARK: встречи сегодня

    @ViewBuilder private var meetings: some View {
        let list = store.lessons(on: Date())
        Cap("Встречи сегодня")
        VStack(spacing: 0) {
            if list.isEmpty {
                GroupRow(first: true) {
                    Text("Сегодня встреч нет").foregroundStyle(Pal.fg2)
                    Spacer()
                }
            }
            let nextId: String? = list.first { $0.start > Date() }?.id
            ForEach(Array(list.enumerated()), id: \.element.id) { i, l in
                let past = l.end < Date()
                Button { store.tab = .schedule } label: {
                    GroupRow(first: i == 0, sep: 90) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(Fmt.hm(l.start)).font(Typo.body(17, .semibold)).monospacedDigit()
                            Text("\(l.minutes) мин").font(Typo.body(12)).foregroundStyle(Pal.fg2)
                        }
                        .frame(width: 60, alignment: .leading)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(store.name(store.contact(l.contactId))).lineLimit(1)
                            Text(store.subject(of: l)?.name ?? "Встреча").font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if past {
                            Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pal.fg2)
                        } else if l.id == nextId {
                            Text("Далее").font(Typo.body(12, .semibold)).foregroundStyle(Pal.acc)
                                .padding(.horizontal, 8).frame(height: 22)
                                .background(Capsule().fill(Pal.acc.opacity(0.12)))
                        }
                    }
                    .foregroundStyle(past ? Pal.fg2 : Pal.fg)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
            }
        }
        .card()
    }

    // MARK: написать сегодня

    @ViewBuilder private var writeToday: some View {
        let list = todos
        if !list.isEmpty {
            Cap("Написать сегодня")
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    let c = store.contact(t.contactId)
                    GroupRow(first: i == 0, sep: 74) {
                        ZStack(alignment: .bottomTrailing) {
                            Avatar(name: store.name(c), hue: c?.displayHue ?? 200, url: c?.avatar, size: 44)
                            if let conv = store.mainConversation(of: t.contactId) { NetBadge(net: conv.network).scaleEffect(0.8).offset(x: 3, y: 3) }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.name(c)).font(Typo.body(17, .semibold)).lineLimit(1)
                            Text(t.text).font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button {
                            haptic()
                            if let conv = store.mainConversation(of: t.contactId) { store.tab = .chats; store.chatsPath = [.chat(conv.id)] }
                        } label: {
                            Text("Написать").font(Typo.body(15, .semibold)).foregroundStyle(Pal.acc)
                                .padding(.horizontal, 14).frame(height: 34)
                                .background(Capsule().fill(Pal.field))
                        }
                        .buttonStyle(PressStyle())
                    }
                    .padding(.vertical, 4)
                }
            }
            .card()
        }
    }

    // MARK: ждут ответа

    @ViewBuilder private func waiting(_ st: Stats) -> some View {
        if !st.waiting.isEmpty {
            Cap("Ждут ответа")
            VStack(spacing: 0) {
                ForEach(Array(st.waiting.prefix(5).enumerated()), id: \.element.id) { i, conv in
                    let c = store.contact(conv.contactId)
                    Button { store.tab = .chats; store.chatsPath = [.chat(conv.id)] } label: {
                        GroupRow(first: i == 0, sep: 74) {
                            ZStack(alignment: .bottomTrailing) {
                                Avatar(name: store.name(c), hue: c?.displayHue ?? 200, url: c?.avatar, size: 44)
                                NetBadge(net: conv.network).scaleEffect(0.8).offset(x: 3, y: 3)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                HStack {
                                    Text(store.name(c)).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(Fmt.when(conv.last?.date ?? Date())).font(Typo.body(14)).foregroundStyle(Pal.fg2)
                                }
                                Text(conv.last?.preview ?? "").font(Typo.body(15)).foregroundStyle(Pal.fg2).lineLimit(1)
                            }
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                }
            }
            .card()
        }
    }

    // MARK: входящие по дням

    private func chartCard(_ st: Stats) -> some View {
        let mx = max(1, st.byDay.max() ?? 1)
        let todayIdx = (Calendar.current.component(.weekday, from: Date()) + 5) % 7
        let names = ["пн", "вт", "ср", "чт", "пт", "сб", "вс"]
        return VStack(alignment: .leading, spacing: 2) {
            Text("Входящие по дням").font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
            Text("по дням недели").font(Typo.body(13)).foregroundStyle(Pal.fg2)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<7, id: \.self) { i in
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(i == todayIdx ? Pal.acc : Pal.fill)
                            .frame(height: max(6, 110 * CGFloat(st.byDay[i]) / CGFloat(mx)))
                        Text(names[i]).font(Typo.body(11)).foregroundStyle(Pal.fg2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 140, alignment: .bottom)
            .padding(.top, 12)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .padding(.top, 24)
    }

    // MARK: каналы

    private func netsCard(_ st: Stats) -> some View {
        let title = period == "today" ? "Каналы сегодня" : (period == "week" ? "Каналы этой недели" : "Каналы этого месяца")
        return VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Typo.body(17, .semibold)).foregroundStyle(Pal.fg)
            Text(ruCount(st.msgs, "сообщение", "сообщения", "сообщений")).font(Typo.body(13)).foregroundStyle(Pal.fg2)
                .padding(.bottom, 10)
            if st.nets.isEmpty {
                Text("Входящих пока нет").font(Typo.body(15)).foregroundStyle(Pal.fg2).padding(.vertical, 6)
            }
            ForEach(st.nets) { row in
                let n = NetInfo.of(row.net)
                let share = Double(row.n) / Double(max(1, st.msgs))
                HStack(spacing: 10) {
                    Image(systemName: n.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(Circle().fill(n.color))
                    Text(n.name).font(Typo.body(15)).foregroundStyle(Pal.fg).frame(width: 92, alignment: .leading).lineLimit(1)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Pal.fill)
                            Capsule().fill(n.color).frame(width: max(6, g.size.width * share))
                        }
                    }
                    .frame(height: 8)
                    Text("\(Int((share * 100).rounded()))%").font(Typo.body(15)).foregroundStyle(Pal.fg2).monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                .frame(height: 30)
            }
            if let h = st.peak {
                Rectangle().fill(Pal.line).frame(height: 0.5).padding(.vertical, 10)
                HStack(spacing: 6) {
                    Image(systemName: "clock").font(.system(size: 13)).foregroundStyle(Pal.fg2)
                    (Text("Самое загруженное время: ").foregroundColor(Pal.fg2) + Text(String(format: "с %02d:00 до %02d:00", h, h + 3)).foregroundColor(Pal.fg).bold())
                        .font(Typo.body(13))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .padding(.top, 24)
    }
}
