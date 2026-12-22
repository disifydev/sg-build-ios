import SwiftUI

// Экраны «Работа» в стиле приложения: расписание, классы и предметы, сотрудники; карточка найденной оплаты.

/// Найденная ИИ оплата: «Записать» / «Не оплата», дубль чека помечен.
struct FindingCard: View {
    @Environment(Store.self) private var store
    let f: PaymentFinding

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RowIcon(system: "sparkle", color: Pal.mint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Найдена оплата: " + Fmt.money(f.amount ?? 0, currency: f.currency ?? store.state.workspace?.currency))
                        .font(Typo.body(15, .semibold)).foregroundStyle(Pal.fg)
                    Text([f.payer ?? store.contact(f.contactId).map { store.name($0) }, f.source == "receipt" ? "чек" : "из переписки", f.purpose]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(2)
                }
            }
            if f.duplicateOf != nil {
                Text("Похоже на повтор уже записанного чека").font(Typo.body(12.5)).foregroundStyle(Pal.danger)
            }
            HStack(spacing: 8) {
                Button { Task { await store.acceptFinding(f, true) } } label: {
                    Text("Записать").font(Typo.body(14, .semibold)).padding(.horizontal, 16).frame(height: 36).primaryFill(18)
                }
                .buttonStyle(PressStyle())
                PillButton(action: { Task { await store.acceptFinding(f, false) } }) { Text("Не оплата").font(Typo.body(14, .medium)) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassRect(22)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
}

// MARK: - расписание

struct ScheduleView: View {
    @Environment(Store.self) private var store
    /// Вкладка «Расписание» — большой заголовок и системная панель; из других мест — свой верх с «назад».
    var root = false
    @State private var day = Calendar.current.startOfDay(for: Date())
    /// новая встреча: с «+» без времени, с нажатия на свободный час — сразу на него
    private struct NewSlot: Identifiable { let id = UUID(); let at: Date? }
    @State private var adding: NewSlot?
    @State private var lessonOpen: Lesson?
    /// неделя в полосе дней относительно текущей
    @State private var week: Int? = 0

    private static let monthNames = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
    private static let monthGen = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"]

    var body: some View {
        let list = store.lessons(on: day)
        let content = VStack(spacing: 0) {
            weekStrip.padding(.bottom, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(dayTitle(day)).font(Typo.body(20, .bold)).foregroundStyle(Pal.fg)
                                .contentTransition(.numericText())
                            Spacer()
                            Text(countLine(list)).font(Typo.body(14)).foregroundStyle(Pal.fg2).monospacedDigit()
                        }
                        .padding(.horizontal, 4).padding(.top, 14).padding(.bottom, 12)
                        if let e = store.lessonsError, list.isEmpty {
                            EmptyNote(text: e).card()
                        } else {
                            if list.isEmpty {
                                Text("Свободный день. Нажмите на час, чтобы добавить встречу").font(Typo.body(15)).foregroundStyle(Pal.fg2)
                                    .padding(.horizontal, 4).padding(.bottom, 12)
                            }
                            DayTimeline(day: day, lessons: list, onOpen: { lessonOpen = $0 }, onAdd: { d in haptic(); adding = NewSlot(at: d) })
                                .id(day)
                                .transition(.opacity)
                        }
                        Color.clear.frame(height: 40)
                    }
                    .padding(.horizontal, 16)
                }
                .refreshable { await store.loadLessons() }
                .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { v in
                    // смахнуть ленту вбок — соседний день
                    guard abs(v.translation.width) > 70, abs(v.translation.width) > abs(v.translation.height) * 2 else { return }
                    pick(Calendar.current.date(byAdding: .day, value: v.translation.width < 0 ? 1 : -1, to: day) ?? day)
                })
                .onAppear { focus(proxy, list) }
                .onChange(of: day) { _, d in focus(proxy, store.lessons(on: d)) }
            }
        }

        Group {
            if root {
                content.tabHeader {
                    TabHeader(title: "Расписание", subtitle: monthTitle) {
                        HStack(spacing: 8) {
                            if !Calendar.current.isDateInToday(day) {
                                PillButton(action: { pick(Date()) }) { Text("Сегодня") }
                                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                            }
                            Button { haptic(); adding = NewSlot(at: nil) } label: {
                                Image(icon: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Pal.onAcc)
                                    .frame(width: 44, height: 44).background(Circle().fill(Pal.acc)).contentShape(Circle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Добавить встречу")
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ScreenHeader(title: "Расписание") { CircleButton(system: "plus", iconSize: 18) { adding = NewSlot(at: nil) } }
                    content
                }
            }
        }
        .screenBackground(store.wall)
        .task { await store.loadLessons(week: day) }
        .onChange(of: day) { _, d in
            if Store.monday(of: d) != store.lessonsWeek { Task { await store.loadLessons(week: d) } }
        }
        .sheet(item: $adding) { a in LessonEditSheet(lesson: nil, day: day, startAt: a.at) }
        .sheet(item: $lessonOpen) { l in LessonSheet(lesson: l) }
    }

    private var monthTitle: String {
        let c = Calendar.current.dateComponents([.month, .year], from: day)
        return Self.monthNames[max(0, (c.month ?? 1) - 1)] + " \(c.year ?? 2026)"
    }

    private static let thisMonday = Store.monday(of: Date())

    /// Выбрать день: полоса сама доезжает до его недели.
    private func pick(_ d: Date) {
        haptic()
        let start = Calendar.current.startOfDay(for: d)
        let days = Calendar.current.dateComponents([.day], from: Self.thisMonday, to: Store.monday(of: start)).day ?? 0
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            day = start
            week = Int((Double(days) / 7).rounded())
        }
    }

    /// К текущему часу сегодня, к первой встрече в другой день.
    private func focus(_ proxy: ScrollViewProxy, _ list: [Lesson]) {
        let hour: Int
        if Calendar.current.isDateInToday(day), Calendar.current.component(.hour, from: Date()) >= 6 { hour = Calendar.current.component(.hour, from: Date()) }
        else if let f = list.first { hour = Calendar.current.component(.hour, from: f.start) }
        else { return }
        DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("h\(max(0, hour - 1))", anchor: .top) } }
    }

    /// Недели листаются пальцем, как страницы: год назад и год вперёд.
    private var weekStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(-52...52, id: \.self) { w in
                    weekRow(Calendar.current.date(byAdding: .day, value: 7 * w, to: Self.thisMonday) ?? Self.thisMonday)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $week)
        .frame(height: 68)
        .onChange(of: week) { _, w in
            // пролистнули неделю — тот же день недели в ней
            guard let w else { return }
            let monday = Calendar.current.date(byAdding: .day, value: 7 * w, to: Self.thisMonday) ?? Self.thisMonday
            guard Store.monday(of: day) != monday else { return }
            let wd = (Calendar.current.component(.weekday, from: day) + 5) % 7
            haptic()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { day = Calendar.current.date(byAdding: .day, value: wd, to: monday) ?? monday }
        }
        .accessibilityHint("Смахните влево или вправо, чтобы сменить неделю")
    }

    private func weekRow(_ monday: Date) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { i in
                let d = Calendar.current.date(byAdding: .day, value: i, to: monday) ?? monday
                let on = Calendar.current.isDate(d, inSameDayAs: day)
                let n = store.lessons(on: d).count
                let today = Calendar.current.isDateInToday(d)
                Button { pick(d) } label: {
                    VStack(spacing: 4) {
                        Text(Fmt.weekdays[Calendar.current.component(.weekday, from: d) - 1]).font(Typo.body(12, .medium))
                            .foregroundStyle(on ? Pal.onAcc.opacity(0.8) : Pal.fg2)
                        Text("\(Calendar.current.component(.day, from: d))").font(.system(size: 19, weight: on || today ? .bold : .medium, design: .rounded)).monospacedDigit()
                            .foregroundStyle(on ? Pal.onAcc : (today ? Pal.acc : Pal.fg))
                        HStack(spacing: 3) {
                            ForEach(0..<min(3, n), id: \.self) { _ in Circle().fill(on ? Pal.onAcc : Pal.acc).frame(width: 4, height: 4) }
                        }
                        .frame(height: 4)
                    }
                    .frame(maxWidth: .infinity).frame(height: 66)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(on ? Pal.acc : (today ? Pal.acc.opacity(0.1) : .clear)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(dayTitle(d) + (n > 0 ? ", " + ruCount(n, "встреча", "встречи", "встреч") : ""))
            }
        }
        .padding(.horizontal, 12)
    }

    private func countLine(_ list: [Lesson]) -> String {
        if list.isEmpty { return "" }
        let mins = list.reduce(0) { $0 + $1.minutes }
        let h = mins / 60, m = mins % 60
        let dur = h > 0 ? "\(h) ч" + (m > 0 ? " \(m) мин" : "") : "\(m) мин"
        return "\(list.count) · \(dur)"
    }

    private func dayTitle(_ d: Date) -> String {
        let names = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
        let c = Calendar.current.dateComponents([.day, .month, .weekday], from: d)
        let date = "\(c.day ?? 1) " + Self.monthGen[max(0, (c.month ?? 1) - 1)]
        if Calendar.current.isDateInToday(d) { return "Сегодня, " + date }
        if Calendar.current.isDateInTomorrow(d) { return "Завтра, " + date }
        return names[(c.weekday ?? 1) - 1] + ", " + date
    }
}

/// День лентой по часам: встречи блоками по времени, рядом если пересекаются, красная черта «сейчас».
struct DayTimeline: View {
    @Environment(Store.self) private var store
    let day: Date
    let lessons: [Lesson]
    let onOpen: (Lesson) -> Void
    let onAdd: (Date) -> Void

    private static let hourH: CGFloat = 68
    private static let left: CGFloat = 52

    private struct Slot: Identifiable { let l: Lesson; let col: Int; let cols: Int; var id: String { l.id } }

    /// Встречи, которые пересекаются по времени, делят ширину.
    private var slots: [Slot] {
        var out: [Slot] = []
        var group: [(Lesson, Int)] = []
        var ends: [Date] = []
        func flush() {
            out += group.map { Slot(l: $0.0, col: $0.1, cols: max(1, ends.count)) }
            group = []; ends = []
        }
        for l in lessons {
            if let last = ends.max(), l.start >= last { flush() }
            if let c = ends.firstIndex(where: { $0 <= l.start }) { ends[c] = l.end; group.append((l, c)) }
            else { ends.append(l.end); group.append((l, ends.count - 1)) }
        }
        flush()
        return out
    }

    private var hours: ClosedRange<Int> {
        let cal = Calendar.current
        var lo = 8, hi = 21
        for l in lessons {
            lo = min(lo, cal.component(.hour, from: l.start))
            hi = max(hi, cal.isDate(l.end, inSameDayAs: day) ? cal.component(.hour, from: l.end) + 1 : 24)
        }
        if cal.isDateInToday(day) {
            let h = cal.component(.hour, from: Date())
            // глубокой ночью лента всё равно начинается с утра
            if h >= 6 { lo = min(lo, h) }
            hi = max(hi, h + 1)
        }
        return lo...min(24, max(hi, lo + 1))
    }

    private func y(_ d: Date, _ lo: Int) -> CGFloat {
        CGFloat(d.timeIntervalSince(Calendar.current.startOfDay(for: day)) / 3600 - Double(lo)) * Self.hourH
    }

    var body: some View {
        let range = hours
        let lo = range.lowerBound
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(lo..<range.upperBound, id: \.self) { h in
                    Button {
                        if let d = Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: day) { onAdd(d) }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Text(String(format: "%02d:00", h)).font(Typo.body(12)).monospacedDigit().foregroundStyle(Pal.fg2)
                                .frame(width: Self.left - 10, alignment: .leading).offset(y: -7)
                            Rectangle().fill(Pal.line).frame(height: 0.5)
                        }
                        .frame(height: Self.hourH, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(format: "Добавить встречу в %02d:00", h))
                    .id("h\(h)")
                }
            }
            GeometryReader { g in
                let w = g.size.width - Self.left
                ForEach(slots) { s in
                    let cw = w / CGFloat(s.cols)
                    block(s.l)
                        .frame(width: max(40, cw - 4), height: max(30, CGFloat(s.l.minutes) / 60 * Self.hourH - 3))
                        .offset(x: Self.left + cw * CGFloat(s.col), y: y(s.l.start, lo) + 1)
                }
                if Calendar.current.isDateInToday(day) {
                    TimelineView(.everyMinute) { t in
                        HStack(spacing: 0) {
                            Text(Fmt.hm(t.date)).font(Typo.body(11, .bold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 6).frame(height: 18).background(Capsule().fill(Pal.red))
                            Rectangle().fill(Pal.red).frame(height: 1.5)
                        }
                        .offset(y: y(t.date, lo) - 9)
                        .opacity(y(t.date, lo) >= 0 ? 1 : 0)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.top, 8)
    }

    private func block(_ l: Lesson) -> some View {
        let s = store.subject(of: l)
        let color = Color(css: s?.color ?? "#5E9C98")
        let past = l.end < Date()
        let short = l.minutes < 45
        return Button { haptic(); onOpen(l) } label: {
            HStack(spacing: 9) {
                Capsule().fill(color).frame(width: 4)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(store.lessonName(l)).font(Typo.body(15, .semibold)).foregroundStyle(Pal.fg).lineLimit(1)
                        if l.seriesId != nil { Image(icon: "repeat").font(.system(size: 10, weight: .semibold)).foregroundStyle(Pal.fg2) }
                        if short { Text(Fmt.hm(l.start)).font(Typo.body(12)).foregroundStyle(Pal.fg2).monospacedDigit() }
                    }
                    if !short {
                        Text((s.map { $0.name + " · " } ?? "") + Fmt.hm(l.start) + "–" + Fmt.hm(l.end)).font(Typo.body(13)).foregroundStyle(Pal.fg2).monospacedDigit().lineLimit(1)
                    }
                    if !short { Spacer(minLength: 0) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, short ? 5 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.26)))
            }
            .opacity(past ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

struct LessonSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let lesson: Lesson
    @State private var edit = false
    @State private var ask: String?   // "cancel" / "delete"

    var body: some View {
        let s = store.subject(of: lesson)
        SheetBox(title: store.lessonName(lesson), subtitle: (s.map { $0.name + " · " } ?? "") + Fmt.whenFull(lesson.start) + " · \(lesson.minutes) мин") {
            if let cid = lesson.conversationId {
                SheetOption(icon: "bubble.left", title: "Написать клиенту", action: {
                    dismiss()
                    store.open(.chat(cid))
                })
            }
            SheetOption(icon: "pencil", title: "Изменить встречу", action: { edit = true })
            SheetOption(icon: "arrow.right.circle", title: "Перенести на завтра", subtitle: Fmt.whenFull(lesson.start.addingTimeInterval(86400)), action: {
                dismiss()
                Task { _ = await store.moveLesson(lesson, start: lesson.start.addingTimeInterval(86400), minutes: lesson.minutes, subject: s?.name ?? "") }
            })
            SheetOption(icon: "xmark.circle", iconColor: Pal.apricot, title: "Отменить встречу", subtitle: "останется в истории отменённым", action: { ask = "cancel" })
            SheetOption(icon: "trash", iconColor: Pal.danger, title: "Удалить", color: Pal.danger, action: { ask = "delete" })
        }
        .sheet(isPresented: $edit) { LessonEditSheet(lesson: lesson, day: lesson.start) }
        .confirmationDialog(ask == "cancel" ? "Отменить встречу?" : "Удалить встречу?", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), titleVisibility: .visible) {
            let cancel = ask == "cancel"
            Button(lesson.seriesId != nil ? "Только это" : (cancel ? "Отменить" : "Удалить"), role: .destructive) { run(cancel: cancel, following: false) }
            if lesson.seriesId != nil {
                Button("Это и следующие", role: .destructive) { run(cancel: cancel, following: true) }
            }
            Button("Назад", role: .cancel) {}
        } message: { Text(lesson.contactId == nil && (lesson.memberIds ?? []).isEmpty ? "" : "Клиент не получит уведомление.") }
    }

    private func run(cancel: Bool, following: Bool) {
        dismiss()
        Task { await store.dropLesson(lesson, cancel: cancel, following: following) }
    }
}

/// Новая встреча или правка: название, клиенты из чатов (можно без клиента), день, время, любая длительность,
/// тип встречи, повтор (раз в N недель, дни недели, без конца / до даты / N раз).
struct LessonEditSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let lesson: Lesson?
    let day: Date
    var startAt: Date? = nil
    @State private var title = ""
    @State private var query = ""
    @State private var picked: [String] = []          // id клиентов
    @State private var date = Date()
    @State private var time = Date()
    @State private var minutes = 60
    @State private var subject = ""
    @State private var repeats = false
    @State private var every = 1
    @State private var weekdays: Set<Int> = []
    @State private var end = "never"                   // never / until / count
    @State private var until = Date().addingTimeInterval(86400 * 60)
    @State private var count = 10
    @State private var busy = false
    @State private var newType = false
    @State private var typeName = ""
    @State private var clash: String?

    private static let presets = [30, 45, 60, 90, 120]

    var body: some View {
        SheetBox(title: lesson == nil ? "Новая встреча" : "Изменить встречу") {
            label("Название")
            field("Например: пробный урок, разбор, созвон", text: $title)

            label(picked.count > 1 ? "Клиенты · группа" : "Клиент")
            if !picked.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(picked, id: \.self) { id in
                        Chip(text: store.name(store.contact(id)) + "  ✕", on: true, height: 32, fontSize: 13) {
                            picked.removeAll { $0 == id }
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            field(picked.isEmpty ? "Найти в чатах — или оставьте пустым" : "Добавить ещё клиента", text: $query)
            clientList

            label("Когда")
            HStack {
                DatePicker("", selection: $date, displayedComponents: .date).labelsHidden()
                DatePicker("", selection: $time, displayedComponents: .hourAndMinute).labelsHidden()
                Spacer()
            }
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .tint(Pal.acc)
            .padding(.horizontal, 8)

            label("Длительность")
            FlowLayout(spacing: 8) {
                ForEach(Self.presets, id: \.self) { m in
                    Chip(text: Self.dur(m), on: minutes == m, height: 32, fontSize: 13) { minutes = m }
                }
            }
            .padding(.horizontal, 4)
            Stepper(value: $minutes, in: 5...720, step: 5) {
                Text(Self.presets.contains(minutes) ? "Своя длительность" : "Своя: " + Self.dur(minutes))
                    .font(Typo.body(15)).foregroundStyle(Pal.fg)
            }
            .padding(.horizontal, 8).padding(.top, 6)

            label("Тип встречи")
            FlowLayout(spacing: 8) {
                ForEach(store.subjects, id: \.self) { s in
                    Chip(text: s.name, dot: Color(css: s.color), on: subject == s.name, height: 32, fontSize: 13) {
                        subject = subject == s.name ? "" : s.name
                    }
                }
                Chip(text: "+ Тип встречи", height: 32, fontSize: 13) { typeName = ""; newType = true }
            }
            .padding(.horizontal, 4)

            if lesson == nil { repeatBlock }

            Button { save(force: false) } label: {
                ZStack {
                    if busy { ProgressView().tint(Pal.onAcc) } else { Text("Сохранить").font(Typo.body(16, .semibold)) }
                }
                .frame(maxWidth: .infinity).frame(height: 50).primaryFill(16)
            }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .padding(.top, 14)
        }
        .alert("Новый тип встречи", isPresented: $newType) {
            TextField("Например: консультация", text: $typeName)
            Button("Отмена", role: .cancel) {}
            Button("Добавить") { addType() }
        }
        .alert("Время пересекается", isPresented: Binding(get: { clash != nil }, set: { if !$0 { clash = nil } })) {
            Button("Отмена", role: .cancel) {}
            Button("Сохранить всё равно") { save(force: true) }
        } message: { Text(clash ?? "") }
        .onAppear(perform: fill)
    }

    // MARK: части

    @ViewBuilder private var clientList: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let list = Array(store.state.contacts.filter { c in
                !picked.contains(c.id) && store.name(c).lowercased().contains(q) && store.mainConversation(of: c.id) != nil
            }.prefix(6))
            ForEach(list) { c in
                SheetOption(icon: "person.crop.circle", title: store.name(c), action: {
                    haptic(); picked.append(c.id); query = ""
                })
            }
            if list.isEmpty {
                Text("В чатах не нашлось").font(Typo.body(13)).foregroundStyle(Pal.fg3).padding(.horizontal, 8).padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var repeatBlock: some View {
        label("Повтор")
        Toggle(isOn: $repeats.animation(.snappy)) { Text("Повторять").font(Typo.body(15)).foregroundStyle(Pal.fg) }
            .tint(Pal.acc).padding(.horizontal, 8)
        if repeats {
            Stepper(value: $every, in: 1...8) {
                Text(every == 1 ? "Каждую неделю" : "Раз в " + ruCount(every, "неделю", "недели", "недель"))
                    .font(Typo.body(15)).foregroundStyle(Pal.fg)
            }
            .padding(.horizontal, 8).padding(.top, 4)
            HStack(spacing: 6) {
                ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { d in
                    let on = weekdays.contains(d)
                    Button {
                        haptic()
                        if on { weekdays.remove(d) } else { weekdays.insert(d) }
                    } label: {
                        Text(Fmt.weekdays[d]).font(Typo.body(13, .semibold))
                            .foregroundStyle(on ? Pal.onAcc : Pal.fg)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(on ? Pal.acc : Pal.fill))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 4).padding(.top, 6)
            Text(weekdays.isEmpty ? "Без выбора — в тот же день недели" : "По выбранным дням")
                .font(Typo.body(12)).foregroundStyle(Pal.fg3).padding(.horizontal, 8)
            label("Окончание")
            Picker("", selection: $end) {
                Text("Никогда").tag("never")
                Text("До даты").tag("until")
                Text("N раз").tag("count")
            }
            .pickerStyle(.segmented).padding(.horizontal, 4)
            switch end {
            case "until":
                DatePicker("Последний день", selection: $until, in: date..., displayedComponents: .date)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                    .font(Typo.body(15)).tint(Pal.acc).padding(.horizontal, 8).padding(.top, 6)
            case "count":
                Stepper(value: $count, in: 2...370) {
                    Text("Всего " + ruCount(count, "встреча", "встречи", "встреч")).font(Typo.body(15)).foregroundStyle(Pal.fg)
                }
                .padding(.horizontal, 8).padding(.top, 6)
            default:
                Text("Встречи будут созданы на год вперёд").font(Typo.body(12)).foregroundStyle(Pal.fg3).padding(.horizontal, 8).padding(.top, 4)
            }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(Typo.body(13, .medium)).foregroundStyle(Pal.fg2).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(Pal.fg3))
            .font(Typo.body(15)).foregroundStyle(Pal.fg)
            .padding(.horizontal, 14).frame(height: 46)
            .glass(.light, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .padding(.horizontal, 4)
    }

    static func dur(_ m: Int) -> String {
        if m < 60 { return "\(m) мин" }
        return m % 60 == 0 ? "\(m / 60) ч" : "\(m / 60) ч \(m % 60) мин"
    }

    // MARK: действия

    private func fill() {
        date = day
        time = startAt ?? Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: day) ?? day
        guard let l = lesson else { return }
        title = l.title ?? ""
        if let m = l.memberIds, !m.isEmpty { picked = m } else if let c = l.contactId { picked = [c] }
        date = l.start
        time = l.start
        minutes = l.minutes
        subject = store.subject(of: l)?.name ?? ""
    }

    private func addType() {
        let n = typeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if !store.subjects.contains(where: { $0.name.lowercased() == n.lowercased() }) {
            let colors = ["#86C7A6", "#9CC3D3", "#E2C06A", "#E9A37E", "#B9A6E0", "#E59AB0"]
            store.subjects.append(SubjectItem(name: n, color: colors[store.subjects.count % colors.count]))
            store.saveSubjects()
        }
        subject = store.subjects.first { $0.name.lowercased() == n.lowercased() }?.name ?? n
    }

    private func save(force: Bool) {
        let cal = Calendar.current
        let hm = cal.dateComponents([.hour, .minute], from: time)
        guard let start = cal.date(bySettingHour: hm.hour ?? 18, minute: hm.minute ?? 0, second: 0, of: date) else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if picked.isEmpty && name.isEmpty && subject.isEmpty {
            store.show("Выберите клиента или впишите название", ok: false)
            return
        }
        var rep: [String: Any]? = nil
        if lesson == nil && repeats {
            var r: [String: Any] = ["every": every]
            if !weekdays.isEmpty { r["weekdays"] = Array(weekdays).sorted() }
            if end == "until" { r["until"] = dayStamp(until) }
            if end == "count" { r["count"] = count }
            rep = r
        }
        // без клиента и без названия встреча называется по типу
        let finalTitle = !name.isEmpty ? name : (picked.isEmpty ? subject : "")
        let draft = LessonDraft(title: finalTitle, contactIds: picked, start: start, minutes: minutes,
                                subject: subject, rule: rep, force: force)
        busy = true
        Task {
            defer { busy = false }
            switch await store.saveLesson(lesson, draft) {
            case .ok: dismiss()
            case .conflict(let text): clash = text
            case .failed: break
            }
        }
    }
}

struct LessonDraft {
    var title: String
    var contactIds: [String]
    var start: Date
    var minutes: Int
    var subject: String
    var rule: [String: Any]?
    var force: Bool
}

enum LessonSaveResult { case ok, conflict(String), failed }

// MARK: - классы, группы, предметы

struct ListsView: View {
    @Environment(Store.self) private var store
    @State private var edit: EditItem?
    @State private var delAsk: EditItem?

    struct EditItem: Identifiable {
        let kind: String     // class / group / subject
        let old: String?
        var id: String { kind + "|" + (old ?? "+") }
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(back: { store.pop() }, center: { EmptyView() }, trailing: { Color.clear.frame(width: 44, height: 44) })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Классы и группы").font(Typo.display(30)).tracking(-0.9).foregroundStyle(Pal.fg).padding(.horizontal, 4).padding(.top, 14)
                    Text("Классы и группы — для фильтра учеников в чатах и списке клиентов. Назначаются в карточке клиента. Типы встреч — для расписания.")
                        .font(Typo.body(15)).foregroundStyle(Pal.fg2).lineSpacing(3).padding(.horizontal, 4).padding(.top, 8)
                    section("Классы", kind: "class", items: store.classes, add: "Новый класс")
                    section("Группы", kind: "group", items: store.groups, add: nil)
                    Cap("Типы встреч")
                    VStack(spacing: 0) {
                        ForEach(Array(store.subjects.enumerated()), id: \.offset) { i, s in
                            Button { edit = EditItem(kind: "subject", old: s.name) } label: {
                                GroupRow(first: i == 0) {
                                    Circle().fill(Color(css: s.color)).frame(width: 14, height: 14).padding(.horizontal, 8)
                                    Text(s.name).foregroundStyle(Pal.fg)
                                    Spacer()
                                    Image(icon: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                        Button { edit = EditItem(kind: "subject", old: nil) } label: {
                            GroupRow(first: store.subjects.isEmpty) {
                                Image(icon: "plus").font(.system(size: 17, weight: .semibold))
                                Text("Новый тип встречи").font(Typo.body(16, .semibold))
                                Spacer()
                            }
                            .foregroundStyle(Pal.acc).contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                    }
                    .glassRect(24)
                    Text("Типы встреч хранятся на этом телефоне.").font(Typo.body(13)).foregroundStyle(Pal.fg3).padding(.horizontal, 16).padding(.top, 8)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
        }
        .screenBackground(store.wall)
        .sheet(item: $edit) { e in ListItemSheet(item: e) }
    }

    private func section(_ title: String, kind: String, items: [String], add: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Cap(title)
            VStack(spacing: 0) {
                if items.isEmpty && add == nil {
                    GroupRow(first: true) { Text("Пока нет — группу ставят в карточке клиента").font(Typo.body(14)).foregroundStyle(Pal.fg2); Spacer() }
                }
                ForEach(Array(items.enumerated()), id: \.element) { i, k in
                    let n = store.members(kind, k)
                    Button { edit = EditItem(kind: kind, old: k) } label: {
                        GroupRow(first: i == 0) {
                            RowIcon(system: kind == "class" ? "graduationcap" : "person.3", color: kind == "class" ? Pal.sky : Pal.lav)
                            Text(kind == "class" ? classTitle(k) : k).foregroundStyle(Pal.fg)
                            Spacer()
                            Text(ruCount(n, "ученик", "ученика", "учеников")).font(Typo.body(13)).foregroundStyle(Pal.fg2)
                            Image(icon: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Pal.fg3)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                }
                if let add {
                    Button { edit = EditItem(kind: kind, old: nil) } label: {
                        GroupRow(first: items.isEmpty) {
                            Image(icon: "plus").font(.system(size: 17, weight: .semibold))
                            Text(add).font(Typo.body(16, .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Pal.acc).contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                }
            }
            .glassRect(24)
        }
    }
}

/// Класс, группа или предмет: название (и цвет у предмета), удалить.
struct ListItemSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: ListsView.EditItem
    @State private var name = ""
    @State private var color = "#86C7A6"
    @State private var delAsk = false

    var body: some View {
        let title: String = item.kind == "class" ? (item.old == nil ? "Новый класс" : "Класс") : (item.kind == "group" ? "Группа" : (item.old == nil ? "Новый тип встречи" : "Тип встречи"))
        SheetBox(title: title) {
            TextField("", text: $name, prompt: Text(item.kind == "class" ? "Например, 8 или 8 класс" : "Название").foregroundColor(Pal.fg3))
                .font(Typo.body(16)).foregroundStyle(Pal.fg)
                .padding(.horizontal, 14).frame(height: 46)
                .glass(.light, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .padding(.horizontal, 4)
            if item.kind == "subject" {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                    ForEach(Pal.folderHex, id: \.self) { c in
                        Button { haptic(); color = c } label: {
                            Circle().fill(Color(css: c))
                                .overlay(Circle().stroke(color == c ? Pal.fg : .clear, lineWidth: 3).padding(-4))
                                .aspectRatio(1, contentMode: .fit)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            Button { save() } label: {
                Text(item.old == nil ? "Добавить" : "Сохранить").font(Typo.body(16, .semibold)).frame(maxWidth: .infinity).frame(height: 50).primaryFill(16)
            }
            .buttonStyle(PressStyle())
            .padding(.top, 10)
            if item.old != nil {
                SheetOption(icon: "trash", iconColor: Pal.danger, title: "Удалить", color: Pal.danger, action: { delAsk = true })
            }
        }
        .onAppear {
            name = item.old.map { item.kind == "class" ? classTitle($0) : $0 } ?? ""
            if item.kind == "subject", let s = store.subjects.first(where: { $0.name == item.old }) { color = s.color }
        }
        .confirmationDialog("Удалить «\(name)»?", isPresented: $delAsk, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { remove() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(item.kind == "subject" ? "Встречи этого типа останутся в расписании." : "У учеников эта метка снимется.")
        }
    }

    private func clean(_ s: String) -> String {
        var n = s.trimmingCharacters(in: .whitespaces)
        if item.kind == "class", n.hasSuffix(" класс"), Int(n.dropLast(6)) != nil { n = String(n.dropLast(6)) }
        return n
    }

    private func save() {
        let n = clean(name)
        guard !n.isEmpty else { store.show("Впиши название", ok: false); return }
        dismiss()
        switch item.kind {
        case "subject":
            if let old = item.old, let i = store.subjects.firstIndex(where: { $0.name == old }) {
                store.subjects[i] = SubjectItem(name: n, color: color)
                for (k, v) in store.lessonSubject where v == old { store.lessonSubject[k] = n }
            } else {
                store.subjects.append(SubjectItem(name: n, color: color))
            }
            store.saveSubjects()
            store.show(item.old == nil ? "Тип встречи добавлен" : "Сохранено")
        default:
            if let old = item.old { Task { await store.renameCollection(item.kind, from: old, to: n) } } else { store.addClass(n) }
        }
    }

    private func remove() {
        dismiss()
        guard let old = item.old else { return }
        if item.kind == "subject" {
            store.subjects.removeAll { $0.name == old }
            store.saveSubjects()
            store.show("Удалено")
        } else {
            Task { await store.deleteCollection(item.kind, old) }
        }
    }
}

// MARK: - сотрудники

struct StaffView: View {
    @Environment(Store.self) private var store
    @State private var invite = false
    @State private var role: TeamMember?

    var body: some View {
        let owner = store.user?.isOwner == true
        VStack(spacing: 0) {
            TopBar(back: { store.pop() }, center: { EmptyView() }, trailing: {
                if owner { CircleButton(system: "person.badge.plus", iconSize: 17) { invite = true } } else { Color.clear.frame(width: 44, height: 44) }
            })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Сотрудники").font(Typo.display(30)).tracking(-0.9).foregroundStyle(Pal.fg).padding(.horizontal, 4).padding(.top, 14)
                    Text("Сотрудники видят чаты кабинета. Роль определяет, что им можно менять.")
                        .font(Typo.body(15)).foregroundStyle(Pal.fg2).lineSpacing(3).padding(.horizontal, 4).padding(.top, 8)
                    Cap("Команда")
                    VStack(spacing: 0) {
                        ForEach(Array(store.state.team.enumerated()), id: \.element.id) { i, m in
                            let me = m.id == store.user?.id
                            Button { if owner && m.role != "owner" { role = m } } label: {
                                GroupRow(first: i == 0) {
                                    Avatar(name: m.name, hue: Double(stableHash(m.name)), size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(m.name + (me ? " (вы)" : "")).foregroundStyle(Pal.fg)
                                        Text(m.role == "owner" ? "полный доступ" : (m.email ?? "")).font(Typo.body(12)).foregroundStyle(Pal.fg3).lineLimit(1)
                                    }
                                    .padding(.vertical, 6)
                                    Spacer()
                                    Text(m.roleTitle).font(Typo.body(12, .semibold)).foregroundStyle(Pal.acc)
                                        .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Pal.acc.opacity(0.12)))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                        if owner {
                            Button { invite = true } label: {
                                GroupRow(first: store.state.team.isEmpty) {
                                    Image(icon: "person.badge.plus").font(.system(size: 17, weight: .semibold))
                                    Text("Пригласить сотрудника").font(Typo.body(16, .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Pal.acc).contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                    }
                    .glassRect(24)
                    if !owner {
                        Text("Сотрудников приглашает владелец кабинета.").font(Typo.body(13)).foregroundStyle(Pal.fg3).padding(.horizontal, 16).padding(.top, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
        }
        .screenBackground(store.wall)
        .sheet(isPresented: $invite) { InviteSheet() }
        .sheet(item: $role) { m in RoleSheet(member: m) }
    }
}

private let roleList: [(String, String)] = [("Администратор", "всё, кроме удаления кабинета"), ("Менеджер", "чаты, клиенты и оплаты"), ("Только просмотр", "свои клиенты, без оплат")]

struct RoleSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let member: TeamMember
    @State private var delAsk = false

    var body: some View {
        SheetBox(title: member.name, subtitle: "Роль сотрудника") {
            ForEach(roleList.indices, id: \.self) { i in
                let r = roleList[i]
                SheetOption(icon: member.roleTitle == r.0 ? "checkmark.circle.fill" : "circle", iconColor: Pal.acc, title: r.0, subtitle: r.1, on: member.roleTitle == r.0, action: {
                    dismiss()
                    Task { await store.setRole(member.id, r.0) }
                })
            }
            SheetOption(icon: "person.badge.minus", iconColor: Pal.danger, title: "Убрать из кабинета", color: Pal.danger, action: { delAsk = true })
        }
        .confirmationDialog("Убрать \(member.name) из кабинета?", isPresented: $delAsk, titleVisibility: .visible) {
            Button("Убрать", role: .destructive) { dismiss(); Task { await store.removeMember(member.id) } }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Сотрудник потеряет доступ к чатам.") }
    }
}

/// Приглашение в два шага: имя, почта и пароль → код из письма сотруднику.
struct InviteSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var role = "Менеджер"
    @State private var step = 0
    @State private var busy = false

    var body: some View {
        SheetBox(title: step == 0 ? "Пригласить сотрудника" : "Код из письма", subtitle: step == 0 ? nil : "Мы отправили код на \(email). Попроси сотрудника его продиктовать.") {
            if step == 0 {
                input("Имя и фамилия", $name)
                input("Почта сотрудника", $email, keyboard: .emailAddress)
                input("Пароль для входа (от 8 символов)", $password, secure: true)
                ForEach(roleList.indices, id: \.self) { i in
                    let r = roleList[i]
                    SheetOption(icon: role == r.0 ? "checkmark.circle.fill" : "circle", iconColor: Pal.acc, title: r.0, subtitle: r.1, on: role == r.0, action: { role = r.0 })
                }
                button("Отправить приглашение") { invite() }
            } else {
                input("6 цифр", $code, keyboard: .numberPad)
                button("Подтвердить") { confirm() }
            }
        }
    }

    private func input(_ p: String, _ t: Binding<String>, keyboard: UIKeyboardType = .default, secure: Bool = false) -> some View {
        Group {
            if secure { SecureField("", text: t, prompt: Text(p).foregroundColor(Pal.fg3)) }
            else { TextField("", text: t, prompt: Text(p).foregroundColor(Pal.fg3)).keyboardType(keyboard).textInputAutocapitalization(keyboard == .default ? .words : .never).autocorrectionDisabled() }
        }
        .font(Typo.body(15)).foregroundStyle(Pal.fg)
        .padding(.horizontal, 14).frame(height: 46)
        .glass(.light, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .padding(.horizontal, 4).padding(.bottom, 6)
    }

    private func button(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack { if busy { ProgressView().tint(Pal.onAcc) } else { Text(t).font(Typo.body(16, .semibold)) } }
                .frame(maxWidth: .infinity).frame(height: 50).primaryFill(16)
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
        .padding(.top, 8)
    }

    private func invite() {
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard !name.isEmpty, e.contains("@") else { store.show("Впиши имя и почту", ok: false); return }
        busy = true
        Task {
            defer { busy = false }
            if store.fixture { withAnimation { step = 1 }; return }
            do {
                _ = try await API.send("POST", "/api/team/", json: ["name": name, "email": e, "password": password])
                withAnimation { step = 1 }
            } catch { store.show(friendly(error), ok: false) }
        }
    }

    private func confirm() {
        busy = true
        Task {
            defer { busy = false }
            let e = email.trimmingCharacters(in: .whitespaces).lowercased()
            if store.fixture { store.show("\(name) теперь в кабинете"); dismiss(); return }
            if await store.stateCall("POST", "/api/team/", ["email": e, "code": code.filter(\.isNumber)], ok: "\(name) теперь в кабинете") {
                if role != "Менеджер", let m = store.state.team.first(where: { $0.email?.lowercased() == e }) { await store.setRole(m.id, role) }
                dismiss()
            }
        }
    }
}
