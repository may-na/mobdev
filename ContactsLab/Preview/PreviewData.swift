import Foundation

/// Выдуманная адресная книга для превью в Xcode. В работе приложения не используется.
struct PreviewContactsService: ContactsProviding {
    var access: ContactsAccess = .full
    var contacts: [Contact] = Contact.previewSamples

    func accessStatus() -> ContactsAccess { access }
    func requestAccess() async -> ContactsAccess { access }
    func fetchContacts() async throws -> [Contact] { contacts }
}

extension ContactsViewModel {
    /// Вью-модель с уже загруженными выдуманными контактами.
    static func preview() -> ContactsViewModel {
        let viewModel = ContactsViewModel(service: PreviewContactsService())
        Task { await viewModel.start() }
        return viewModel
    }
}

extension Contact {
    static let previewSamples: [Contact] = [
        Contact(
            id: "preview-1",
            name: "Анна Иванова",
            initials: "АИ",
            phones: [
                LabeledValue(id: "p1", label: "мобильный", value: "+7 900 123-45-67"),
                LabeledValue(id: "p2", label: "рабочий", value: "+7 812 000-00-00"),
            ],
            emails: [LabeledValue(id: "e1", label: "рабочий", value: "anna@contacts.test")],
            primaryPhone: "+7 900 123-45-67",
            organization: "ИТМО",
            department: nil,
            jobTitle: "Преподаватель",
            nickname: nil,
            birthday: DateComponents(month: 3, day: 14),
            postalAddresses: [],
            urls: []
        ),
        Contact(
            id: "preview-2",
            name: "Борис Петров",
            initials: "БП",
            phones: [],
            emails: [],
            primaryPhone: nil,
            organization: nil,
            department: nil,
            jobTitle: nil,
            nickname: nil,
            birthday: nil,
            postalAddresses: [],
            urls: []
        ),
        Contact(
            id: "preview-3",
            name: "Вера Смирнова",
            initials: "ВС",
            phones: [LabeledValue(id: "p3", label: nil, value: "+7 911 765-43-21")],
            emails: [],
            primaryPhone: "+7 911 765-43-21",
            organization: nil,
            department: nil,
            jobTitle: nil,
            nickname: nil,
            birthday: nil,
            postalAddresses: [],
            urls: []
        ),
    ]
}
