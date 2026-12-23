import Foundation

enum Credentials: Codable, Equatable, Sendable {
    case apiKey(String)
    case password(user: String, password: String)

    var header: (name: String, value: String) {
        switch self {
        case .apiKey(let key):
            return ("X-API-Key", key)
        case .password(let user, let password):
            return ("Authorization", "Basic " + Data("\(user):\(password)".utf8).base64EncodedString())
        }
    }
}

struct ServerConfig: Codable, Equatable, Sendable {
    var home: URL
    /// Used when `home` does not answer, e.g. a Tailscale address.
    var away: URL?
    var credentials: Credentials

    var addresses: [URL] { [home] + (away.map { [$0] } ?? []) }

    /// Accepts what people actually type: "192.168.0.10", "pi:25600",
    /// or a full OPDS link copied from another reader.
    static func parse(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let hadScheme = text.contains("://")
        if !hadScheme { text = "http://" + text }
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        if parts.port == nil && !hadScheme { parts.port = 25600 }
        for marker in ["/opds", "/api/"] {
            if let range = parts.path.range(of: marker) {
                parts.path = String(parts.path[..<range.lowerBound])
            }
        }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }
}
