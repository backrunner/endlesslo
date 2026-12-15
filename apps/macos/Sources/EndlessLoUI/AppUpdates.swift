import Foundation

public enum AppUpdateConstants {
    public static let bundleIdentifier = "studio.endlesslo.macos"
    public static let appName = "EndlessLo"
    public static let appBundleName = "EndlessLo.app"
    public static let releaseVersionInfoKey = "EndlessLoReleaseVersion"
    public static let manifestFileName = "EndlessLo-update.json"
    public static let repository = "backrunner/endlesslo"
    public static let architecture = "arm64"
    public static let maxManifestBytes = 64 * 1024
    public static let maxInstallerBytes: Int64 = 1024 * 1024 * 1024

    public static func dmgFileName(for version: String) -> String {
        "\(appName)-\(version)-\(architecture).dmg"
    }

    public static func downloadURL(tag: String, fileName: String) -> String {
        "https://github.com/\(repository)/releases/download/\(tag)/\(fileName)"
    }
}

/// Public release ordering is independent of CI run/build numbers.
public struct AppReleaseVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let beta: Int?

    public init?(_ value: String) {
        let parts = value.components(separatedBy: "-beta.")
        guard parts.count <= 2 else { return nil }
        let core = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        func number(_ text: String) -> Int? {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
                  text == "0" || !text.hasPrefix("0") else { return nil }
            return Int(text)
        }
        guard core.count == 3,
              let major = number(String(core[0])),
              let minor = number(String(core[1])),
              let patch = number(String(core[2])) else { return nil }
        var beta: Int?
        if parts.count == 2 {
            guard let value = number(parts[1]), value > 0 else { return nil }
            beta = value
        }
        self.major = major
        self.minor = minor
        self.patch = patch
        self.beta = beta
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (beta.map { "-beta.\($0)" } ?? "")
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.beta, rhs.beta) {
        case let (a?, b?): return a < b
        case (_?, nil): return true
        default: return false
        }
    }
}

public enum AppUpdateChannel: String, CaseIterable, Codable, Sendable {
    case stable
    case beta

    public func accepts(_ version: AppReleaseVersion) -> Bool {
        self == .beta || version.beta == nil
    }
}

public struct AppUpdateManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let version: String
    public let channel: AppUpdateChannel
    public let buildNumber: String
    public let bundleIdentifier: String
    public let teamIdentifier: String
    public let minimumSystemVersion: String
    public let architecture: String
    public let fileName: String
    public let size: Int64
    public let sha256: String

    public func validate(version expected: AppReleaseVersion, team: String, size expectedSize: Int64) throws {
        guard schemaVersion == 1,
              version == expected.description,
              channel == (expected.beta == nil ? .stable : .beta),
              bundleIdentifier == AppUpdateConstants.bundleIdentifier,
              teamIdentifier == team,
              architecture == AppUpdateConstants.architecture,
              fileName == AppUpdateConstants.dmgFileName(for: version),
              size == expectedSize,
              size > 0,
              size <= AppUpdateConstants.maxInstallerBytes,
              sha256.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !buildNumber.isEmpty,
              Self.systemVersion(minimumSystemVersion) != nil else {
            throw AppUpdateError.invalidRelease
        }
    }

    public static func systemVersion(_ value: String) -> OperatingSystemVersion? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return nil
        }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        return OperatingSystemVersion(
            majorVersion: numbers[0],
            minorVersion: numbers.count > 1 ? numbers[1] : 0,
            patchVersion: numbers.count > 2 ? numbers[2] : 0
        )
    }
}

public struct GitHubAppRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let name: String
        public let size: Int64
        public let state: String
        public let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name, size, state
            case browserDownloadURL = "browser_download_url"
        }
    }

    public let tagName: String
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case draft, prerelease, assets
        case tagName = "tag_name"
    }

    public var releaseVersion: AppReleaseVersion? {
        guard tagName.hasPrefix("v"),
              let version = AppReleaseVersion(String(tagName.dropFirst())),
              prerelease == (version.beta != nil),
              !draft else { return nil }
        return version
    }

    public func asset(named name: String) -> Asset? {
        let matches = assets.filter { $0.name == name && $0.state == "uploaded" }
        guard matches.count == 1,
              let asset = matches.first,
              asset.browserDownloadURL.absoluteString == AppUpdateConstants.downloadURL(tag: tagName, fileName: name) else {
            return nil
        }
        return asset
    }

    public static func candidates(_ releases: [Self], newerThan current: AppReleaseVersion, channel: AppUpdateChannel) -> [Self] {
        releases.filter {
            guard let version = $0.releaseVersion else { return false }
            return version > current
                && channel.accepts(version)
                && $0.asset(named: AppUpdateConstants.manifestFileName) != nil
                && $0.asset(named: AppUpdateConstants.dmgFileName(for: version.description)) != nil
        }.sorted { $0.releaseVersion! > $1.releaseVersion! }
    }
}

public struct AppUpdateOffer: Equatable, Sendable {
    public let manifest: AppUpdateManifest
    public let downloadURL: URL

    public init(manifest: AppUpdateManifest, downloadURL: URL) {
        self.manifest = manifest
        self.downloadURL = downloadURL
    }

    public var version: AppReleaseVersion { AppReleaseVersion(manifest.version)! }
    public var releaseURL: URL {
        URL(string: "https://github.com/\(AppUpdateConstants.repository)/releases/tag/v\(manifest.version)")!
    }
}

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case invalidRelease
    case unavailable
    case rateLimited
    case incompatibleSystem
    case invalidSignature
    case checksumMismatch
    case notInstalled
    case installationFailed

    public func message(in lang: AppLanguage) -> String {
        func localized(_ zh: String, _ en: String, _ ja: String, _ ko: String) -> String {
            switch lang {
            case .zh: return zh
            case .en: return en
            case .ja: return ja
            case .ko: return ko
            }
        }
        switch self {
        case .invalidRelease:
            return localized(
                "更新信息不完整或不匹配",
                "Release metadata is incomplete or invalid",
                "更新情報が不完全または無効です",
                "업데이트 정보가 불완전하거나 올바르지 않습니다"
            )
        case .unavailable:
            return localized(
                "暂时无法检查更新",
                "Unable to reach update server",
                "更新サーバーに接続できません",
                "업데이트 서버에 연결할 수 없습니다"
            )
        case .rateLimited:
            return localized(
                "请求受限，请稍后重试",
                "Rate limited, please try again later",
                "一時的に制限されています",
                "요청이 제한되었습니다. 잠시 후 다시 시도하세요"
            )
        case .incompatibleSystem:
            return localized(
                "新版本需要更新的 macOS",
                "New version requires a newer macOS",
                "新しい macOS が必要です",
                "새 버전은 더 최신 macOS가 필요합니다"
            )
        case .invalidSignature:
            return localized(
                "签名或公证校验失败",
                "Signature or notarization check failed",
                "署名または公証の検証に失敗しました",
                "서명 또는 공증 확인에 실패했습니다"
            )
        case .checksumMismatch:
            return localized(
                "更新包校验失败，请重试",
                "Download checksum mismatch",
                "ダウンロードの検証に失敗しました",
                "다운로드 무결성 확인에 실패했습니다"
            )
        case .notInstalled:
            return localized(
                "请先安装到应用程序文件夹",
                "Install EndlessLo in Applications first",
                "先にアプリケーションへインストールしてください",
                "먼저 응용 프로그램 폴더에 설치하세요"
            )
        case .installationFailed:
            return localized(
                "更新未完成，请重试或手动安装",
                "Update failed. Retry or install manually.",
                "更新を完了できませんでした",
                "업데이트를 완료하지 못했습니다"
            )
        }
    }

    public var errorDescription: String? {
        message(in: AppLanguage.detectFromSystem())
    }
}
