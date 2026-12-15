import Foundation

/// Stages a complete bundle beside its destination before replacing an existing install.
/// A failed copy or commit leaves the previous version available.
public enum AppBundleInstallation {
    public static func install(
        source: URL,
        destination: URL,
        bundleIdentifier: String,
        copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard identifier(at: source) == bundleIdentifier else { throw InstallationError.invalidSource }
        if fm.fileExists(atPath: destination.path), identifier(at: destination) != bundleIdentifier {
            throw InstallationError.unrelatedDestination
        }
        let stage = parent.appendingPathComponent(".EndlessLo-stage-\(UUID().uuidString).app")
        let backup = parent.appendingPathComponent(".EndlessLo-backup-\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: stage) }
        try copy(source, stage)
        guard identifier(at: stage) == bundleIdentifier else { throw InstallationError.invalidSource }
        let replacing = fm.fileExists(atPath: destination.path)
        if replacing { try fm.moveItem(at: destination, to: backup) }
        do {
            try fm.moveItem(at: stage, to: destination)
        } catch {
            if replacing { try? fm.moveItem(at: backup, to: destination) }
            throw error
        }
        if replacing { try? fm.removeItem(at: backup) }
    }

    private static func identifier(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleIdentifier"] as? String
    }

    public enum InstallationError: LocalizedError, Equatable {
        case invalidSource
        case unrelatedDestination

        public func message(in lang: AppLanguage) -> String {
            switch (self, lang) {
            case (.invalidSource, .zh):
                return "应用程序不完整，无法安装。请重新下载。"
            case (.invalidSource, .en):
                return "The application bundle is incomplete. Please download it again."
            case (.invalidSource, .ja):
                return "アプリケーションバンドルが不完全です。再ダウンロードしてください。"
            case (.invalidSource, .ko):
                return "앱 번들이 완전하지 않습니다. 다시 다운로드하세요."
            case (.unrelatedDestination, .zh):
                return "目标位置存在另一个同名应用，EndlessLo 不会覆盖它。请先在访达中检查。"
            case (.unrelatedDestination, .en):
                return "Another application with the same name exists at the destination. EndlessLo will not overwrite it."
            case (.unrelatedDestination, .ja):
                return "インストール先に別の同名アプリがあるため上書きしません。Finder で確認してください。"
            case (.unrelatedDestination, .ko):
                return "대상 위치에 다른 동명 앱이 있어 덮어쓰지 않습니다. Finder에서 확인하세요."
            }
        }

        public var errorDescription: String? {
            message(in: AppLanguage.detectFromSystem())
        }
    }
}
