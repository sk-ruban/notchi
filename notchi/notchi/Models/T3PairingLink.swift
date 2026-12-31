import Foundation
import Network

nonisolated enum T3RemoteError: Error, Equatable {
    case invalidAddress
    /// Plain HTTP to somewhere outside the user's own network, where anyone on the way could read it.
    case unencryptedAddress
    /// The pairing code was mistyped, already used, or has expired.
    case codeRejected
    /// T3 Code ended the sign-in: it was revoked, or went unused for 30 days.
    case signInRejected
    /// The address is this Mac's own T3 Code, whose agents notchi already hears from.
    case thisMac
    case unsupportedVersion
    /// Checked before the code is spent, because the sign-in it gives couldn't be saved.
    case keychainLocked
    case pairingNotSaved
    case pairingNotRemoved
    case unexpectedResponse
    case connectionLost
}

/// Where T3 Code runs, and the one-time code that lets notchi sign in to it.
nonisolated struct T3PairingLink: Equatable, Sendable {
    let address: String
    let code: String

    private static let appSchemePrefix = "t3code"
    private static let appLinkParameter = "pairingUrl"
    private static let hostParameter = "host"
    private static let codeParameter = "token"
    private static let printedCodeLabel = "Token:"

    init(address: String, code: String) {
        self.address = address
        self.code = code
    }

    /// Reads the forms T3 Code shares a link in: `http://mac:3773/pair#token=…`, the hosted app's
    /// `https://app.t3.codes/pair?host=…#token=…`, and either of them inside a `t3code://pair` link.
    init?(_ text: String) {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme else { return nil }

        if scheme.hasPrefix(Self.appSchemePrefix) {
            guard let link = components.value(of: Self.appLinkParameter), !link.hasPrefix(Self.appSchemePrefix) else {
                return nil
            }
            self.init(link)
            return
        }

        var fragment = URLComponents()
        fragment.percentEncodedQuery = components.percentEncodedFragment
        guard let code = fragment.value(of: Self.codeParameter) ?? components.value(of: Self.codeParameter),
              let host = components.host else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        self.init(address: components.value(of: Self.hostParameter) ?? "\(scheme)://\(host)\(port)", code: code)
    }

    /// The code in what the user pasted, which may be the whole line T3 Code's command prints it on.
    static func code(in text: String) -> String {
        text.replacingOccurrences(of: printedCodeLabel, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private nonisolated extension URLComponents {
    func value(of parameter: String) -> String? {
        queryItems?.first { $0.name == parameter }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

nonisolated enum T3RemoteAddress {
    static let defaultPort = 3773
    private static let encryptedScheme = "https"
    private static let plainScheme = "http"
    private static let defaultPorts = [encryptedScheme: 443, plainScheme: 80]
    private static let ipv6Brackets = CharacterSet(charactersIn: "[]")
    private static let localNameSuffixes = [".local", ".localhost", ".ts.net"]

    /// The server's base URL for what the user typed or pasted. Without a scheme, a name or IP that looks
    /// like their own network's gets plain HTTP on T3 Code's port, as in T3 Code's links; others get HTTPS.
    static func baseURL(from text: String) throws(T3RemoteError) -> URL {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = text.contains("://")
        guard var components = URLComponents(string: hasScheme ? text : "\(plainScheme)://\(text)"),
              let host = components.host?.lowercased(), !host.isEmpty else { throw .invalidAddress }

        let looksLocal = isIPAddress(host)
            ? isOnOwnNetwork(host)
            : !host.contains(".") || localNameSuffixes.contains { host.hasSuffix($0) }
        let scheme = hasScheme ? components.scheme?.lowercased() : looksLocal ? plainScheme : encryptedScheme
        guard let scheme, let schemePort = defaultPorts[scheme] else { throw .invalidAddress }

        if !hasScheme, looksLocal, components.port == nil {
            components.port = defaultPort
        }
        // T3 Code checks each request against its address spelled this way.
        if components.port == schemePort {
            components.port = nil
        }
        components.scheme = scheme
        components.host = host
        components.path = "/"
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        guard let url = components.url else { throw .invalidAddress }
        return url
    }

    /// Where to send requests. Plain HTTP stays on the user's own network. A name doesn't say where it leads, so
    /// it's looked up and its IP used in its place: looked up again, it could lead somewhere else.
    static func resolve(_ address: URL, lookUp: (String) async -> [String]) async throws -> URL {
        guard address.scheme == plainScheme,
              var components = URLComponents(url: address, resolvingAgainstBaseURL: false),
              let host = components.host else { return address }
        let ips = isIPAddress(host) ? [host] : await lookUp(host)
        guard !ips.isEmpty else { throw T3RemoteError.connectionLost }

        let ownIPs = ips.filter(isOnOwnNetwork)
        // T3 Code listens on IPv4 unless told otherwise.
        guard let ip = ownIPs.first(where: { !$0.contains(":") }) ?? ownIPs.first else { throw T3RemoteError.unencryptedAddress }
        components.host = ip.contains(":") && !ip.hasPrefix("[") ? "[\(ip)]" : ip
        guard let url = components.url else { throw T3RemoteError.invalidAddress }
        return url
    }

    /// The IPs a name stands for on this network.
    @concurrent
    static func lookUp(_ name: String) async -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &results) == 0 else { return [] }
        defer { freeaddrinfo(results) }

        return sequence(first: results) { $0?.pointee.ai_next }.compactMap { result in
            guard let result = result?.pointee else { return nil }
            var ip = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(result.ai_addr, result.ai_addrlen, &ip, socklen_t(ip.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(cString: ip)
        }
    }

    private static func isIPAddress(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: ipv6Brackets)
        return IPv4Address(host) != nil || IPv6Address(host) != nil
    }

    /// Loopback, a private range or a Tailscale address.
    private static func isOnOwnNetwork(_ ip: String) -> Bool {
        let ip = ip.trimmingCharacters(in: ipv6Brackets)
        if let address = IPv4Address(ip) {
            let bytes = [UInt8](address.rawValue)
            return switch (bytes[0], bytes[1]) {
            case (127, _), (10, _), (192, 168), (172, 16...31): true
            // 100.64.0.0/10, which Tailscale gives its devices.
            case (100, 64...127): true
            default: false
            }
        }
        guard let address = IPv6Address(ip) else { return false }
        // fc00::/7 holds private addresses, Tailscale's among them.
        return address.isLoopback || address.rawValue.first.map { $0 & 0xfe == 0xfc } == true
    }
}
