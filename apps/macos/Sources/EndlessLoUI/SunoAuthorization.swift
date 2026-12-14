import AppKit
import CryptoKit
import Network

final class SunoHTTP: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 100
        return URLSession(configuration: config, delegate: SunoHTTP(), delegateQueue: nil)
    }()

    static func allowedPlaybackURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["suno.com", "suno.ai"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard task.originalRequest?.httpMethod == "GET", let url = request.url, Self.allowedPlaybackURL(url)
        else { return completionHandler(nil) }
        // Never forward OAuth credentials to a media CDN.
        completionHandler(URLRequest(url: url))
    }
}

/// Public native client, authorization code + S256 PKCE. Keep credentials in
/// memory only. No password, cookie export, app secret or persistent API key.
@MainActor
final class SunoAuthorization {
    private static let issuer = URL(string: "https://studio-api-prod.suno.com/api/v2/external/oauth/")!
    private static let scopes = "api:v0 credits:spend library:read profile:read offline_access"
    private let session: URLSession
    private var client = ""
    private var access = ""
    private var refresh: String?
    private var expiry = Date.distantPast

    init(session: URLSession = SunoHTTP.session) { self.session = session }

    func signIn(openBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws {
        let callback = try BrowserCallback()
        defer { callback.stop() }
        let redirect = try await callback.start()
        let registration: JSONObject = [
            "client_name": "EndlessLo", "redirect_uris": [redirect],
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
            "token_endpoint_auth_method": "none", "scope": Self.scopes,
        ]
        let response = try await post("register/", body: JSONSerialization.data(withJSONObject: registration),
                                      type: "application/json")
        guard let id = response["client_id"] as? String, !id.isEmpty else { throw SunoError.authorization }
        client = id
        let verifier = Self.random()
        let challenge = Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.random()
        var url = URLComponents(url: Self.issuer.appendingPathComponent("authorize/"), resolvingAgainstBaseURL: false)!
        url.queryItems = [
            "client_id": client, "response_type": "code", "redirect_uri": redirect,
            "resource": SunoMCP.endpoint.absoluteString, "scope": Self.scopes, "state": state,
            "code_challenge_method": "S256", "code_challenge": challenge,
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        try Task.checkCancellation()
        guard let target = url.url, openBrowser(target) else { throw SunoError.authorization }
        let code = try await callback.receive(state: state)
        try await exchange(["grant_type": "authorization_code", "code": code,
                            "code_verifier": verifier, "redirect_uri": redirect])
    }

    func token() async throws -> String {
        if expiry.timeIntervalSinceNow < 90 {
            guard let refresh else { throw SunoError.authorization }
            try await exchange(["grant_type": "refresh_token", "refresh_token": refresh])
        }
        return access
    }

    private func exchange(_ fields: [String: String]) async throws {
        var form = fields
        form["client_id"] = client
        form["resource"] = SunoMCP.endpoint.absoluteString
        var parts = URLComponents()
        parts.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        let body = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let result = try await post("token/", body: Data(body.utf8), type: "application/x-www-form-urlencoded")
        guard let token = result["access_token"] as? String, !token.isEmpty else { throw SunoError.authorization }
        access = token
        refresh = result["refresh_token"] as? String ?? refresh
        expiry = Date().addingTimeInterval(result["expires_in"] as? Double ?? 3600)
    }

    private func post(_ path: String, body: Data, type: String) async throws -> JSONObject {
        var request = URLRequest(url: Self.issuer.appendingPathComponent(path), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let object = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw SunoError.authorization
        }
        return object
    }

    private static func random() -> String {
        base64(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Listen only on IPv4 loopback and only during a user-initiated browser sign-in.
@MainActor
final class BrowserCallback {
    private let listener: NWListener
    private let ready = AsyncThrowingStream<UInt16, Error>.makeStream()
    private let callbacks = AsyncThrowingStream<String, Error>.makeStream()
    private var timeout: Task<Void, Never>?
    private var state = ""

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params)
    }

    func start() async throws -> String {
        listener.stateUpdateHandler = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                switch status {
                case .ready:
                    if let port = self.listener.port { self.ready.continuation.yield(port.rawValue) }
                case .failed: self.stop()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
                Task { @MainActor in
                    let line = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")[0]
                    guard let self, let code = Self.code(line: line, state: self.state) else {
                        connection.cancel()
                        return
                    }
                    let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nEndlessLo — Return to the app."
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    self.callbacks.continuation.yield(code)
                }
            }
        }
        listener.start(queue: .main)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { self?.stop() }
        }
        for try await port in ready.stream { return "http://127.0.0.1:\(port)/callback" }
        throw SunoError.authorization
    }

    func receive(state: String) async throws -> String {
        self.state = state
        for try await code in callbacks.stream {
            guard !code.isEmpty else { throw SunoError.authorization }
            return code
        }
        throw SunoError.authorization
    }

    static func code(line: String, state: String) -> String? {
        let parts = line.split(separator: " ")
        guard !state.isEmpty, parts.count == 3, parts[0] == "GET",
              let url = URLComponents(string: String(parts[1])), url.path == "/callback",
              let query = url.queryItems, query.filter({ $0.name == "state" }).map(\.value) == [state]
        else { return nil }
        return query.first(where: { $0.name == "code" })?.value ?? ""
    }

    func stop() {
        timeout?.cancel()
        listener.cancel()
        ready.continuation.finish()
        callbacks.continuation.finish()
    }
}
