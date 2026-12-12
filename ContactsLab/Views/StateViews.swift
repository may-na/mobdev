import SwiftUI

/// Нет доступа к контактам: доступ ещё не запрашивали, пользователь отказал или доступ закрыт ограничениями.
struct AccessStateView: View {
    enum Reason {
        case notRequested
        case denied
        case restricted
    }

    let reason: Reason
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        StateMessageView(systemImage: systemImage, title: title, message: message) {
            Button(action: onRetry) {
                retryTitle
            }
            .buttonStyle(.borderedProminent)

            if reason != .notRequested {
                Button("access.openSettings", action: onOpenSettings)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var systemImage: String {
        reason == .notRequested ? "person.crop.circle.badge.questionmark" : "person.crop.circle.badge.xmark"
    }

    private var title: Text {
        switch reason {
        case .notRequested: Text("access.request.title")
        case .denied: Text("access.denied.title")
        case .restricted: Text("access.restricted.title")
        }
    }

    private var message: Text {
        switch reason {
        case .notRequested: Text("access.request.message")
        case .denied: Text("access.denied.message")
        case .restricted: Text("access.restricted.message")
        }
    }

    private var retryTitle: Text {
        reason == .notRequested ? Text("access.request.button") : Text("access.retry")
    }
}

/// Доступ есть, но контактов нет. Отдельный экран, чтобы не путать с отсутствием разрешения.
struct EmptyContactsView: View {
    let isLimitedAccess: Bool
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        StateMessageView(
            systemImage: "person.2.slash",
            title: Text("empty.title"),
            message: isLimitedAccess ? Text("empty.limited.message") : Text("empty.message")
        ) {
            Button("common.refresh", action: onRefresh)
                .buttonStyle(.borderedProminent)
            if isLimitedAccess {
                Button("access.openSettings", action: onOpenSettings)
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Ошибка чтения адресной книги.
struct ErrorStateView: View {
    let onRetry: () -> Void

    var body: some View {
        StateMessageView(
            systemImage: "exclamationmark.triangle",
            title: Text("error.title"),
            message: Text("error.message")
        ) {
            Button("common.retry", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Сообщение на весь экран: значок, заголовок, пояснение и кнопки.
/// В альбомной ориентации телефона по высоте места мало, поэтому содержимое прокручивается,
/// а когда помещается, стоит по центру.
struct StateMessageView<Actions: View>: View {
    let systemImage: String
    let title: Text
    let message: Text
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    title
                        .font(.title2.weight(.semibold))
                    message
                        .foregroundStyle(.secondary)
                    VStack(spacing: 10) {
                        actions()
                    }
                    .padding(.top, 8)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

#Preview("Отказ") {
    AccessStateView(reason: .denied, onRetry: {}, onOpenSettings: {})
}

#Preview("Пусто") {
    EmptyContactsView(isLimitedAccess: false, onRefresh: {}, onOpenSettings: {})
}

#Preview("Ошибка") {
    ErrorStateView(onRetry: {})
}
