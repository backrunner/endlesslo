import Foundation

/// Release metadata is untrusted input. The downloaded image and app must still
/// pass Developer ID, notarization, identity, and signed-version verification.
public actor AppUpdateClient {
    private let session: URLSession
    private let currentOSVersion: @Sendable (OperatingSystemVersion) -> Bool

    public init(
        session: URLSession? = nil,
        isOperatingSystemAtLeast: @escaping @Sendable (OperatingSystemVersion) -> Bool = {
            ProcessInfo.processInfo.isOperatingSystemAtLeast($0)
        }
    ) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 600
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            self.session = URLSession(configuration: configuration)
        }
        self.currentOSVersion = isOperatingSystemAtLeast
    }

    public func check(current: AppReleaseVersion, channel: AppUpdateChannel, team: String) async throws -> AppUpdateOffer? {
        var releases: [GitHubAppRelease] = []
        var complete = false
        // Bound public API usage. Refuse a truncated catalog rather than silently
        // choosing by GitHub's creation dates, which do not reflect version order.
        for page in 1...5 {
            try Task.checkCancellation()
            let url = URL(string: "https://api.github.com/repos/\(AppUpdateConstants.repository)/releases?per_page=100&page=\(page)")!
            let data = try await fetch(url, limit: 8 * 1024 * 1024)
            let batch = try JSONDecoder().decode([GitHubAppRelease].self, from: data)
            releases += batch
            if batch.count < 100 {
                complete = true
                break
            }
        }
        guard complete else { throw AppUpdateError.unavailable }
        let candidates = GitHubAppRelease.candidates(releases, newerThan: current, channel: channel)
        for release in candidates {
            try Task.checkCancellation()
            let version = release.releaseVersion!
            let descriptor = release.asset(named: AppUpdateConstants.manifestFileName)!
            let image = release.asset(named: AppUpdateConstants.dmgFileName(for: version.description))!
            guard descriptor.size > 0, descriptor.size <= AppUpdateConstants.maxManifestBytes else {
                throw AppUpdateError.invalidRelease
            }
            let manifestData = try await fetch(descriptor.browserDownloadURL, limit: AppUpdateConstants.maxManifestBytes)
            let manifest = try JSONDecoder().decode(AppUpdateManifest.self, from: manifestData)
            try manifest.validate(version: version, team: team, size: image.size)
            guard let minimum = AppUpdateManifest.systemVersion(manifest.minimumSystemVersion) else {
                throw AppUpdateError.invalidRelease
            }
            if currentOSVersion(minimum) {
                return AppUpdateOffer(manifest: manifest, downloadURL: image.browserDownloadURL)
            }
        }
        if !candidates.isEmpty { throw AppUpdateError.incompatibleSystem }
        return nil
    }

    public func download(
        _ offer: AppUpdateOffer,
        to destination: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let (bytes, response) = try await session.bytes(for: request(offer.downloadURL))
        defer { bytes.task.cancel() }
        try validate(response)
        if response.expectedContentLength > offer.manifest.size {
            throw AppUpdateError.invalidRelease
        }
        guard FileManager.default.createFile(
            atPath: destination.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw AppUpdateError.unavailable
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var count: Int64 = 0
        var lastReported = -1
        for try await byte in bytes {
            count += 1
            guard count <= offer.manifest.size else { throw AppUpdateError.invalidRelease }
            buffer.append(byte)
            if buffer.count == 64 * 1024 {
                try Task.checkCancellation()
                try file.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if let onProgress, offer.manifest.size > 0 {
                    let fraction = Double(count) / Double(offer.manifest.size)
                    let pct = Int((fraction * 100).rounded(.down))
                    if pct != lastReported {
                        lastReported = pct
                        onProgress(min(max(fraction, 0), 1))
                    }
                }
            }
        }
        if !buffer.isEmpty {
            try file.write(contentsOf: buffer)
        }
        guard count == offer.manifest.size else { throw AppUpdateError.checksumMismatch }
        onProgress?(1.0)
    }

    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request(url))
        defer { bytes.task.cancel() }
        try validate(response)
        guard response.expectedContentLength <= limit else { throw AppUpdateError.invalidRelease }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw AppUpdateError.invalidRelease }
            data.append(byte)
        }
        return data
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("EndlessLo-Updater", forHTTPHeaderField: "User-Agent")
        if url.host == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        return request
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse,
              let url = http.url,
              url.scheme == "https",
              ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
                .contains(url.host ?? "") else {
            throw AppUpdateError.unavailable
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw AppUpdateError.rateLimited
        }
        guard http.statusCode == 200 else { throw AppUpdateError.unavailable }
    }
}
