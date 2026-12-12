import SwiftUI

/// Подробная карточка контакта: все номера, email и дополнительные поля, если они есть.
struct ContactDetailView: View {
    let contact: Contact

    @ScaledMetric(relativeTo: .title) private var avatarSize: CGFloat = 88

    var body: some View {
        List {
            Section {
                header
                    .listRowBackground(Color.clear)
            }

            Section("detail.phones") {
                if contact.phones.isEmpty {
                    Text("contact.noPhone")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(contact.phones) { phone in
                        DetailRow(label: label(for: phone, fallback: "detail.phone"), value: phone.value)
                    }
                }
            }

            Section("detail.emails") {
                if contact.emails.isEmpty {
                    Text("contact.noEmail")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(contact.emails) { email in
                        DetailRow(label: label(for: email, fallback: "detail.email"), value: email.value)
                    }
                }
            }

            if contact.hasAdditionalInfo {
                Section("detail.additional") {
                    additionalInfo
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(spacing: 8) {
            ContactAvatar(initials: contact.initials, diameter: avatarSize)
            contact.nameText
                .font(.title2.weight(.semibold))
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var additionalInfo: some View {
        if let organization = contact.organization {
            DetailRow(label: Text("detail.organization"), value: organization)
        }
        if let department = contact.department {
            DetailRow(label: Text("detail.department"), value: department)
        }
        if let jobTitle = contact.jobTitle {
            DetailRow(label: Text("detail.jobTitle"), value: jobTitle)
        }
        if let nickname = contact.nickname {
            DetailRow(label: Text("detail.nickname"), value: nickname)
        }
        if let birthday = contact.birthday.flatMap(BirthdayFormatter.string(from:)) {
            DetailRow(label: Text("detail.birthday"), value: birthday)
        }
        ForEach(contact.postalAddresses) { address in
            DetailRow(label: label(for: address, fallback: "detail.address"), value: address.value)
        }
        ForEach(contact.urls) { url in
            DetailRow(label: label(for: url, fallback: "detail.url"), value: url.value)
        }
    }

    /// Должность и организация под именем. Организацию не повторяем, если она и есть имя карточки.
    private var subtitle: String? {
        let organization = contact.organization == contact.name ? nil : contact.organization
        let parts = [contact.jobTitle, organization].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func label(for item: LabeledValue, fallback: LocalizedStringKey) -> Text {
        item.label.map { Text(verbatim: $0) } ?? Text(fallback)
    }
}

/// Подпись мелким шрифтом и значение под ней.
private struct DetailRow: View {
    let label: Text
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            label
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// День рождения в карточке может быть без года: тогда показываем только день и месяц.
nonisolated enum BirthdayFormatter {
    static func string(from components: DateComponents) -> String? {
        guard let day = components.day, let month = components.month else { return nil }
        let calendar = components.calendar ?? Calendar(identifier: .gregorian)
        // Без года берём високосный 2000-й, чтобы 29 февраля тоже превратилось в дату.
        let parts = DateComponents(year: components.year ?? 2000, month: month, day: day)
        guard let date = calendar.date(from: parts) else { return nil }
        let style = Date.FormatStyle(date: .omitted, time: .omitted).day().month(.wide)
        return components.year == nil ? date.formatted(style) : date.formatted(style.year())
    }
}

#Preview {
    NavigationStack {
        ContactDetailView(contact: Contact.previewSamples[0])
    }
}
