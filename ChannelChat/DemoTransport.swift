#if DEBUG
import Foundation
import UIKit

/// A deterministic transport used exclusively when launched with --demo.
final class DemoTransport: URLProtocol {
    private static let lock = NSLock()
    private static var sends = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "faerytea.name" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let historyKey = "ChannelChat.demo.server.v4"

    private static func extraPosts(_ channel: String) -> [Post] {
        let data = UserDefaults.standard.data(forKey: historyKey + channel)
        return data.flatMap { try? JSONDecoder().decode([Post].self, from: $0) } ?? []
    }

    @discardableResult
    private static func append(_ text: String, from sender: String, to channel: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        var posts = extraPosts(channel)
        let id = (posts.last?.id ?? 100) + 1
        posts.append(Post(id: id, sender: sender, text: text))
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(posts.suffix(300))), forKey: historyKey + channel)
        return id
    }

    static func addIncoming(to channel: String) {
        append(L("Новое сообщение для проверки"), from: "Alex", to: channel)
    }

    private func body() -> Data {
        var bytes = request.httpBody ?? Data()
        if bytes.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                bytes.append(contentsOf: buf.prefix(n))
            }
        }
        return bytes
    }

    override func startLoading() {
        guard let url = request.url else { return }
        var code = 200
        var data = Data()
        let args = ProcessInfo.processInfo.arguments
        let rooms = ["design@channel", "swift@channel"]
        switch url.pathComponents.dropFirst().first {
        case "login":
            let login = (try? JSONDecoder().decode([String: String].self, from: body())) ?? [:]
            if login["pwd"] == "1234" && !(login["name"] ?? "").isEmpty { data = Data("demo-token".utf8) }
            else { code = 401 }
        case "channels":
            data = (try? JSONEncoder().encode(rooms)) ?? Data()
        case "channel":
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let before = Int64(params.first { $0.name == "lastKnownId" }?.value ?? "") ?? .max
            let items: [Post] = (Int64(1)...45).map { id in
                if id == 45 {
                    return Post(id: id, sender: "Alex", payload: Payload(text: nil, image: .init(link: "sample.png")))
                }
                return Post(id: id, sender: "Alex", text: "\(url.lastPathComponent) · \(id)")
            }
            let reverse = params.first { $0.name == "reverse" }?.value == "true"
            let ordered = items + Self.extraPosts(url.lastPathComponent)
            let result = reverse ? ordered.reversed().filter { $0.id < before } : ordered.filter { $0.id > before }
            data = (try? JSONEncoder().encode(Array(result.prefix(20)))) ?? Data()
        case "img", "thumb":
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 160), format: format)
            data = renderer.pngData { context in
                UIColor.systemIndigo.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
                UIColor.systemYellow.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 182, y: 20, width: 75, height: 75))
                UIColor.systemTeal.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: -70, y: 78, width: 460, height: 150))
            }
        case "messages":
            Self.lock.lock()
            Self.sends += 1
            let n = Self.sends
            Self.lock.unlock()
            if args.contains("--expire-send") { code = 401 }
            else if n == 1 && args.contains("--fail-first-send") {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            } else {
                struct Outgoing: Decodable { let from, to: String; let data: Payload }
                if let post = try? JSONDecoder().decode(Outgoing.self, from: body()), let text = post.data.text?.text {
                    data = Data(String(Self.append(text, from: post.from, to: post.to)).utf8)
                } else { code = 400 }
            }
        case "logout": break
        default: code = 404
        }
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
