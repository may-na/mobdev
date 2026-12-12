import SwiftUI

/// Список контактов с поиском, сортировкой и счётчиком найденных записей.
struct ContactsListView: View {
    @Bindable var viewModel: ContactsViewModel
    let onOpenSettings: () -> Void

    var body: some View {
        let contacts = viewModel.visibleContacts

        // List ленивый: строки создаются только для видимой части экрана,
        // поэтому список выдерживает тысячи контактов.
        List {
            if viewModel.isLimitedAccess {
                Section {
                    LimitedAccessBanner(onOpenSettings: onOpenSettings)
                }
            }
            Section {
                ForEach(contacts) { contact in
                    NavigationLink(value: contact) {
                        ContactRow(contact: contact)
                    }
                }
            } header: {
                Text("contacts.count \(contacts.count)")
            }
        }
        .listStyle(.plain)
        .overlay {
            if contacts.isEmpty, viewModel.isSearching {
                SearchEmptyView(query: viewModel.searchText)
            }
        }
        .searchable(
            text: $viewModel.searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("search.prompt")
        )
        // Пока идёт поиск, iOS по умолчанию прячет панель навигации вместе с кнопкой сортировки.
        // Оставляем её на месте, чтобы сортировку можно было менять и во время поиска.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .keepsSearchFieldAfterNavigation()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortMenu(sortOrder: $viewModel.sortOrder)
            }
        }
        .refreshable {
            await viewModel.reload()
        }
    }
}

private extension View {
    /// В iOS 26 и новее система ставит поле поиска в нижнюю панель, а после возврата из карточки
    /// эту панель не показывает, и поле пропадает. Если явно держать нижнюю панель видимой,
    /// поле поиска встаёт наверх, под заголовок, и больше не теряется.
    @ViewBuilder
    func keepsSearchFieldAfterNavigation() -> some View {
        if #available(iOS 26, *) {
            toolbar(.visible, for: .bottomBar)
        } else {
            self
        }
    }
}

/// Выбор направления сортировки по имени.
struct SortMenu: View {
    @Binding var sortOrder: ContactsViewModel.SortOrder

    var body: some View {
        Menu {
            Picker(selection: $sortOrder) {
                Label("sort.ascending", systemImage: "arrow.up")
                    .tag(ContactsViewModel.SortOrder.ascending)
                Label("sort.descending", systemImage: "arrow.down")
                    .tag(ContactsViewModel.SortOrder.descending)
            } label: {
                Text("sort.title")
            }
        } label: {
            Label("sort.title", systemImage: "arrow.up.arrow.down")
        }
    }
}

/// Подсказка при доступе только к части контактов.
struct LimitedAccessBanner: View {
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("access.limited.message")
                    .font(.subheadline)
                Button("access.limited.change", action: onOpenSettings)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Пустой результат поиска.
struct SearchEmptyView: View {
    let query: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("search.empty.title")
                .font(.headline)
            Text("search.empty.message \(query)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

#Preview {
    NavigationStack {
        ContactsListView(viewModel: .preview(), onOpenSettings: {})
            .navigationTitle("contacts.title")
    }
}
