import BallastCore
import Foundation
import OSLog
import Security

nonisolated private let log = Logger(subsystem: "fr.mathislambert.Ballast", category: "keychain")

/// OAuth tokens in the login Keychain, one item per server. Never in UserDefaults, never in logs.
final class KeychainTokens: TokenStore, @unchecked Sendable {
    static let service = "fr.mathislambert.Ballast.oauth"
    let server: String
    private let lock = NSLock()
    /// What the Keychain holds, once it answered.
    private var cached: OAuth.Tokens??
    /// The Keychain refused the last write: tried again at the next read.
    private var unsaved = false

    struct Unreadable: Error { let status: OSStatus }

    init(server: URL) { self.server = server.absoluteString }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: server,
        ]
    }

    func load() throws -> OAuth.Tokens? {
        try lock.withLock {
            if unsaved { write() }
            if let cached { return cached }
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(q as CFDictionary, &result)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                log.error("reading the tokens failed: \(status, privacy: .public)")
                throw Unreadable(status: status)
            }
            let tokens = (result as? Data).flatMap { try? JSONDecoder.ballast.decode(OAuth.Tokens.self, from: $0) }
            cached = .some(tokens)
            return tokens
        }
    }

    func save(_ tokens: OAuth.Tokens?) {
        lock.withLock {
            cached = .some(tokens)
            write()
        }
    }

    /// Writes `cached`, under the lock.
    private func write() {
        var status = SecItemDelete(query as CFDictionary)
        if let tokens = cached ?? nil, let data = try? JSONEncoder.ballast.encode(tokens) {
            var q = query
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            q[kSecAttrLabel as String] = "Ballast (\(server))"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        unsaved = status != errSecSuccess && status != errSecItemNotFound
        if unsaved { log.error("saving the tokens failed: \(status, privacy: .public)") }
    }
}

/// The token store for a server, one for the whole app so that a sign-out is seen by whoever holds it: the
/// Keychain. Debug builds can use a private file instead
/// (`BALLAST_TOKEN_FILE`), for automated runs of ad-hoc signed builds, whose Keychain access changes
/// with every build.
@MainActor
func tokenStore(for server: URL) -> TokenStore {
    #if DEBUG
        if let path = ProcessInfo.processInfo.environment["BALLAST_TOKEN_FILE"] { return FileTokens(path: path) }
    #endif
    if let known = keychains[server] { return known }
    let store = KeychainTokens(server: server)
    keychains[server] = store
    return store
}

@MainActor private var keychains: [URL: KeychainTokens] = [:]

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
