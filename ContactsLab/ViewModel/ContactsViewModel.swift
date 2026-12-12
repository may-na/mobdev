import Foundation
import Observation
import OSLog

/// Состояние главного экрана: доступ к контактам, загрузка, поиск и сортировка.
/// Адресная книга читается один раз, а поиск и сортировка работают с уже загруженным массивом.
@Observable
final class ContactsViewModel {
    enum State: Equatable {
        /// Экран ещё не появлялся.
        case idle
        case loading
        /// Доступ ещё не запрашивали.
        case needsPermission
        case denied
        case restricted
        /// Контакты прочитаны. Пустой массив значит пустую адресную книгу.
        case loaded
        case failed
    }

    enum SortOrder: String, CaseIterable, Identifiable {
        case ascending
        case descending

        var id: Self { self }
    }

    private(set) var state: State = .idle
    /// Все прочитанные контакты в текущем порядке сортировки.
    private(set) var contacts: [Contact] = []
    /// Доступ только к выбранным контактам (iOS 18+).
    private(set) var isLimitedAccess = false

    var searchText = ""
    var sortOrder: SortOrder = .ascending {
        didSet {
            guard sortOrder != oldValue else { return }
            contacts = Self.sorted(contacts, by: sortOrder)
        }
    }
    /// Алерт «повторный запрос недоступен, откройте настройки».
    var isSettingsAlertPresented = false

    private let service: any ContactsProviding
    private var lastKnownAccess: ContactsAccess?
    /// Идёт системный запрос доступа или чтение адресной книги.
    private var isBusy = false
    /// Пользователь ушёл в Настройки из приложения.
    private var didOpenSettings = false

    init(service: any ContactsProviding = ContactsService()) {
        self.service = service
    }

    // MARK: - Данные для экрана

    /// Контакты, подходящие под поиск. Фильтруется уже загруженный массив,
    /// адресная книга при вводе символов заново не читается.
    var visibleContacts: [Contact] {
        let query = trimmedQuery
        guard !query.isEmpty else { return contacts }
        return contacts.filter { $0.name.localizedStandardContains(query) }
    }

    var isSearching: Bool { !trimmedQuery.isEmpty }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - События экрана

    /// Первый показ экрана. Повторные вызовы (перерисовка, возврат с экрана деталей) ничего не делают.
    func start() async {
        guard state == .idle else { return }
        state = .loading
        await apply(service.accessStatus(), requestIfNeeded: true)
    }

    /// Приложение снова на экране, например после возврата из Настроек.
    /// Контакты перечитываются, только если доступ изменился или мог измениться набор выбранных контактов.
    func sceneDidBecomeActive() async {
        guard state != .idle, !isBusy else { return }
        let access = service.accessStatus()
        let returnedFromSettings = didOpenSettings
        didOpenSettings = false
        guard access != lastKnownAccess || (returnedFromSettings && access == .limited) else { return }
        await apply(access, requestIfNeeded: false)
    }

    /// Кнопка «Запросить доступ снова».
    func retryAccess() async {
        let access = service.accessStatus()
        switch access {
        case .notDetermined:
            await requestAccess()
        case .limited, .full:
            // Доступ уже выдали в Настройках, а экран ещё не обновился.
            await apply(access, requestIfNeeded: false)
        case .denied, .restricted:
            // Второй раз iOS системный запрос не покажет: requestAccess сразу вернёт отказ.
            // Остаётся предложить Настройки.
            isSettingsAlertPresented = true
        }
    }

    /// «Повторить», «Обновить» и pull-to-refresh: пользователь сам просит перечитать контакты.
    func reload() async {
        await apply(service.accessStatus(), requestIfNeeded: false)
    }

    func settingsWillOpen() {
        didOpenSettings = true
    }

    // MARK: - Внутреннее

    private func requestAccess() async {
        guard !isBusy else { return }
        isBusy = true
        let access = await service.requestAccess()
        isBusy = false
        await apply(access, requestIfNeeded: false)
    }

    private func apply(_ access: ContactsAccess, requestIfNeeded: Bool) async {
        lastKnownAccess = access
        isLimitedAccess = access == .limited
        switch access {
        case .notDetermined:
            if requestIfNeeded {
                await requestAccess()
            } else {
                showWithoutContacts(.needsPermission)
            }
        case .denied:
            showWithoutContacts(.denied)
        case .restricted:
            showWithoutContacts(.restricted)
        case .limited, .full:
            await loadContacts()
        }
    }

    private func showWithoutContacts(_ newState: State) {
        contacts = []
        state = newState
    }

    private func loadContacts() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        // Уже показанный список при обновлении не прячем за индикатором загрузки.
        if contacts.isEmpty {
            state = .loading
        }
        do {
            let loaded = try await service.fetchContacts()
            contacts = Self.sorted(loaded, by: sortOrder)
            state = .loaded
        } catch {
            AppLog.contacts.error("Contacts read failed: \(error.localizedDescription, privacy: .public)")
            showWithoutContacts(.failed)
        }
    }

    private static func sorted(_ contacts: [Contact], by order: SortOrder) -> [Contact] {
        contacts.sorted { lhs, rhs in
            // Контакты без имени всегда в конце, при любом направлении сортировки.
            if lhs.name.isEmpty != rhs.name.isEmpty {
                return rhs.name.isEmpty
            }
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: return order == .ascending
            case .orderedDescending: return order == .descending
            case .orderedSame: return lhs.id < rhs.id
            }
        }
    }
}
