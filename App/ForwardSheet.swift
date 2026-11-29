import SwiftUI

/// Пересылка как в Telegram iOS 26: поиск, сетка чатов 3 в ряд с бейджем сети и галочкой, комментарий, отправка.
/// На сервере отдельной пересылки нет — сообщения отправляются заново (текст и файлы по mediaId) в каждый выбранный чат.
struct ForwardSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let messages: [Message]
    let currentConvId: String
    let onDone: (String) -> Void

    @State private var query = ""
    @State private var picked: [String] = []
    @State private var comment = ""
    @State private var busy = false

    private var chats: [Conversation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.state.conversations
            .filter { !$0.isArchived && $0.id != currentConvId }
            .filter { c in q.isEmpty || store.name(store.contact(c.contactId)).lowercased().contains(q) }
            .sorted { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(CPal.text3.opacity(0.5)).frame(width: 36, height: 4.5).padding(.top, 8)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(CPal.text)
                        .frame(width: 36, height: 36).contentShape(Circle())
                }
                .glass(.light, in: Circle(), interactive: true)
                .accessibilityLabel("Закрыть пересылку")
                Spacer()
                Text(messages.count > 1 ? "Переслать \(messages.count)" : "Переслать")
                    .font(Typo.chat(16.5, .semibold)).foregroundStyle(CPal.text)
                Spacer()
                Color.clear.frame(width: 36, height: 36)
            }
            .padding(.horizontal, 14).padding(.top, 6)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(CPal.text3)
                TextField("", text: $query, prompt: Text("Поиск клиента…").foregroundColor(CPal.text3))
                    .font(Typo.chat(15)).foregroundStyle(CPal.text)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(CPal.input))
            .padding(.horizontal, 14).padding(.top, 10)

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
                    ForEach(chats) { c in cell(c) }
                }
                .padding(.horizontal, 14).padding(.vertical, 14)
                if chats.isEmpty {
                    Text("Никого не нашлось").font(Typo.chat(14)).foregroundStyle(CPal.text2).padding(.top, 30)
                }
            }

            if !picked.isEmpty {
                HStack(spacing: 8) {
                    TextField("", text: $comment, prompt: Text("Добавить комментарий…").foregroundColor(CPal.text3), axis: .vertical)
                        .lineLimit(1...3)
                        .font(Typo.chat(15)).foregroundStyle(CPal.text)
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .frame(minHeight: 44)
                        .glass(.light, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Button { Task { await send() } } label: {
                        ZStack {
                            if busy { ProgressView().tint(Pal.onAcc) } else {
                                Image(systemName: "arrow.up").font(.system(size: 18, weight: .bold)).foregroundStyle(Pal.onAcc)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Pal.acc))
                    }
                    .buttonStyle(PressStyle())
                    .disabled(busy)
                    .accessibilityLabel("Отправить")
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Springs.ios, value: picked.isEmpty)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(38)
        .presentationBackground(.regularMaterial)
    }

    private func cell(_ c: Conversation) -> some View {
        let contact = store.contact(c.contactId)
        let on = picked.contains(c.id)
        return Button {
            haptic()
            withAnimation(Springs.bounce) {
                if on { picked.removeAll { $0 == c.id } } else { picked.append(c.id) }
            }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: store.name(contact), hue: contact?.displayHue ?? 0, url: contact?.avatar, size: 60)
                        .overlay(Circle().stroke(Pal.acc, lineWidth: on ? 2.5 : 0).padding(-3))
                    if on {
                        ZStack {
                            Circle().fill(Pal.acc)
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Pal.onAcc)
                        }
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(CPal.elevated, lineWidth: 2))
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                    } else {
                        NetLogo(net: c.network, size: 18)
                            .overlay(Circle().stroke(CPal.elevated, lineWidth: 1.5))
                    }
                }
                Text(store.name(contact)).font(Typo.chat(12, on ? .semibold : .regular))
                    .foregroundStyle(on ? Pal.acc : CPal.text).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func send() async {
        busy = true
        defer { busy = false }
        let note = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        var okCount = 0
        for convId in picked {
            var ok = true
            if !note.isEmpty { ok = await store.send(convId, text: note) }
            for m in messages where ok {
                let atts = (m.attachments ?? []).filter { $0.mediaId != nil }
                let round = atts.contains { $0.round == true }
                if m.body.isEmpty && atts.isEmpty { continue }
                ok = await store.send(convId, text: m.body, attachments: atts, round: round)
            }
            if ok { okCount += 1 }
        }
        guard okCount > 0 else { return }
        haptic(.medium)
        let names = picked.compactMap { id in store.conversation(id).map { store.name(store.contact($0.contactId)) } }
        let label = names.count == 1 ? (names[0].split(separator: " ").first.map(String.init) ?? names[0]) : "\(names.count) чата"
        onDone("Переслано: " + label)
        dismiss()
    }
}
