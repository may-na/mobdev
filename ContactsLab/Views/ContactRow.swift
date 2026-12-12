import SwiftUI

/// Строка списка: имя, основной номер и признак наличия email.
struct ContactRow: View {
    let contact: Contact

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 40

    var body: some View {
        HStack(spacing: 12) {
            ContactAvatar(initials: contact.initials, diameter: avatarSize)

            VStack(alignment: .leading, spacing: 2) {
                contact.nameText
                    .lineLimit(1)
                Group {
                    if let phone = contact.primaryPhone {
                        Text(verbatim: phone)
                    } else {
                        Text("contact.noPhone")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            if contact.hasEmail {
                Image(systemName: "envelope.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel(Text("contact.hasEmail"))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Contact {
    /// Имя для показа или «Без имени», если его нет.
    var nameText: Text {
        name.isEmpty ? Text("contact.noName") : Text(verbatim: name)
    }
}

#Preview {
    List(Contact.previewSamples) { contact in
        ContactRow(contact: contact)
    }
    .listStyle(.plain)
}
