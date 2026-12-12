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

    private func body() -> [String: String] {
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
        return (try? JSONDecoder().decode([String: String].self, from: bytes)) ?? [:]
    }

    override func startLoading() {
        guard let url = request.url else { return }
        var code = 200
        var data = Data()
        let args = ProcessInfo.processInfo.arguments
        let rooms = ["design@channel", "swift@channel"]
        switch url.pathComponents.dropFirst().first {
        case "login":
            let login = body()
            if login["pwd"] == "1234" && !(login["name"] ?? "").isEmpty { data = Data("demo-token".utf8) }
            else { code = 401 }
        case "channels":
            data = (try? JSONEncoder().encode(rooms)) ?? Data()
        case "channel":
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let before = Int64(params.first { $0.name == "lastKnownId" }?.value ?? "") ?? .max
            let items: [[String: Any]] = (1...45).reversed().filter { $0 < before }.prefix(20).map { id in
                let payload: [String: Any] = id == 45 ? ["Image": ["link": "sample.png"]] :
                    ["Text": ["text": "\(url.lastPathComponent) · \(id)"]]
                return ["id": id, "from": "Alex", "data": payload]
            }
            data = (try? JSONSerialization.data(withJSONObject: items)) ?? Data()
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
            } else { data = Data(String(100 + n).utf8) }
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
