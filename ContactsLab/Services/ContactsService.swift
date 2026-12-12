import Contacts
import Foundation
import OSLog

/// Источник контактов для вью-модели. Протокол нужен, чтобы в превью
/// подставлять выдуманные данные вместо настоящей адресной книги.
protocol ContactsProviding {
    func accessStatus() -> ContactsAccess
    /// Показывает системный запрос (если он ещё возможен) и возвращает итоговый статус.
    func requestAccess() async -> ContactsAccess
    /// Читает всю адресную книгу. Вызывается, только когда список действительно нужно получить заново.
    func fetchContacts() async throws -> [Contact]
}

/// Работа с адресной книгой устройства через Contacts framework.
struct ContactsService: ContactsProviding {
    private let store = CNContactStore()

    func accessStatus() -> ContactsAccess {
        Self.access(from: CNContactStore.authorizationStatus(for: .contacts))
    }

    func requestAccess() async -> ContactsAccess {
        do {
            _ = try await store.requestAccess(for: .contacts)
        } catch {
            // При отказе система возвращает ошибку. Это не сбой: итог всё равно берём из статуса.
            AppLog.contacts.notice("Access request: \(error.localizedDescription, privacy: .public)")
        }
        return accessStatus()
    }

    func fetchContacts() async throws -> [Contact] {
        // enumerateContacts держит поток до конца чтения. На главном потоке
        // интерфейс подвис бы на большой адресной книге, поэтому читаем в фоне.
        try await Task.detached(priority: .userInitiated) {
            try Self.readAllContacts()
        }.value
    }
}

// MARK: - Чтение и преобразование

private extension ContactsService {
    /// Поля, которые читаем. Обращение к полю, которого нет в этом списке,
    /// роняет приложение (CNPropertyNotFetchedException), поэтому список держим рядом с преобразованием.
    nonisolated static var keysToFetch: [CNKeyDescriptor] {
        [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactDepartmentNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactUrlAddressesKey as CNKeyDescriptor,
        ]
    }

    nonisolated static func access(from status: CNAuthorizationStatus) -> ContactsAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .limited: .limited
        case .authorized: .full
        @unknown default: .denied
        }
    }

    nonisolated static func readAllContacts() throws -> [Contact] {
        let startedAt = Date()
        let store = CNContactStore()
        let request = CNContactFetchRequest(keysToFetch: keysToFetch)
        let nameFormatter = CNContactFormatter()
        let addressFormatter = CNPostalAddressFormatter()

        var contacts: [Contact] = []
        try store.enumerateContacts(with: request) { contact, _ in
            contacts.append(Self.makeContact(from: contact, nameFormatter: nameFormatter, addressFormatter: addressFormatter))
        }

        let milliseconds = Int(Date().timeIntervalSince(startedAt) * 1000)
        AppLog.contacts.notice("Contacts loaded: \(contacts.count, privacy: .public) in \(milliseconds, privacy: .public) ms")
        return contacts
    }

    nonisolated static func makeContact(
        from contact: CNContact,
        nameFormatter: CNContactFormatter,
        addressFormatter: CNPostalAddressFormatter
    ) -> Contact {
        let organization = nonEmpty(contact.organizationName)
        // Форматтер учитывает порядок «имя фамилия» из настроек устройства,
        // а у карточки компании вернёт название организации.
        let name = nonEmpty(nameFormatter.string(from: contact) ?? "") ?? organization ?? ""

        return Contact(
            id: contact.identifier,
            name: name,
            initials: initials(givenName: contact.givenName, familyName: contact.familyName, fallback: name),
            phones: contact.phoneNumbers.map {
                LabeledValue(id: $0.identifier, label: localizedLabel($0.label), value: $0.value.stringValue)
            },
            emails: contact.emailAddresses.map {
                LabeledValue(id: $0.identifier, label: localizedLabel($0.label), value: $0.value as String)
            },
            primaryPhone: primaryPhone(in: contact.phoneNumbers),
            organization: organization,
            department: nonEmpty(contact.departmentName),
            jobTitle: nonEmpty(contact.jobTitle),
            nickname: nonEmpty(contact.nickname),
            birthday: contact.birthday,
            postalAddresses: contact.postalAddresses.map {
                LabeledValue(id: $0.identifier, label: localizedLabel($0.label), value: addressFormatter.string(from: $0.value))
            },
            urls: contact.urlAddresses.map {
                LabeledValue(id: $0.identifier, label: localizedLabel($0.label), value: $0.value as String)
            }
        )
    }

    nonisolated static func primaryPhone(in numbers: [CNLabeledValue<CNPhoneNumber>]) -> String? {
        let preferredLabels = [CNLabelPhoneNumberMain, CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone]
        for label in preferredLabels {
            if let number = numbers.first(where: { $0.label == label }) {
                return number.value.stringValue
            }
        }
        return numbers.first?.value.stringValue
    }

    /// Системные подписи вроде «_$!<Mobile>!$_» превращает в текст на языке приложения.
    nonisolated static func localizedLabel(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        return CNLabeledValue<NSString>.localizedString(forLabel: label)
    }

    nonisolated static func initials(givenName: String, familyName: String, fallback: String) -> String {
        let letters = [givenName, familyName].compactMap { $0.trimmingCharacters(in: .whitespaces).first }
        let source = letters.isEmpty ? Array(fallback.prefix(1)) : letters
        return String(source).uppercased()
    }

    nonisolated static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Журнал приложения. По записи «Contacts loaded» в Console.app видно, сколько раз читалась адресная книга.
nonisolated enum AppLog {
    static let contacts = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ContactsLab", category: "contacts")
}
