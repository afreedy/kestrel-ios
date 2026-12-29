import CryptoKit
import Foundation

/// The newest Kestrel, as its release says in `update.json`. The Mac app shares this
/// file, and Windows/Core/NewRelease.cs reads the same thing. It is signed with a key
/// that only whoever makes the releases has, so nobody else can offer an update.
struct NewRelease: Decodable, Equatable, Sendable {
    struct File: Decodable, Equatable, Sendable { let url: URL, sha256: String, size: Int }
    let build: Int, version: String
    let mac: File?, windows: File?, ios: File?

    private struct Sealed: Decodable { let release: String, signature: Data }
    static let feed = URL(string: "https://github.com/afreedy/kestrel-ios/releases/latest/download/update.json")!
    static let page = URL(string: "https://github.com/afreedy/kestrel-ios/releases/latest")!
    static let key = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEcic5soqlo5ZY3JCaCLGiBnYS2ngiGiHUYpmMALf1L3oypQGSTV5FBaUgLj+BMt/x0mku3F4F+9Jt82F11/WY5Q=="

    /// Nil unless the signature fits.
    static func read(_ data: Data, key: String = key) -> NewRelease? {
        guard data.count < 65_536, let sealed = try? JSONDecoder().decode(Sealed.self, from: data),
              let der = Data(base64Encoded: key), let key = try? P256.Signing.PublicKey(derRepresentation: der),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: sealed.signature),
              key.isValidSignature(signature, for: Data(sealed.release.utf8)) else { return nil }
        return try? JSONDecoder().decode(NewRelease.self, from: Data(sealed.release.utf8))
    }
    static func fetch(_ feed: URL = feed) async throws -> Data {
        let (data, answer) = try await URLSession.shared.data(for: URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        if let http = answer as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        return data
    }
    /// The build that is running. A release has to be higher, so an old one can't be offered again.
    static let own = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
}
