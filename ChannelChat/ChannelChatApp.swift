import SwiftUI

@main
struct ChannelChatApp: App {
    @StateObject private var store = ChatStore()
    var body: some Scene {
        WindowGroup {
            Group {
                if store.session != nil { Browser() }
                else { Login() }
            }
            .environmentObject(store)
            .tint(.indigo)
        }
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
        .onAppear { Task { await store.loadChannels() } }
    }
}

private struct Channels: View {
    @EnvironmentObject var store: ChatStore
    var body: some View {
        List {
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
                        if store.selected == name { Image(systemName: "checkmark").foregroundStyle(.indigo) }
                    }.contentShape(Rectangle())
                }.accessibilityIdentifier("channel-" + name)
            }
        }
        .refreshable { await store.loadChannels(refresh: true) }
        .navigationTitle(L("Каналы"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("Выйти")) { store.end() }.accessibilityIdentifier("logout")
            }
        }
    }
}
