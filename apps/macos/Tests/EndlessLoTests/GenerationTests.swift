import AVFoundation
import CryptoKit
@testable import EndlessLoUI
import Foundation
import XCTest

private final class StubService: URLProtocol {
    static var reply: ((URLRequest) throws -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, body) = try Self.reply!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

final class GenerationTests: XCTestCase {
    private var session: URLSession!
    private let plan = SunoRequest(id: "study_1", description: "Lo-Fi, no vocals", duration: 155)

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubService.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        StubService.reply = nil
    }

    private func requestBody(_ request: URLRequest) -> Data {
        var body = request.httpBody ?? Data()
        if let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while input.hasBytesAvailable {
                let count = input.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        return body
    }

    private func response(_ request: URLRequest, tool: (String, JSONObject) throws -> JSONObject) throws
        -> (Int, [String: String], Data) {
        XCTAssertEqual(request.url, SunoMCP.endpoint)
        let body = requestBody(request)
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? JSONObject)
        var result: JSONObject
        switch message["method"] as? String {
        case "initialize":
            result = ["protocolVersion": "2025-06-18"]
        case "notifications/initialized": return (202, [:], Data())
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "MCP-Session-Id"), "test-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "MCP-Protocol-Version"), "2025-06-18")
            let params = try XCTUnwrap(message["params"] as? JSONObject)
            result = try tool(params["name"] as! String, params["arguments"] as! JSONObject)
        }
        let json: JSONObject = ["jsonrpc": "2.0", "id": message["id"]!, "result": result]
        let data = try JSONSerialization.data(withJSONObject: json)
        if message["method"] as? String == "initialize" {
            return (200, ["Content-Type": "application/json", "MCP-Session-Id": "test-session"], data)
        }
        return (200, ["Content-Type": "text/event-stream"], Data("event: message\r\ndata: ".utf8) + data + Data("\r\n\r\n".utf8))
    }

    func testNoSongCreditsNeverCreatesOrUsesDownloadBalance() async throws {
        var calls = [String]()
        StubService.reply = { request in
            try self.response(request) { name, _ in
                calls.append(name)
                return ["structuredContent": ["suno_account": ["credits_remaining": 0, "download_credits_remaining": 80]]]
            }
        }
        do {
            _ = try await SunoMCP(token: "mock", session: session).generate(plan) { true }
            XCTFail("expected fallback")
        } catch SunoError.credits {}
        XCTAssertEqual(calls, ["account-usage"])
        XCTAssertNil(SunoMCP.balance(["credits_remaining": true]))
        XCTAssertNil(SunoMCP.balance(["download_credits_remaining": 55]))
    }

    func testCreditRefusalAfterPreflightIsNeverRetried() async throws {
        var calls = [String]()
        StubService.reply = { request in
            try self.response(request) { name, args in
                calls.append(name)
                if name == "account-usage" { return ["structuredContent": ["credits_left": 5]] }
                XCTAssertEqual(args["instrumental"] as? Bool, true)
                XCTAssertEqual(args["duration"] as? Int, self.plan.duration)
                XCTAssertEqual(args["idempotency_key"] as? String, "endlesslo-study_1")
                return ["isError": true, "content": [["type": "text", "text": #"{"code":"insufficient_credits"}"#]]]
            }
        }
        do {
            _ = try await SunoMCP(token: "mock", session: session).generate(plan) { true }
            XCTFail("expected refusal")
        } catch SunoError.credits {}
        XCTAssertEqual(calls, ["account-usage", "audio-create"])
    }

    func testLateSkipPreventsCharge() async throws {
        StubService.reply = { request in
            try self.response(request) { name, _ in
                XCTAssertEqual(name, "account-usage")
                return ["structuredContent": ["credits_remaining": 100]]
            }
        }
        do {
            _ = try await SunoMCP(token: "mock", session: session).generate(plan) { false }
            XCTFail("expected cancellation")
        } catch is CancellationError {}
    }

    func testStreamableHTTPThroughPlaybackAndResampling() async throws {
        let media = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: media) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<88200 { buffer.floatChannelData![0][i] = 0.1 * sin(Float(i) / 20) }
        try AVAudioFile(forWriting: media, settings: format.settings).write(from: buffer)
        var calls = [String]()
        StubService.reply = { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.absoluteString, "https://api.suno.com/v0/audio/clip-a/stream")
                return (200, ["Content-Type": "audio/wav"], try Data(contentsOf: media))
            }
            return try self.response(request) { name, args in
                calls.append(name)
                switch name {
                case "account-usage": return ["structuredContent": ["suno_account": ["credits_remaining": 30]]]
                case "audio-create":
                    return ["content": [["type": "text", "text": #"{"clip_ids":["clip-a","clip-b"]}"# + "\nTwo clips."]]]
                case "audio-wait":
                    XCTAssertEqual(args["ids"] as? [String], ["clip-a", "clip-b"])
                    return ["structuredContent": ["clips": [["id": "clip-a", "status": "complete"]]]]
                default: throw SunoError.unavailable
                }
            }
        }
        let pcm = try await SunoMCP(token: "mock", session: session).generate(plan) { true }
        XCTAssertEqual(calls, ["account-usage", "audio-create", "audio-wait"])
        XCTAssertEqual(Double(pcm.count), 192000, accuracy: 16)
        XCTAssertEqual(pcm[1000], pcm[1001], accuracy: 0.0001)
        XCTAssertGreaterThan(pcm[1000...2000].max()!, 0.05)
    }

    @MainActor
    func testOAuthRegistrationPKCEAndRefreshWithoutAnAccount() async throws {
        let auth = SunoAuthorization(session: session)
        var challenge = ""
        var redirect = ""
        var grants = [String]()
        StubService.reply = { request in
            XCTAssertEqual(request.url?.host, "studio-api-prod.suno.com")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = self.requestBody(request)
            let response: JSONObject
            if request.url?.lastPathComponent == "register" {
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? JSONObject)
                XCTAssertEqual(payload["token_endpoint_auth_method"] as? String, "none")
                redirect = try XCTUnwrap((payload["redirect_uris"] as? [String])?.first)
                XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
                response = ["client_id": "test-client"]
            } else {
                XCTAssertEqual(request.url?.lastPathComponent, "token")
                let items = URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems ?? []
                let form = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(form["resource"], SunoMCP.endpoint.absoluteString)
                XCTAssertEqual(form["client_id"], "test-client")
                grants.append(try XCTUnwrap(form["grant_type"]))
                if grants.count == 1 {
                    let verifier = try XCTUnwrap(form["code_verifier"])
                    let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                    XCTAssertEqual(challenge, hash.replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))
                    XCTAssertEqual(form["code"], "sample+code")
                    XCTAssertEqual(form["redirect_uri"], redirect)
                    response = ["access_token": "mock-expired", "expires_in": 1, "refresh_token": "mock-refresh"]
                } else {
                    XCTAssertEqual(form["refresh_token"], "mock-refresh")
                    response = ["access_token": "mock-current", "expires_in": 3600]
                }
            }
            return (200, [:], try JSONSerialization.data(withJSONObject: response))
        }
        try await auth.signIn { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["code_challenge_method"], "S256")
            XCTAssertEqual(query["redirect_uri"], redirect)
            challenge = query["code_challenge"] ?? ""
            guard let state = query["state"], let target = URL(string: redirect + "?code=sample%2Bcode&state=" + state)
            else { return false }
            URLSession.shared.dataTask(with: target).resume()
            return true
        }
        let value = try await auth.token()
        XCTAssertEqual(value, "mock-current")
        XCTAssertEqual(grants, ["authorization_code", "refresh_token"])
    }

    @MainActor
    func testAuthorizationCallbackIsLoopbackOnlyAndChecksState() async throws {
        let callback = try BrowserCallback()
        defer { callback.stop() }
        let redirect = try await callback.start()
        XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
        XCTAssertNil(BrowserCallback.code(line: "GET /callback?state=no&code=A HTTP/1.1", state: "ok"))
        XCTAssertNil(BrowserCallback.code(line: "GET /else?state=ok&code=A HTTP/1.1", state: "ok"))
        let wait = Task { try await callback.receive(state: "ok") }
        let (_, response) = try await URLSession.shared.data(from: URL(string: redirect + "?state=ok&code=test%2Bvalue")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let code = try await wait.value
        XCTAssertEqual(code, "test+value")
        XCTAssertFalse(SunoHTTP.allowedPlaybackURL(URL(string: "https://suno.com.other.test/a.mp3")!))
        XCTAssertFalse(SunoHTTP.allowedPlaybackURL(URL(string: "http://cdn1.suno.ai/a.mp3")!))
    }

    func testInstallerResumesAndRejectsCorruption() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let part = root.appendingPathComponent(".endlesslo-\(ModelInstaller.revision)/weights")
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: part)
        let expected = Data([1, 2, 3, 4, 5, 6])
        let hash = SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined()
        var installer = ModelInstaller(destination: root.appendingPathComponent("flash"))
        installer.assets = [.init("weights", 6, hash)]
        installer.session = session
        installer.chunkSize = 3
        let file = installer.destination.appendingPathComponent("weights")
        var corrupt = true
        StubService.reply = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=3-5")
            return (206, ["Content-Range": "bytes 3-5/6"], Data([4, 5, corrupt ? 0 : 6]))
        }
        do {
            try await installer.install { _ in }
            XCTFail("bad SHA-256")
        } catch ModelInstaller.Failure.integrity {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        corrupt = false
        try Data([1, 2, 3]).write(to: part)
        try await installer.install { _ in }
        XCTAssertEqual(try Data(contentsOf: file), expected)
        StubService.reply = { _ in throw URLError(.notConnectedToInternet) }
        try await installer.install { _ in }
    }
}
