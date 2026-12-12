import UIKit
import UserNotifications

struct ChatDestination: Equatable {
    let user: String
    let channel: String
}

enum ChatNotifications {
    static func prefix(_ namespace: String, _ user: String) -> String {
        AccountDisk.digest(namespace + "\u{0}" + user) + "."
    }

    static func post(_ channel: String, count: Int, through id: Int64, session: Session, namespace: String) {
        let content = UNMutableNotificationContent()
        content.title = channel
        content.body = String(format: L("Новых сообщений: %lld"), Int64(count))
        content.sound = .default
        content.userInfo = ["user": session.name, "channel": channel, "namespace": namespace]
        let key = prefix(namespace, session.name) + AccountDisk.digest(channel) + ".\(id)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    static func clear(_ namespace: String, user: String) {
        let center = UNUserNotificationCenter.current()
        let prefix = prefix(namespace, user)
        center.getDeliveredNotifications { list in
            center.removeDeliveredNotifications(withIdentifiers: list.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
        }
        center.getPendingNotificationRequests { list in
            center.removePendingNotificationRequests(withIdentifiers: list.map(\.identifier).filter { $0.hasPrefix(prefix) })
        }
    }
}

final class ChatAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor let store = ChatStore(active: false)
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let response = options.notificationResponse { receive(response) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = ChatWindowDelegate.self
        return configuration
    }

    private func receive(_ response: UNNotificationResponse) {
        let info = response.notification.request.content.userInfo
        guard let user = info["user"] as? String, let channel = info["channel"] as? String,
              let namespace = info["namespace"] as? String else { return }
        store.route(ChatDestination(user: user, channel: channel), namespace: namespace)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        receive(response)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        guard let user = info["user"] as? String, let channel = info["channel"] as? String,
              let namespace = info["namespace"] as? String else { return [] }
        let show = store.shouldPresent(channel, user: user, namespace: namespace)
        return show ? [.banner, .list, .sound] : []
    }
}

private final class ChatWindowDelegate: NSObject, UIWindowSceneDelegate {}
