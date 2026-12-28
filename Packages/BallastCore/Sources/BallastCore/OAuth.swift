import CryptoKit
import Foundation

/// "Sign in with Ballast": the Mac app is an OAuth 2.1 public client of the user's own server (RFC 8252),
/// with PKCE S256, a private-use redirect scheme and tokens bound to the REST API (RFC 8707).
public enum OAuth {
    public static let redirectURI = "ballast://oauth/callback"
    public static let scopes = "read write"
    public static let clientName = "Ballast for Mac"

    public struct Metadata: Codable, Sendable, Equatable {
        public var issuer: String
        public var authorizationEndpoint: String
        public var tokenEndpoint: String
        public var registrationEndpoint: String
        public var revocationEndpoint: String?

        public init(
            issuer: String, authorizationEndpoint: String, tokenEndpoint: String, registrationEndpoint: String,
            revocationEndpoint: String? = nil
        ) {
            self.issuer = issuer
            self.authorizationEndpoint = authorizationEndpoint
            self.tokenEndpoint = tokenEndpoint
            self.registrationEndpoint = registrationEndpoint
            self.revocationEndpoint = revocationEndpoint
        }

        enum CodingKeys: String, CodingKey {
            case issuer
            case authorizationEndpoint = "authorization_endpoint"
            case tokenEndpoint = "token_endpoint"
            case registrationEndpoint = "registration_endpoint"
            case revocationEndpoint = "revocation_endpoint"
        }
    }

    /// The token pair, kept in the Keychain.
    public struct Tokens: Codable, Sendable, Equatable {
        public var accessToken: String
        public var refreshToken: String
        public var expiresAt: Date
        public var scope: String
        public init(accessToken: String, refreshToken: String, expiresAt: Date, scope: String) {
            self.accessToken = accessToken
            self.refreshToken = refreshToken
            self.expiresAt = expiresAt
            self.scope = scope
        }
    }

    /// Where the app is signed in: the server's issuer and the client id it registered there.
    public struct Account: Codable, Sendable, Equatable {
        public var issuer: URL
        /// The address the user entered, where the app sends API requests. The same as the issuer in
        /// production; may differ behind a proxy whose public URL the server knows as `APP_URL`.
        public var server: URL
        public var clientId: String
        public var metadata: Metadata
        public init(issuer: URL, server: URL? = nil, clientId: String, metadata: Metadata) {
            self.issuer = issuer
            self.server = server ?? issuer
            self.clientId = clientId
            self.metadata = metadata
        }
        /// The protected resource tokens are issued for.
        public var resource: String { issuer.absoluteString.trimmingSuffix("/") + "/api/v1" }
    }

    /// One authorization in progress: what the callback must match.
    public struct Pending: Sendable {
        public var account: Account
        public var verifier: String
        public var state: String
        public var url: URL
    }

    public enum Failure: Error, Equatable, Sendable {
        case notBallast
        case registrationRefused(String)
        case denied(String)
        case stateMismatch
        case wrongIssuer
        case tokenRefused(String)
    }

    // MARK: Server URL

    /// Reads what the user typed or a `ballast://connect?server=…` link into a server origin. `http` only for
    /// loopback, as the server requires for redirect URIs.
    public static func serverURL(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = URLComponents(string: text), link.scheme == "ballast",
            let server = link.queryItems?.first(where: { $0.name == "server" })?.value
        {
            text = server
        }
        if !text.contains("://") { text = (isLoopback(text) ? "http://" : "https://") + text }
        guard var components = URLComponents(string: text), let host = components.host, !host.isEmpty,
            components.scheme == "https" || (components.scheme == "http" && isLoopback(host))
        else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func isLoopback(_ text: String) -> Bool {
        let host = text.split(separator: ":").first.map(String.init) ?? text
        return ["localhost", "127.0.0.1", "[::1]"].contains(host.split(separator: "/").first.map(String.init) ?? host)
    }

    // MARK: Flow

    public static func discover(_ server: URL, transport: Transport) async throws -> Metadata {
        var request = URLRequest(url: server.appending(path: ".well-known/oauth-authorization-server"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await BallastAPI.perform(request, transport)
        guard response.statusCode == 200, let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
            isTrustworthy(metadata)
        else { throw Failure.notBallast }
        return metadata
    }

    /// Every endpoint is on the issuer's own origin, over https (http on loopback): a server can't name another's
    /// sign-in page and collect the code itself.
    static func isTrustworthy(_ metadata: Metadata) -> Bool {
        guard let issuer = serverURL(from: metadata.issuer) else { return false }
        return [
            metadata.authorizationEndpoint, metadata.tokenEndpoint, metadata.registrationEndpoint,
            metadata.revocationEndpoint,
        ].compactMap { $0 }.allSatisfy { URL(string: $0) != nil && serverURL(from: $0) == issuer }
    }

    /// Where API requests go: the issuer the tokens are for, so a server that only claims it never receives them.
    /// A server on this Mac keeps its address (its public URL may be another).
    public static func apiServer(_ server: URL, issuer: URL) -> URL {
        server.host().map(isLoopback) == true ? server : issuer
    }

    /// Dynamic client registration (RFC 7591). The server forgets registrations that never get a token.
    public static func register(_ metadata: Metadata, transport: Transport) async throws -> String {
        var request = URLRequest(url: URL(string: metadata.registrationEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": clientName, "redirect_uris": [redirectURI],
        ])
        let (data, response) = try await BallastAPI.perform(request, transport)
        struct Registered: Decodable {
            var clientId: String
            enum CodingKeys: String, CodingKey { case clientId = "client_id" }
        }
        guard (200..<300).contains(response.statusCode),
            let registered = try? JSONDecoder().decode(Registered.self, from: data)
        else { throw Failure.registrationRefused(oauthError(data)) }
        return registered.clientId
    }

    public static func begin(_ account: Account) -> Pending {
        let verifier = randomURLSafe(bytes: 48)
        let state = randomURLSafe(bytes: 24)
        var components = URLComponents(string: account.metadata.authorizationEndpoint)!
        components.queryItems = [
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: account.clientId),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "code_challenge", value: challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "scope", value: scopes),
            .init(name: "state", value: state),
            .init(name: "resource", value: account.resource),
        ]
        return Pending(account: account, verifier: verifier, state: state, url: components.url!)
    }

    /// Checks the redirect and exchanges its code for tokens.
    public static func complete(_ pending: Pending, callback: URL, transport: Transport) async throws -> Tokens {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == pending.state else { throw Failure.stateMismatch }
        if let error = value("error") { throw Failure.denied(value("error_description") ?? error) }
        if let iss = value("iss"), iss.trimmingSuffix("/") != pending.account.metadata.issuer.trimmingSuffix("/") {
            throw Failure.wrongIssuer
        }
        guard let code = value("code") else { throw Failure.denied("") }
        return try await token(
            pending.account,
            form: [
                "grant_type": "authorization_code", "code": code, "client_id": pending.account.clientId,
                "redirect_uri": redirectURI, "code_verifier": pending.verifier, "resource": pending.account.resource,
            ], transport: transport)
    }

    public static func refresh(_ account: Account, _ tokens: Tokens, transport: Transport) async throws -> Tokens {
        try await token(
            account,
            form: ["grant_type": "refresh_token", "refresh_token": tokens.refreshToken, "client_id": account.clientId],
            transport: transport)
    }

    public static func revoke(_ account: Account, _ tokens: Tokens, transport: Transport) async {
        guard let endpoint = account.metadata.revocationEndpoint.flatMap(URL.init(string:)) else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(["token": tokens.refreshToken, "client_id": account.clientId])
        _ = try? await transport.send(request)
    }

    static func token(_ account: Account, form: [String: String], transport: Transport) async throws -> Tokens {
        var request = URLRequest(url: URL(string: account.metadata.tokenEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(form)
        let (data, response) = try await BallastAPI.perform(request, transport)
        if response.statusCode == 429 || response.statusCode >= 500 {
            throw APIError.unavailable(status: response.statusCode)
        }
        struct Answer: Decodable {
            var accessToken: String
            var refreshToken: String
            var expiresIn: Double
            var scope: String?
            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case refreshToken = "refresh_token"
                case expiresIn = "expires_in"
                case scope
            }
        }
        guard response.statusCode == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            // Only an OAuth error is the server's refusal; anything else is a proxy's, while the server restarts.
            let reason = oauthError(data)
            throw reason.isEmpty ? APIError.unavailable(status: response.statusCode) : Failure.tokenRefused(reason)
        }
        return Tokens(
            accessToken: answer.accessToken, refreshToken: answer.refreshToken,
            expiresAt: Date.now.addingTimeInterval(answer.expiresIn), scope: answer.scope ?? scopes)
    }

    // MARK: Helpers

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomURLSafe(bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &generator) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func formBody(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(
            form.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
                .joined(separator: "&").utf8)
    }

    static func oauthError(_ data: Data) -> String {
        struct Body: Decodable {
            var error: String?
            var description: String?
            enum CodingKeys: String, CodingKey {
                case error
                case description = "error_description"
            }
        }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        return body?.description ?? body?.error ?? ""
    }
}

/// Where the tokens live: the Keychain in the app, memory in tests.
public protocol TokenStore: Sendable {
    /// Nil when there are none; throws when they can't be read now (a locked Keychain), which isn't signed out.
    func load() throws -> OAuth.Tokens?
    func save(_ tokens: OAuth.Tokens?)
}

/// Hands out a valid access token, refreshing it when it expires. Refreshes are serialised: the server rotates
/// refresh tokens and revokes the whole session when one is used twice.
public actor AuthSession {
    public let account: OAuth.Account
    let store: TokenStore
    let transport: Transport
    private var refreshing: Task<OAuth.Tokens, Error>?
    /// Called once the server refused the refresh token: the app shows "Sign in again".
    private let onSignedOut: @Sendable () -> Void

    public init(
        account: OAuth.Account, store: TokenStore, transport: Transport = URLSessionTransport(),
        onSignedOut: @escaping @Sendable () -> Void = {}
    ) {
        self.account = account
        self.store = store
        self.transport = transport
        self.onSignedOut = onSignedOut
    }

    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        let stored: OAuth.Tokens?
        do { stored = try store.load() } catch { throw APIError.offline }
        guard let tokens = stored else { throw APIError.signedOut }
        if !forceRefresh && tokens.expiresAt > Date.now.addingTimeInterval(60) { return tokens.accessToken }
        return try await refreshed(from: tokens).accessToken
    }

    private func refreshed(from tokens: OAuth.Tokens) async throws -> OAuth.Tokens {
        if let refreshing { return try await refreshing.value }
        let task = Task { [account, transport, store] in
            do {
                let fresh = try await OAuth.refresh(account, tokens, transport: transport)
                // Signed out (or in again) meanwhile: these tokens are nobody's now.
                guard try store.load() == tokens else { throw CancellationError() }
                store.save(fresh)
                return fresh
            } catch let error as APIError {
                throw error
            } catch {
                guard try store.load() == tokens else { throw CancellationError() }
                store.save(nil)
                throw APIError.signedOut
            }
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            return try await task.value
        } catch APIError.signedOut {
            onSignedOut()
            throw APIError.signedOut
        }
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
