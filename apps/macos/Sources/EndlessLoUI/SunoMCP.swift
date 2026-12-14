import AudioToolbox
import Foundation

struct SunoRequest: Decodable, Equatable {
    let id: String
    let description: String
    let duration: Int
}

enum SunoError: Error {
    case authorization, credits, unavailable, playback
}

typealias JSONObject = [String: Any]

/// One Streamable HTTP session per track. No automatic replay of a paid call,
/// including after transport errors, session expiry, or an unreadable response.
final class SunoMCP {
    static let endpoint = URL(string: "https://api.suno.com/mcp")!
    private let token: String
    private let session: URLSession
    private var sessionID: String?
    private var version: String?
    private var sequence = 0

    init(token: String, session: URLSession = SunoHTTP.session) {
        self.token = token
        self.session = session
    }

    func generate(_ plan: SunoRequest, canSpend: @MainActor () -> Bool) async throws -> [Float] {
        let server = try await rpc("initialize", [
            "protocolVersion": "2025-11-25", "capabilities": JSONObject(),
            "clientInfo": ["name": "EndlessLo", "version": "0.1.0"],
        ])
        guard let agreed = server["protocolVersion"] as? String,
              ["2025-03-26", "2025-06-18", "2025-11-25"].contains(agreed)
        else { throw SunoError.unavailable }
        version = agreed
        _ = try await rpc("notifications/initialized", [:], notification: true)

        let usage = try await tool("account-usage", [:])
        guard let balance = Self.balance(usage) else { throw SunoError.unavailable }
        guard balance > 0 else { throw SunoError.credits }
        guard await canSpend() else { throw CancellationError() }
        try Task.checkCancellation()
        let creation = try await tool("audio-create", [
            "description": plan.description, "duration": plan.duration, "instrumental": true,
            "idempotency_key": "endlesslo-\(plan.id)",
        ])
        let ids = creation["clip_ids"] as? [String] ?? [creation["id"] as? String].compactMap { $0 }
        guard (1...4).contains(ids.count), ids.allSatisfy(Self.validID) else { throw SunoError.playback }
        var wait: JSONObject = ["until": "complete"]
        if ids.count == 1 { wait["id"] = ids[0] } else { wait["ids"] = ids }
        let deadline = ContinuousClock.now + .seconds(300)
        repeat {
            try Task.checkCancellation()
            let result = try await tool("audio-wait", wait)
            let clips = result["clips"] as? [JSONObject] ?? [result]
            if let clip = clips.first(where: { $0["status"] as? String == "complete" }),
               let id = clip["id"] as? String, ids.contains(id) {
                return try await playback(clip, id: id)
            }
            if clips.allSatisfy({ $0["error"] is String || ["error", "failed"].contains($0["status"] as? String ?? "") }) {
                throw SunoError.playback
            }
            try await Task.sleep(for: .seconds(2))
        } while ContinuousClock.now < deadline
        throw SunoError.playback
    }

    static func balance(_ usage: JSONObject) -> Int? {
        // Download and Visuals balances don't grant music generation.
        let account = usage["suno_account"] as? JSONObject ?? usage
        for key in ["credits_remaining", "credits_left", "total_credits_left", "remaining_credits", "credits"] {
            if let n = account[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                return n.intValue
            }
            if let text = account[key] as? String, let n = Int(text) { return n }
        }
        return nil
    }

    private static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private func tool(_ name: String, _ arguments: JSONObject) async throws -> JSONObject {
        let result = try await rpc("tools/call", ["name": name, "arguments": arguments])
        let blocks = result["content"] as? [JSONObject] ?? []
        let body = result["structuredContent"] as? JSONObject
            ?? blocks.compactMap { ($0["text"] as? String).flatMap(Self.leadingObject) }.first
        if result["isError"] as? Bool == true || body?["error"] is String {
            throw Self.failure(body ?? result)
        }
        guard let body else { throw SunoError.unavailable }
        return body
    }

    // Some Suno text blocks append a human-readable note after the JSON object.
    static func leadingObject(_ text: String) -> JSONObject? {
        var quoted = false, escaped = false, depth = 0
        for index in text.indices {
            let c = text[index]
            if escaped { escaped = false; continue }
            if quoted && c == "\\" { escaped = true; continue }
            if c == "\"" { quoted.toggle(); continue }
            if quoted { continue }
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 {
                    return try? JSONSerialization.jsonObject(with: Data(text[...index].utf8)) as? JSONObject
                }
            }
        }
        return nil
    }

    private static func failure(_ body: JSONObject) -> SunoError {
        let codes = ["reason", "code", "message", "error"].compactMap { body[$0] as? String }
            .joined(separator: " ").lowercased()
        if body["code"] as? Int == 402 || ["quota_exhausted", "insufficient_credits", "out of credits",
            "insufficient credits"].contains(where: codes.contains) { return .credits }
        return .unavailable
    }

    private func rpc(_ method: String, _ params: JSONObject, notification: Bool = false) async throws -> JSONObject {
        try Task.checkCancellation()
        sequence += 1
        var payload: JSONObject = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notification { payload["id"] = sequence }
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 75)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "MCP-Session-Id")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw SunoError.unavailable }
        switch http.statusCode {
        case 401, 403: throw SunoError.authorization
        case 402: throw SunoError.credits
        case 200...299: break
        default: throw SunoError.unavailable
        }
        if notification { return [:] }
        sessionID = http.value(forHTTPHeaderField: "MCP-Session-Id") ?? sessionID
        let streaming = http.mimeType == "text/event-stream"
        var message = ""
        for try await line in bytes.lines {
            if streaming && !line.hasPrefix("data:") { continue }
            message += streaming ? String(line.dropFirst(5)) : line
            guard message.utf8.count < 2_000_000 else { throw SunoError.unavailable }
            if streaming, let object = Self.leadingObject(message) {
                message = ""
                if object["id"] as? Int == sequence { return try unpack(object) }
            }
        }
        guard let object = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? JSONObject
        else { throw SunoError.unavailable }
        return try unpack(object)
    }

    private func unpack(_ object: JSONObject) throws -> JSONObject {
        guard object["id"] as? Int == sequence else { throw SunoError.unavailable }
        if let error = object["error"] as? JSONObject { throw Self.failure(error) }
        guard let result = object["result"] as? JSONObject else { throw SunoError.unavailable }
        return result
    }

    private func playback(_ clip: JSONObject, id: String) async throws -> [Float] {
        // Use the playback endpoint only. Never request a paid audio-download.
        let stream = URL(string: "https://api.suno.com/v0/audio/\(id)/stream")!
        let direct = ["audio_url", "stream_url", "mp3_url"].compactMap { clip[$0] as? String }
            .compactMap(URL.init(string:)).first(where: SunoHTTP.allowedPlaybackURL)
        var request = URLRequest(url: direct ?? stream, timeoutInterval: 60)
        if request.url == stream { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (url, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: url) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...64 * 1024 * 1024).contains(size) else { throw SunoError.playback }
        try Task.checkCancellation()
        return try Self.decode(url)
    }

    /// Core Audio performs the source decode, channel conversion and resampling.
    static func decode(_ url: URL) throws -> [Float] {
        var file: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &file) == noErr, let file else { throw SunoError.playback }
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8, mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout.size(ofValue: format)), &format) == noErr else { throw SunoError.playback }
        var pcm = [Float]()
        var buffer = [Float](repeating: 0, count: 32_768)
        while true {
            try Task.checkCancellation()
            var frames: UInt32 = 16_384
            let result = buffer.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(file, &frames, &list)
            }
            guard result == noErr, pcm.count + Int(frames) * 2 <= 600 * 96_000 else { throw SunoError.playback }
            if frames == 0 { break }
            pcm.append(contentsOf: buffer.prefix(Int(frames) * 2))
        }
        guard pcm.count >= 96_000, pcm.allSatisfy(\.isFinite) else { throw SunoError.playback }
        return pcm
    }
}
