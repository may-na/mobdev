import Foundation

struct Session: Codable, Equatable {
    let name: String
    let token: String
}

enum ChatError: Error {
    case credentials, expired, offline, network, service, invalid, storage

    var message: String {
        switch self {
        case .credentials: return L("Неверный логин или пароль")
        case .expired: return L("Сессия истекла. Войдите снова.")
        case .offline, .network: return L("Не удалось связаться с сервером")
        case .service: return L("Сервис временно недоступен")
        case .invalid: return L("Не удалось прочитать ответ сервера")
        case .storage: return L("Не удалось обновить данные входа в Связке ключей")
        }
    }
}

func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

struct Payload: Codable, Equatable {
    struct Words: Codable, Equatable { let text: String }
    struct Picture: Codable, Equatable { let link: String? }
    let text: Words?
    let image: Picture?
    enum CodingKeys: String, CodingKey { case text = "Text", image = "Image" }
}

struct Post: Codable, Equatable, Identifiable {
    let id: Int64
    let from: String
    let data: Payload

    enum CodingKeys: String, CodingKey { case id, from, data }
    init(id: Int64, sender: String, text: String) {
        self.init(id: id, sender: sender, payload: Payload(text: .init(text: text), image: nil))
    }

    init(id: Int64, sender: String, payload: Payload) {
        self.id = id
        from = sender
        data = payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let n = try? c.decode(Int64.self, forKey: .id) {
            id = n
        } else {
            let raw = try c.decode(String.self, forKey: .id)
            guard let n = Int64(raw) else { throw ChatError.invalid }
            id = n
        }
        from = try c.decode(String.self, forKey: .from)
        data = try c.decode(Payload.self, forKey: .data)
    }
}

protocol ChatServing {
    func login(_ name: String, _ password: String) async throws -> Session
    func channels(_ session: Session) async throws -> [String]
    func history(_ channel: String, before cursor: Int64?, session: Session) async throws -> [Post]
    func updates(_ channel: String, after id: Int64, session: Session) async throws -> [Post]
    func send(_ text: String, to channel: String, session: Session) async throws -> Int64
    func image(_ path: String, full: Bool, session: Session) async throws -> Data
    func logout(_ session: Session) async
}

struct ChatAPI: ChatServing {
    static let usingDemo: Bool = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let key = "ChannelChat.debugDemoMode"
        if arguments.contains("--live") || arguments.contains("--demo") {
            UserDefaults.standard.set(!arguments.contains("--live"), forKey: key)
        }
        // A system launch from Notification Center has no Xcode launch arguments.
        return UserDefaults.standard.bool(forKey: key)
        #else
        return false
        #endif
    }()

    let transport: URLSession
    private let base: URL

    init(base: URL = URL(string: "https://faerytea.name")!, timeout: TimeInterval = 15) {
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        #if DEBUG
        if Self.usingDemo {
            config.protocolClasses = [DemoTransport.self]
        }
        #endif
        transport = URLSession(configuration: config)
    }

    private func request(_ url: URL, session: Session? = nil, method: String = "GET",
                         body: Data? = nil, login: Bool = false) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let session { request.setValue(session.token, forHTTPHeaderField: "X-Auth-Token") }
        let result: (Data, URLResponse)
        do { result = try await transport.data(for: request) }
        catch let failure as URLError {
            switch failure.code {
            case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                throw ChatError.offline
            default:
                // The server may have received the request before the connection failed.
                throw ChatError.network
            }
        }
        catch { throw ChatError.network }
        guard let response = result.1 as? HTTPURLResponse else { throw ChatError.invalid }
        switch response.statusCode {
        case 200..<300: return result.0
        case 400 where login, 401 where login, 403 where login: throw ChatError.credentials
        case 401: throw ChatError.expired
        default: throw ChatError.service
        }
    }

    func login(_ name: String, _ password: String) async throws -> Session {
        let body = try JSONEncoder().encode(["name": name, "pwd": password])
        let data = try await request(base.appending(path: "login"), method: "POST", body: body, login: true)
        guard let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { throw ChatError.invalid }
        return Session(name: name, token: token)
    }

    func channels(_ session: Session) async throws -> [String] {
        let data = try await request(base.appending(path: "channels"), session: session)
        return try JSONDecoder().decode([String].self, from: data)
    }

    func history(_ channel: String, before cursor: Int64?, session: Session) async throws -> [Post] {
        try await fetchPage(channel, cursor: cursor ?? Int64.max, reverse: true, session: session)
    }

    func updates(_ channel: String, after id: Int64, session: Session) async throws -> [Post] {
        try await fetchPage(channel, cursor: id, reverse: false, session: session)
    }

    private func fetchPage(_ channel: String, cursor: Int64, reverse: Bool, session: Session) async throws -> [Post] {
        let url = base.appending(component: "channel").appending(component: channel)
            .appending(queryItems: [URLQueryItem(name: "limit", value: "20"),
                                    URLQueryItem(name: "reverse", value: String(reverse)),
                                    URLQueryItem(name: "lastKnownId", value: String(cursor))])
        let data = try await request(url, session: session)
        return try JSONDecoder().decode([Post].self, from: data)
    }

    func send(_ text: String, to channel: String, session: Session) async throws -> Int64 {
        struct Outgoing: Encodable { let from, to: String; let data: Payload }
        let post = Outgoing(from: session.name, to: channel, data: Payload(text: .init(text: text), image: nil))
        let data = try await request(base.appending(path: "messages"), session: session, method: "POST",
                                     body: try JSONEncoder().encode(post))
        guard let raw = String(data: data, encoding: .utf8),
              let id = Int64(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ChatError.invalid }
        return id
    }

    func image(_ path: String, full: Bool, session: Session) async throws -> Data {
        let url = base.appending(path: full ? "img" : "thumb").appending(path: path)
        return try await request(url, session: session)
    }

    func logout(_ session: Session) async {
        _ = try? await request(base.appending(path: "logout"), session: session, method: "POST")
    }
}
