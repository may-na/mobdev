import SwiftUI
import UIKit

/// Корневой экран: показывает состояние доступа и загрузки, а когда контакты прочитаны, список.
struct ContentView: View {
    @Bindable var viewModel: ContactsViewModel

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("contacts.title")
                // Компактный заголовок: с большим заголовком iOS после поворота экрана
                // показывает оба варианта сразу, и они наезжают друг на друга.
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: Contact.self) { contact in
                    ContactDetailView(contact: contact)
                }
        }
        // Загрузка привязана к NavigationStack, который не исчезает при переходе на детали.
        // К тому же start() срабатывает только один раз.
        .task {
            await viewModel.start()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await viewModel.sceneDidBecomeActive() }
        }
        .alert("access.settingsAlert.title", isPresented: $viewModel.isSettingsAlertPresented) {
            Button("access.openSettings", action: openSettings)
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("access.settingsAlert.message")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .idle, .loading:
            ProgressView("state.loading")
        case .needsPermission:
            AccessStateView(reason: .notRequested, onRetry: retryAccess, onOpenSettings: openSettings)
        case .denied:
            AccessStateView(reason: .denied, onRetry: retryAccess, onOpenSettings: openSettings)
        case .restricted:
            AccessStateView(reason: .restricted, onRetry: retryAccess, onOpenSettings: openSettings)
        case .failed:
            ErrorStateView(onRetry: reload)
        case .loaded:
            if viewModel.contacts.isEmpty {
                EmptyContactsView(
                    isLimitedAccess: viewModel.isLimitedAccess,
                    onRefresh: reload,
                    onOpenSettings: openSettings
                )
            } else {
                ContactsListView(viewModel: viewModel, onOpenSettings: openSettings)
            }
        }
    }

    private func retryAccess() {
        Task { await viewModel.retryAccess() }
    }

    private func reload() {
        Task { await viewModel.reload() }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        viewModel.settingsWillOpen()
        openURL(url)
    }
}

#Preview("Список") {
    ContentView(viewModel: ContactsViewModel(service: PreviewContactsService()))
}

#Preview("Пустая адресная книга") {
    ContentView(viewModel: ContactsViewModel(service: PreviewContactsService(contacts: [])))
}

#Preview("Нет доступа") {
    ContentView(viewModel: ContactsViewModel(service: PreviewContactsService(access: .denied)))
}
