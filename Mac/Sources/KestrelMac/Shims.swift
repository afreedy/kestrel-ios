import Foundation

/// The two things the shared files need that the iPhone app keeps elsewhere.
struct GlideError: LocalizedError {
    let message: String
    var account = false
    init(_ message: String) { self.message = message }
    static func account(_ message: String) -> Self { var error = Self(message); error.account = true; return error }
    var errorDescription: String? { message }
}
enum ProviderVault {
    /// Nothing is stored here: the bridge's key is read from its own file (see MacBrain).
    static func data(_ name: String) -> Data? { nil }
    static func write(_ data: Data, _ name: String) throws {}
}
extension Data {
    init?(base64URL text: String) {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while plain.count % 4 != 0 { plain += "=" }
        self.init(base64Encoded: plain)
    }
}
