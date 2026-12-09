import Foundation

struct ClaudeConfig: Codable {
    var gatewayHost: String = "MR-DULA-SOLUTIONS.local"
    var gatewayPort: Int = 18790
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 1.5
    var elevenLabsAPIKey: String = ""
    var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel (default)
    var channelToken: String = ""

    /// gatewayHost is typed or pasted by hand, so it can carry whitespace, a scheme, or a port
    /// (a pasted "192.168.1.5 " used to crash the app on every launch). Reduce it to the bare host.
    var host: String {
        var h = gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = h.range(of: "://") { h = String(h[scheme.upperBound...]) }
        // ponytail: hostnames and IPv4 only; allow ":" and brackets here if IPv6 literals are ever needed
        h = String(h.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        return h.isEmpty ? "localhost" : h
    }

    /// Pasted tokens pick up the same stray whitespace, which would fail auth with a 401.
    var token: String { channelToken.trimmingCharacters(in: .whitespacesAndNewlines) }

    var baseURL: URL {
        URL(string: "http://\(host):\(gatewayPort)")!
    }

    var wsURL: URL {
        var comps = URLComponents()
        comps.scheme = "ws"
        comps.host = host
        comps.port = gatewayPort
        comps.path = "/ws"
        if !token.isEmpty {
            comps.queryItems = [URLQueryItem(name: "token", value: token)]
        }
        return comps.url!
    }

    var chatURL: URL { baseURL.appendingPathComponent("chat") }
    var healthURL: URL { baseURL.appendingPathComponent("health") }
    var toolsURL: URL { baseURL.appendingPathComponent("tools") }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            return ClaudeConfig()
        }
        return config
    }
}
