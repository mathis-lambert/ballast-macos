import BallastCore
import Foundation
import Security

/// OAuth tokens in the login Keychain, one item per server. Never in UserDefaults, never in logs.
final class KeychainTokens: TokenStore, @unchecked Sendable {
    static let service = "fr.mathislambert.Ballast.oauth"
    let server: String
    private let lock = NSLock()
    private var cached: OAuth.Tokens??

    init(server: URL) { self.server = server.absoluteString }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: server,
        ]
    }

    func load() -> OAuth.Tokens? {
        lock.withLock {
            if let cached { return cached }
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let tokens: OAuth.Tokens? =
                SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess
                ? (result as? Data).flatMap { try? JSONDecoder.ballast.decode(OAuth.Tokens.self, from: $0) } : nil
            cached = .some(tokens)
            return tokens
        }
    }

    func save(_ tokens: OAuth.Tokens?) {
        lock.withLock {
            cached = .some(tokens)
            SecItemDelete(query as CFDictionary)
            guard let tokens, let data = try? JSONEncoder.ballast.encode(tokens) else { return }
            var q = query
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            q[kSecAttrLabel as String] = "Ballast (\(server))"
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}

/// The token store for a server: the Keychain. Debug builds can use a private file instead
/// (`BALLAST_TOKEN_FILE`), for automated runs of ad-hoc signed builds, whose Keychain access changes
/// with every build.
func tokenStore(for server: URL) -> TokenStore {
    #if DEBUG
        if let path = ProcessInfo.processInfo.environment["BALLAST_TOKEN_FILE"] { return FileTokens(path: path) }
    #endif
    return KeychainTokens(server: server)
}

#if DEBUG
    final class FileTokens: TokenStore, @unchecked Sendable {
        let path: String
        private let lock = NSLock()
        init(path: String) { self.path = path }
        func load() -> OAuth.Tokens? {
            lock.withLock {
                FileManager.default.contents(atPath: path).flatMap {
                    try? JSONDecoder.ballast.decode(OAuth.Tokens.self, from: $0)
                }
            }
        }
        func save(_ tokens: OAuth.Tokens?) {
            lock.withLock {
                guard let tokens, let data = try? JSONEncoder.ballast.encode(tokens) else {
                    try? FileManager.default.removeItem(atPath: path)
                    return
                }
                FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
            }
        }
    }
#endif
