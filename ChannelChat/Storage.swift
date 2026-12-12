import Foundation
import Security

struct Storage {
    private let namespace: String?
    init(namespace: String? = nil) { self.namespace = namespace }

    var service: String {
        if let namespace { return namespace }
        var name = Bundle.main.bundleIdentifier ?? "ChannelChat"
        if ChatAPI.usingDemo { name += ".demo" }
        return name
    }

    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "session"]
    }

    func restore() -> Session? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    func save(_ session: Session) throws {
        let data = try JSONEncoder().encode(session)
        var record = key
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = data
        let status = SecItemAdd(record as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
            else { throw ChatError.storage }
        } else if status != errSecSuccess { throw ChatError.storage }
    }

    func clear(_ session: Session, eraseDrafts: Bool = true) throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ChatError.storage }
        if eraseDrafts { UserDefaults.standard.removeObject(forKey: draftKey(session)) }
    }

    private func draftKey(_ session: Session) -> String { "\(service).drafts.\(session.name)" }

    func drafts(_ session: Session) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: draftKey(session)) as? [String: String] ?? [:]
    }

    func saveDrafts(_ drafts: [String: String], _ session: Session) {
        UserDefaults.standard.set(drafts, forKey: draftKey(session))
    }
}
