import SwiftUI

struct Conversation: View {
    @EnvironmentObject var store: ChatStore
    let channel: String
    @ObservedObject var state: Timeline
    @State private var retry: PendingPost?

    var body: some View {
        VStack(spacing: 0) {
            if let error = state.error {
                HStack {
                    Text(error).font(.footnote)
                    Spacer()
                    Button(L("Обновить")) { Task { await store.load(channel, refresh: true) } }
                }.padding(.horizontal).padding(.vertical, 4)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if state.hasOlder {
                        Button(L("Предыдущие сообщения")) { Task { await store.load(channel, older: true) } }
                            .disabled(state.busy).frame(maxWidth: .infinity)
                    }
                    if state.busy { ProgressView().frame(maxWidth: .infinity) }
                    if state.posts.isEmpty && state.pending.isEmpty && !state.busy && state.error == nil {
                        Text(L("Пока нет сообщений")).foregroundStyle(.secondary)
                    }
                    ForEach(state.posts) { post in
                        if !state.confirmedIDs.contains(post.id) {
                            bubble(author: post.from, mine: post.from == store.session?.name) {
                                if let link = post.data.image?.link {
                                    Button { store.photo = Photo(id: link) } label: {
                                        ChatImage(path: link, full: false).frame(maxHeight: 140)
                                    }
                                    .accessibilityLabel(L("Открыть картинку"))
                                } else {
                                    Text(post.data.text?.text ?? L("Сообщение без текста")).textSelection(.enabled)
                                }
                            }.id("s\(post.id)")
                        } else if let item = state.pending.first(where: { if case .sent(post.id) = $0.status { return true }; return false }) {
                            localBubble(item).id(item.id.uuidString)
                        }
                    }
                    ForEach(state.pending.filter { item in
                        if case .sent(let id) = item.status { return !state.posts.contains(where: { $0.id == id }) }
                        return true
                    }) { item in localBubble(item).id(item.id.uuidString) }
                }
                .scrollTargetLayout().padding()
            }
            .scrollPosition(id: Binding(get: { state.anchor }, set: { if let value = $0 { state.anchor = value } }))
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await store.load(channel, refresh: true) }
            Divider()
            composer
        }
        .navigationTitle(channel).navigationBarTitleDisplayMode(.inline)
        .alert(L("Повторить отправку?"), isPresented: Binding(get: { retry != nil }, set: { if !$0 { retry = nil } }),
               presenting: retry) { item in
            Button(L("Отправить ещё раз")) { Task { await store.send(channel, retry: item.id) } }
            Button(L("Отмена"), role: .cancel) {}
        } message: { _ in Text(L("Сервер уже мог доставить сообщение. При повторе получатель может увидеть его дважды.")) }
    }

    private var composer: some View {
        let draft = store.drafts[channel] ?? ""
        let uncertain = state.pending.contains { if case .uncertain = $0.status { return $0.text == draft }; return false }
        return HStack(alignment: .bottom) {
            TextField(L("Сообщение"), text: Binding(get: { store.drafts[channel] ?? "" },
                                                    set: { store.edit($0, in: channel) }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4).accessibilityIdentifier("draft")
            Button { Task { await store.send(channel) } } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title).frame(minWidth: 44, minHeight: 44)
            }.disabled(state.sending || uncertain || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(L("Отправить")).accessibilityIdentifier("send")
        }.padding(.horizontal).padding(.vertical, 4)
    }

    private func localBubble(_ item: PendingPost) -> some View {
        bubble(author: store.session?.name ?? "", mine: true) {
            Text(item.text)
            switch item.status {
            case .sending: Label(L("Отправляется"), systemImage: "clock")
            case .sent: Label(L("Отправлено"), systemImage: "checkmark")
            case .uncertain:
                Label(L("Не удалось подтвердить отправку"), systemImage: "exclamationmark.circle")
                Button(L("Повторить отправку")) { retry = item }.disabled(state.sending)
                Button(L("Вернуть в редактор")) { store.restore(item, channel: channel) }
            }
        }
    }

    private func bubble<Content: View>(author: String, mine: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(author).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(10)
        .background(mine ? Color.indigo.opacity(0.13) : Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}
