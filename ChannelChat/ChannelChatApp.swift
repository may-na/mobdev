import SwiftUI

@main
struct ChannelChatApp: App {
    @UIApplicationDelegateAdaptor(ChatAppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup { ChatRoot(store: delegate.store) }
    }
}

private struct ChatRoot: View {
    @ObservedObject var store: ChatStore
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if store.session != nil { Browser() }
            else { Login() }
        }
        .environmentObject(store)
        .tint(.indigo)
        .onAppear { store.startNetwork() }
        .onChange(of: phase, initial: true) { _, value in store.active = value == .active }
        .task(id: RunState(user: store.session?.name, generation: store.generation, active: store.active, online: store.online)) {
            await store.runChecks()
        }
        .alert(L("Каналы"), isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button(L("Закрыть")) { store.notice = nil }
        } message: { Text(store.notice ?? "") }
    }

    private struct RunState: Equatable {
        let user: String?
        let generation: UUID
        let active, online: Bool
    }
}

private struct Login: View {
    @EnvironmentObject var store: ChatStore
    @State private var name = ChatAPI.usingDemo ? "Student" : ""
    @State private var password = ChatAPI.usingDemo ? "1234" : ""
    @FocusState private var focus: Field?
    enum Field { case name, password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Логин"), text: $name)
                        .accessibilityIdentifier("login").textContentType(ChatAPI.usingDemo ? nil : .username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .name).submitLabel(.next).onSubmit { focus = .password }
                    SecureField(L("Пароль"), text: $password)
                        .accessibilityIdentifier("password").textContentType(ChatAPI.usingDemo ? .oneTimeCode : .password)
                        .focused($focus, equals: .password).submitLabel(.go).onSubmit(submit)
                }
                Section {
                    if let error = store.loginError { Text(error).foregroundStyle(.red) }
                    #if DEBUG
                    if ChatAPI.usingDemo && !store.online {
                        Button(L("Восстановить сеть")) { store.toggleDemoNetwork() }
                    }
                    #endif
                    Button(action: submit) {
                        HStack { Text(L("Войти")); Spacer(); if store.loginBusy { ProgressView() } }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || store.loginBusy)
                    .accessibilityIdentifier("signIn")
                }
            }
            .navigationTitle(L("Вход в каналы"))
        }
    }

    private func submit() {
        guard !password.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        focus = nil
        Task { await store.login(name.trimmingCharacters(in: .whitespacesAndNewlines), password) }
    }
}

private struct Browser: View {
    @EnvironmentObject var store: ChatStore

    @State private var landscape = false

    var body: some View {
        Group {
            if landscape {
                HStack(spacing: 0) {
                    NavigationStack { Channels() }
                        .frame(width: 235)
                    Divider()
                    NavigationStack {
                        if let channel = store.selected {
                            Conversation(channel: channel, state: store.timeline(channel))
                                .id(channel)
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button { store.selected = nil } label: {
                                            Image(systemName: "chevron.backward")
                                        }.accessibilityLabel(L("К каналам"))
                                    }
                                }
                        } else {
                            ContentUnavailableView(L("Выберите чат"), systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                }
            } else {
                NavigationStack(path: Binding(get: { store.selected.map { [$0] } ?? [] },
                                              set: { store.selected = $0.last })) {
                    Channels()
                        .navigationDestination(for: String.self) { channel in
                            Conversation(channel: channel, state: store.timeline(channel)).id(channel)
                        }
                }
            }
        }
        .background {
            GeometryReader { geo in
                Color.clear.onChange(of: geo.size, initial: true) { _, size in
                    landscape = size.width > size.height
                }
            }.ignoresSafeArea(.keyboard).allowsHitTesting(false).accessibilityHidden(true)
        }
        .fullScreenCover(item: $store.photo) { photo in
            PhotoViewer(path: photo.id).environmentObject(store)
        }

    }
}

private struct Channels: View {
    @EnvironmentObject var store: ChatStore
    var body: some View {
        List {
            if store.requestingAlerts {
                ProgressView(L("Запрос разрешения на уведомления")).accessibilityIdentifier("authPending")
            }
            if let error = store.channelsError {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button(L("Повторить")) { Task { await store.loadChannels(refresh: true) } }
                }
            }
            if store.channels.isEmpty {
                if store.channelsBusy { ProgressView().accessibilityLabel(L("Загрузка каналов")) }
                else if store.channelsError == nil { Text(L("Пока нет каналов")) }
            }
            ForEach(store.channels, id: \.self) { name in
                Button { store.open(name) } label: {
                    HStack {
                        Image(systemName: "number").foregroundStyle(.indigo)
                        Text(name).foregroundStyle(.primary)
                        Spacer()
                        if store.account.rooms[name]?.muted == true { Image(systemName: "bell.slash") }
                        let unread = store.account.rooms[name]?.unread ?? 0
                        if unread > 0 {
                            Text(unread, format: .number).font(.caption.bold()).padding(5)
                                .background(.indigo.opacity(0.15), in: Capsule())
                                .accessibilityLabel(String(format: L("Новых сообщений: %lld"), Int64(unread)))
                        }
                        if store.selected == name { Image(systemName: "checkmark").foregroundStyle(.indigo) }
                    }.contentShape(Rectangle())
                }.accessibilityIdentifier("channel-" + name)
                    .contextMenu { Button(store.account.rooms[name]?.muted == true ? L("Включить звук канала") : L("Тихий режим")) { store.toggleMute(name) } }
            }
        }
        .refreshable { await store.loadChannels(refresh: true) }
        .navigationTitle(L("Каналы"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button(store.account.alerts ? L("Отключить уведомления") : L("Включить уведомления")) {
                        Task { await store.toggleAlerts() }
                    }.disabled(store.requestingAlerts)
                    #if DEBUG
                    if ChatAPI.usingDemo {
                        Button(store.online ? L("Отключить сеть") : L("Восстановить сеть")) { store.toggleDemoNetwork() }
                        Button(L("Новое сообщение в демо-канале")) {
                            let name = store.selected == "design@channel" ? "swift@channel" : "design@channel"
                            DemoTransport.addIncoming(to: name)
                            Task { await store.check() }
                        }
                        if let selected = store.selected {
                            Button(L("Новое сообщение в открытом чате")) {
                                DemoTransport.addIncoming(to: selected)
                                Task { await store.check() }
                            }
                        }
                    }
                    #endif
                } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel(L("Настройки каналов")).accessibilityIdentifier("channelOptions")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("Выйти")) { store.end() }.accessibilityIdentifier("logout")
            }
        }
    }
}
