import Foundation
import CryptoKit

struct RoomCache: Codable, Equatable {
    var posts: [Post] = []
    var boundaries: Set<Int64> = []
    var watermark: Int64?
    var unread = 0
    var muted = false
    var hasCachedPage = false
    var touched = Date.distantPast
}

struct AccountCache: Codable {
    var channels: [String] = []
    var listed = false
    var rooms: [String: RoomCache] = [:]
    var outbox: [String: [PendingPost]] = [:]
    var drafts: [String: String] = [:]
    var alerts = false

    mutating func limitHistory() {
        let cached = rooms.keys.filter { !(rooms[$0]?.posts.isEmpty ?? true) }
            .sorted { lhs, rhs in
                let left = rooms[lhs]?.touched ?? .distantPast
                let right = rooms[rhs]?.touched ?? .distantPast
                return left == right ? lhs < rhs : left > right
            }
        for name in cached.dropFirst(20) {
            rooms[name]?.hasCachedPage = false
            rooms[name]?.posts = []
            rooms[name]?.boundaries = []
        }
    }

    mutating func recoverInterruptedSends() {
        for name in Array(outbox.keys) {
            outbox[name] = outbox[name]?.map {
                var item = $0
                if item.status == .sending { item.status = .uncertain }
                return item
            }
        }
    }
}

struct PendingPost: Codable, Identifiable {
    enum Status: String, Codable { case queued, sending, uncertain }
    var id = UUID()
    var text: String
    var status: Status = .queued
    var ownsDraft: Bool?
}

struct AccountDisk {
    let directory: URL
    private var file: URL { directory.appending(path: "account.json") }
    private var images: URL { directory.appending(path: "images", directoryHint: .isDirectory) }
    static let imageLimit = 32 * 1024 * 1024
    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(namespace: String, user: String) {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = root.appending(path: "ChannelChatOffline").appending(path: Self.digest(namespace + "\u{0}" + user))
    }

    func read() throws -> AccountCache? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(AccountCache.self, from: Data(contentsOf: file))
    }

    func write(_ value: AccountCache) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    func image(_ key: String) -> Data? {
        let file = images.appending(path: Self.digest(key))
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func cacheImage(_ data: Data, key: String) throws {
        guard data.count <= Self.imageLimit else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        let file = images.appending(path: Self.digest(key))
        try data.write(to: file, options: .atomic)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let entries = try fm.contentsOfDirectory(at: images, includingPropertiesForKeys: Array(keys)).map {
            let info = try $0.resourceValues(forKeys: keys)
            return ($0, info.fileSize ?? 0, info.contentModificationDate ?? Date.distantPast)
        }.sorted { $0.2 < $1.2 }
        var size = entries.reduce(0) { $0 + $1.1 }
        for entry in entries where size > Self.imageLimit {
            try fm.removeItem(at: entry.0)
            size -= entry.1
        }
    }
}
