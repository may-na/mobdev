import Foundation

/// Значение с подписью из карточки контакта: телефон, email, адрес или ссылка.
nonisolated struct LabeledValue: Identifiable, Hashable, Sendable {
    let id: String
    /// Подпись уже переведена системой («мобильный», «рабочий»); `nil`, если её нет.
    let label: String?
    let value: String
}

/// Контакт в том виде, в каком его показывает приложение.
/// Экраны работают только с этой моделью и ничего не знают про Contacts framework.
nonisolated struct Contact: Identifiable, Hashable, Sendable {
    /// Постоянный идентификатор из адресной книги: не меняется между загрузками,
    /// поэтому список не пересоздаёт строки при повторном чтении.
    let id: String
    /// Имя для показа. Пустая строка, если нет ни имени, ни названия организации.
    let name: String
    let initials: String
    let phones: [LabeledValue]
    let emails: [LabeledValue]
    /// Номер для строки списка: «основной» или мобильный, иначе первый по порядку.
    let primaryPhone: String?
    let organization: String?
    let department: String?
    let jobTitle: String?
    let nickname: String?
    let birthday: DateComponents?
    let postalAddresses: [LabeledValue]
    let urls: [LabeledValue]

    var hasEmail: Bool { !emails.isEmpty }

    var hasAdditionalInfo: Bool {
        organization != nil || department != nil || jobTitle != nil || nickname != nil
            || birthday != nil || !postalAddresses.isEmpty || !urls.isEmpty
    }
}
