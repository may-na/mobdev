/// Состояние доступа к контактам. Своё перечисление вместо `CNAuthorizationStatus`,
/// чтобы вью-модель не зависела от Contacts framework.
nonisolated enum ContactsAccess: Sendable {
    /// Пользователя ещё не спрашивали.
    case notDetermined
    /// Пользователь отказал. Повторно система запрос не показывает.
    case denied
    /// Доступ закрыт ограничениями устройства, например «Экранным временем».
    case restricted
    /// Доступ только к выбранным контактам (появился в iOS 18).
    case limited
    case full

    var canRead: Bool { self == .limited || self == .full }
}
