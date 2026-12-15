import AppKit
import Foundation

@MainActor
public enum AppInstaller {
    private static func currentLanguage() -> AppLanguage {
        if let raw = UserDefaults.standard.string(forKey: "endlesslo.ui.language"),
           let pref = LanguagePreference(rawValue: raw) {
            return pref.resolved()
        }
        return AppLanguage.detectFromSystem()
    }

    private static func localized(_ lang: AppLanguage, _ zh: String, _ en: String, _ ja: String, _ ko: String) -> String {
        switch lang {
        case .zh: return zh
        case .en: return en
        case .ja: return ja
        case .ko: return ko
        }
    }

    public static func buildInfoJSON(bundle: Bundle = .main) -> String {
        let releaseVersion = bundle.object(forInfoDictionaryKey: AppUpdateConstants.releaseVersionInfoKey) as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0"
        let buildNumber = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let bundleIdentifier = bundle.bundleIdentifier ?? AppUpdateConstants.bundleIdentifier
        let payload: [String: String] = [
            "version": releaseVersion,
            "buildNumber": buildNumber,
            "bundleIdentifier": bundleIdentifier,
            "architecture": AppUpdateConstants.architecture,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// A verified copy of the new app performs the replacement after the old
    /// process exits. It runs from a cache directory, never from a mounted DMG.
    public static func installPreparedUpdate() async {
        let lang = currentLanguage()
        var destination: URL?
        var stoppedOldApp = false
        let reopenWindow = CommandLine.arguments.contains("--reopen-window")
        do {
            guard let index = CommandLine.arguments.firstIndex(of: "--update-destination"),
                  CommandLine.arguments.count > index + 1 else {
                throw AppUpdateError.notInstalled
            }
            let target = URL(fileURLWithPath: CommandLine.arguments[index + 1]).standardizedFileURL
            let source = Bundle.main.bundleURL
            guard isInstalled(target),
                  target.lastPathComponent == AppUpdateConstants.appBundleName,
                  target == target.resolvingSymlinksInPath(),
                  source != target,
                  let old = Bundle(url: target),
                  old.bundleIdentifier == AppUpdateConstants.bundleIdentifier,
                  let oldText = old.object(forInfoDictionaryKey: AppUpdateConstants.releaseVersionInfoKey) as? String,
                  let current = AppReleaseVersion(oldText),
                  let newText = Bundle.main.object(forInfoDictionaryKey: AppUpdateConstants.releaseVersionInfoKey) as? String,
                  let newer = AppReleaseVersion(newText),
                  newer > current,
                  let team = AppUpdatePackage.teamIdentifier(at: target) else {
                throw AppUpdateError.invalidRelease
            }
            destination = target
            let selected = UserDefaults.standard.string(forKey: AppUpdater.channelDefaultsKey)
                .flatMap(AppUpdateChannel.init(rawValue:))
                ?? (current.beta == nil ? .stable : .beta)
            guard selected.accepts(newer) else { throw AppUpdateError.invalidRelease }

            try await Task.detached {
                try AppUpdatePackage.verifyApp(target, version: oldText, team: team)
                try AppUpdatePackage.verifyApp(source, version: newText, team: team)
            }.value

            let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier)
                .filter {
                    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                        && $0.bundleURL?.resolvingSymlinksInPath() == target
                }
            for app in running { app.terminate() }
            for _ in 0..<100 {
                if running.allSatisfy(\.isTerminated) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard running.allSatisfy(\.isTerminated) else { throw AppUpdateError.installationFailed }
            stoppedOldApp = true

            try await Task.detached {
                try AppBundleInstallation.install(
                    source: source,
                    destination: target,
                    bundleIdentifier: AppUpdateConstants.bundleIdentifier
                ) { source, stage in
                    try AppUpdatePackage.run("/usr/bin/ditto", [source.path, stage.path])
                    try AppUpdatePackage.verifyApp(stage, version: newText, team: team)
                }
            }.value

            UserDefaults.standard.removeObject(forKey: AppUpdater.preparedUpdateDefaultsKey)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = reopenWindow ? ["--window"] : ["--installed"]
            _ = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        } catch {
            if stoppedOldApp, let destination {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                if reopenWindow { configuration.arguments = ["--window"] }
                _ = try? await NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
            }
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = localized(
                lang,
                "EndlessLo 更新未完成",
                "EndlessLo Update Incomplete",
                "EndlessLo のアップデートを完了できませんでした",
                "EndlessLo 업데이트를 완료하지 못했습니다"
            )
            if let updateError = error as? AppUpdateError {
                alert.informativeText = updateError.message(in: lang)
            } else if let installError = error as? AppBundleInstallation.InstallationError {
                alert.informativeText = installError.message(in: lang)
            } else {
                alert.informativeText = error.localizedDescription
            }
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    public static func isInstalled(_ url: URL) -> Bool {
        let parent = url.resolvingSymlinksInPath().deletingLastPathComponent()
        return parent.path == "/Applications"
            || parent == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }

    /// Resolve the actual disk image mount, including App Translocation's original volume.
    public static func isRunningFromDiskImage(_ bundle: URL) -> Bool {
        if bundle.path.contains("/AppTranslocation/") { return true }
        guard bundle.path.hasPrefix("/Volumes/") else { return false }
        guard let data = try? run("/usr/bin/hdiutil", ["info", "-plist"]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else {
            return false
        }
        return images.contains { image in
            (image["system-entities"] as? [[String: Any]] ?? []).contains { entity in
                guard let mount = entity["mount-point"] as? String else { return false }
                return bundle.path.hasPrefix(mount + "/")
            }
        }
    }

    public static func installFromDiskImage() async {
        let lang = currentLanguage()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let fm = FileManager.default
        let directory = fm.isWritableFile(atPath: "/Applications")
            ? URL(fileURLWithPath: "/Applications")
            : fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let destination = directory.appendingPathComponent(AppUpdateConstants.appBundleName)
        if fm.fileExists(atPath: destination.path) {
            let alert = NSAlert()
            alert.messageText = localized(
                lang,
                "更新 EndlessLo？",
                "Update EndlessLo?",
                "EndlessLo をアップデートしますか？",
                "EndlessLo를 업데이트할까요?"
            )
            alert.informativeText = localized(
                lang,
                "将替换应用程序中的现有版本，你的收藏曲库和模型设置都会保留。",
                "This replaces the existing app in Applications. Your favorites, models, and preferences are kept.",
                "アプリケーション内の既存バージョンを置き換えます。お気に入り、モデル、設定は保持されます。",
                "응용 프로그램 폴더의 기존 버전을 교체합니다. 즐겨찾기, 모델 및 설정은 유지됩니다."
            )
            alert.addButton(withTitle: localized(lang, "更新并打开", "Update & Open", "更新して開く", "업데이트 후 열기"))
            alert.addButton(withTitle: localized(lang, "取消", "Cancel", "キャンセル", "취소"))
            guard alert.runModal() == .alertFirstButtonReturn else {
                NSApp.terminate(nil)
                return
            }
        }
        do {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier)
                .filter {
                    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                        && $0.bundleURL?.resolvingSymlinksInPath() == destination.resolvingSymlinksInPath()
                }
            for app in running { app.terminate() }
            for _ in 0..<50 {
                if running.allSatisfy(\.isTerminated) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard running.allSatisfy(\.isTerminated) else {
                throw NSError(
                    domain: AppUpdateConstants.bundleIdentifier,
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: localized(
                            lang,
                            "请先退出正在运行的 EndlessLo，再重新安装。",
                            "Quit the running EndlessLo app before installing.",
                            "実行中の EndlessLo を終了してから再インストールしてください。",
                            "실행 중인 EndlessLo를 종료한 뒤 다시 설치하세요."
                        ),
                    ]
                )
            }
            let source = Bundle.main.bundleURL
            let progress = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 112),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            progress.isReleasedWhenClosed = false
            progress.title = localized(lang, "安装 EndlessLo", "Installing EndlessLo", "EndlessLo をインストール", "EndlessLo 설치")
            let label = NSTextField(labelWithString: localized(
                lang,
                "正在安装到应用程序…",
                "Installing to Applications…",
                "アプリケーションにインストール中…",
                "응용 프로그램 폴더에 설치 중…"
            ))
            label.frame = NSRect(x: 28, y: 44, width: 284, height: 22)
            progress.contentView?.addSubview(label)
            progress.center()
            progress.makeKeyAndOrderFront(nil)
            defer { progress.close() }

            try await Task.detached {
                try AppBundleInstallation.install(
                    source: source,
                    destination: destination,
                    bundleIdentifier: AppUpdateConstants.bundleIdentifier
                ) { source, stage in
                    _ = try Self.run("/usr/bin/ditto", [source.path, stage.path])
                    _ = try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", stage.path])
                }
            }.value

            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = ["--installed"]
            _ = try await NSWorkspace.shared.openApplication(at: destination, configuration: config)
            NSApp.terminate(nil)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = localized(
                lang,
                "EndlessLo 安装未完成",
                "EndlessLo Installation Failed",
                "EndlessLo をインストールできませんでした",
                "EndlessLo 설치 실패"
            )
            if let installError = error as? AppBundleInstallation.InstallationError {
                alert.informativeText = installError.message(in: lang)
            } else {
                alert.informativeText = error.localizedDescription
            }
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    nonisolated private static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw NSError(
                domain: "\(AppUpdateConstants.bundleIdentifier).install",
                code: Int(task.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: "Failed to copy or verify EndlessLo.app. Check Applications folder permissions and re-download the DMG.",
                ]
            )
        }
        return data
    }
}
