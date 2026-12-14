import CryptoKit
import Foundation

/// The exact files used by our pinned engine, including the speculative drafter.
/// Never let a remote manifest choose a local path or change the installed weights.
struct ModelInstaller {
    struct Asset {
        let path: String
        let size: Int64
        let sha256: String

        init(_ path: String, _ size: Int64, _ sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256
        }
    }

    enum Failure: Error {
        case space, busy, integrity, response
    }

    static let revision = "324721834ebcd1cf5a127fbdef6477750abed694"
    static let repository = URL(string: "https://huggingface.co/mlx-community/ACE-Music-V1-Flash-4bit")!
    static let files: [Asset] = [
        Asset("LICENSE", 14145, "a1a67b8bb86ac2b13a203a5029acf119c79b72f6e7c8715d848d5fe1316a4f16"),
        Asset("LICENSE-APACHE-2.0.txt", 11358, "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
        Asset("NOTICE", 708, "90e8d53827ac1b005a9b9f7ce06685e74aa76276899ea5e4cd06c006f754ec70"),
        Asset("dit/tokenizer/tokenizer.json", 12807982, "5f9e4d4901a92b997e463c1f46055088b6cca5ca61a6522d1b9f64c4bb81cb42"),
        Asset("lm/tokenizer.json", 26084173, "180dc437638af067d84fa6fc44cc14a0073785b6451684dd2a0c25115b4814e9"),
        Asset("lm/loop/weights.safetensors", 8397032, "c89242cc2f040dc5c845f7c200cc2eb699a5158362968727b1d09ee0beb42c75"),
        Asset("drafter/model.safetensors", 3112621250, "7e7eb20cabb49896bba6128b68b96dc05a51d9af68e14969dcb048421e135ed9"),
        Asset("decoder/weights.safetensors", 724341928, "e36eb8810b8eb80ab82de01996c911a3633eeb4b7ddb0c54c7ca469219790d77"),
        Asset("dit/weights.safetensors", 5875962576, "338b34787ac0dd4b35310de62f6025bd0a1fd4a33e89daf0aa602cc2f1252db9"),
        Asset("lm/model.safetensors", 1096873622, "c5386ed0a8bc4a2d5dc6861d1d1088c7c350e69e58c2ae2fc2b191955b683208"),
    ]
    static let size = files.reduce(Int64(0)) { $0 + $1.size }
    static let sizeLabel = String(format: "%.1f GB", Double(size) / 1e9)

    let destination: URL
    var assets = files
    var chunkSize: Int64 = 64 * 1024 * 1024
    var session = URLSession(configuration: .ephemeral)

    func install(progress: @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".endlesslo-\(Self.revision)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let lock = open(staging.appendingPathComponent("lock").path, O_RDWR | O_CREAT, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }

        // Retain complete chunks on interruption. Verify the whole file, including
        // resumed bytes, before making it visible to the shared MLX cache.
        let total = assets.reduce(Int64(0)) { $0 + $1.size }
        var remaining = total
        for asset in assets {
            let file = destination.appendingPathComponent(asset.path)
            let part = staging.appendingPathComponent(asset.path)
            if fileSize(file) == asset.size {
                remaining -= asset.size
            } else {
                remaining -= min(fileSize(part), asset.size)
            }
        }
        if let free = try staging.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < remaining + chunkSize { throw Failure.space }

        var completed: Int64 = 0
        for asset in assets {
            try Task.checkCancellation()
            let file = destination.appendingPathComponent(asset.path)
            let part = staging.appendingPathComponent(asset.path)
            if try fileSize(file) != asset.size || !matches(file, asset) {
                try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: part.path) || fileSize(part) > asset.size {
                    try Data().write(to: part, options: .atomic)
                }
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                var offset = Int64(try handle.seekToEnd())
                while offset < asset.size {
                    try Task.checkCancellation()
                    progress(Double(completed + offset) / Double(total))
                    let end = min(offset + chunkSize, asset.size) - 1
                    let bytes = try await fetch(asset, start: offset, end: end)
                    try handle.write(contentsOf: bytes)
                    offset = end + 1
                }
                try handle.synchronize()
                guard try matches(part, asset) else {
                    try fm.removeItem(at: part)
                    throw Failure.integrity
                }
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if rename(part.path, file.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            completed += asset.size
            progress(Double(completed) / Double(total))
        }
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func matches(_ url: URL, _ asset: Asset) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 4 * 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == asset.sha256
    }

    private func fetch(_ asset: Asset, start: Int64, end: Int64) async throws -> Data {
        let url = Self.repository.appendingPathComponent("resolve/\(Self.revision)/\(asset.path)")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if start != 0 || end + 1 != asset.size {
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        }
        let (tmp, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              fileSize(tmp) == end - start + 1 else { throw Failure.response }
        if http.statusCode == 206 {
            guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end)/\(asset.size)"
            else { throw Failure.response }
        } else if http.statusCode != 200 || start != 0 || end + 1 != asset.size {
            throw Failure.response
        }
        return try Data(contentsOf: tmp, options: .mappedIfSafe)
    }
}
