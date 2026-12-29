import CryptoKit
import Foundation

/// The key notchi signs in to T3 Code with (DPoP, RFC 9449). T3 Code ties the sign-in to it, so a copied
/// token is useless without the key, and in return keeps the sign-in going for as long as it's used.
nonisolated struct T3DeviceKey: Sendable {
    private let privateKey: P256.Signing.PrivateKey

    private struct Header: Encodable {
        struct PublicKey: Encodable {
            let kty = "EC"
            let crv = "P-256"
            let x: String
            let y: String
        }

        let typ = "dpop+jwt"
        let alg = "ES256"
        let jwk: PublicKey
    }

    private struct Claims: Encodable {
        let htm: String
        let htu: String
        let jti: String
        let iat: Int
        let ath: String?
    }

    init() {
        privateKey = P256.Signing.PrivateKey()
    }

    init(rawRepresentation: Data) throws {
        privateKey = try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    var rawRepresentation: Data {
        privateKey.rawRepresentation
    }

    /// Shows T3 Code that a request, and the token it carries, come from this key's owner. Good for one request.
    func proof(method: String, url: URL, token: String? = nil, now: Date = Date()) throws -> String {
        let publicKey = privateKey.publicKey.rawRepresentation
        let coordinateLength = publicKey.count / 2
        let header = Header(jwk: .init(
            x: publicKey.prefix(coordinateLength).base64URLEncodedString(),
            y: publicKey.suffix(coordinateLength).base64URLEncodedString()
        ))
        let claims = Claims(
            htm: method,
            htu: url.absoluteString,
            jti: UUID().uuidString,
            iat: Int(now.timeIntervalSince1970),
            ath: token.map { Data(SHA256.hash(data: Data($0.utf8))).base64URLEncodedString() }
        )
        let encoder = JSONEncoder()
        let signed = try [encoder.encode(header), encoder.encode(claims)]
            .map { $0.base64URLEncodedString() }
            .joined(separator: ".")
        let signature = try privateKey.signature(for: Data(signed.utf8))
        return "\(signed).\(signature.rawRepresentation.base64URLEncodedString())"
    }
}

nonisolated extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
