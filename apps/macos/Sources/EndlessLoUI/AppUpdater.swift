import AppKit
import Combine
import Foundation

@MainActor
public final class AppUpdater: ObservableObject {
    static let channelDefaultsKey = "endlesslo.update.channel"
    static let autoDownloadDefaultsKey = "endlesslo.update.autoDownload"
    static let preparedUpdateDefaultsKey = "endlesslo.update.prepared"
    private static let lastCheckKeyPrefix = "endlesslo.update.lastCheck."

    private struct PreparedUpdate: Codable {
        let directory: UUID
        let manifest: AppUpdateManifest
    }

    public enum State: Equatable {
        case idle
        case checking
        case current
        case available(String)
        case downloading(String, Double)
        case ready(String)
        case installing
        case failed(AppUpdateError)
        case recentlyChecked

        public var busy: Bool {
            switch self {
            case .checking, .downloading, .installing: return true
            default: return false
            }
        }
    }

    private let defaults: UserDefaults
    private let client: AppUpdateClient
    private let team: String?
    private let enabled: Bool
    private var operation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var generation = UUID()
    private var offer: AppUpdateOffer?
    private var stagedApp: URL?
    private var lastAttempt: Date?

    @Published public private(set) var state: State = .idle
    @Published public private(set) var channel: AppUpdateChannel
    @Published public private(set) var automaticallyDownloads: Bool
    public let currentVersion: String

    public init(
        preview: Bool = false,
        defaults: UserDefaults = .standard,
        client: AppUpdateClient = AppUpdateClient(),
        bundle: Bundle = .main
    ) {
        self.defaults = defaults
        self.client = client
        let isAppBundle = bundle.bundleIdentifier == AppUpdateConstants.bundleIdentifier
        let version: String
        if let releaseVersion = bundle.object(forInfoDictionaryKey: AppUpdateConstants.releaseVersionInfoKey) as? String {
            version = releaseVersion
        } else if isAppBundle,
                  let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            version = shortVersion
        } else {
            version = "0.1.0"
        }
        self.currentVersion = version
        let resolvedChannel = defaults.string(forKey: Self.channelDefaultsKey).flatMap(AppUpdateChannel.init(rawValue:))
            ?? (AppReleaseVersion(version)?.beta == nil ? .stable : .beta)
        self.channel = resolvedChannel
        self.automaticallyDownloads = defaults.object(forKey: Self.autoDownloadDefaultsKey) as? Bool ?? true
        let installed = !preview && AppInstaller.isInstalled(bundle.bundleURL)
        self.enabled = installed
        let detectedTeam = preview ? nil : AppUpdatePackage.teamIdentifier(at: bundle.bundleURL)
        self.team = detectedTeam

        if installed && detectedTeam != nil {
            // Persist the first install's channel so a beta-to-stable promotion
            // does not silently unsubscribe the user from future betas.
            defaults.set(resolvedChannel.rawValue, forKey: Self.channelDefaultsKey)
            restorePreparedUpdate()
            let retainedDirectory = stagedApp?.deletingLastPathComponent()
            Task.detached { Self.pruneCache(retaining: retainedDirectory) }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                while !Task.isCancelled {
                    self?.check(manual: false)
                    do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                }
            }
        }
    }

    public var canCheck: Bool { enabled && team != nil && !state.busy }
    public var isAvailableInCurrentBuild: Bool { enabled && team != nil }
    public var releaseURL: URL? { offer?.releaseURL }

    public var readyVersion: String? {
        if case .ready(let version) = state { return version }
        return nil
    }

    public var availableVersion: String? {
        if case .available(let version) = state { return version }
        return nil
    }

    public func setChannel(_ value: AppUpdateChannel) {
        guard channel != value, state != .installing else { return }
        generation = UUID()
        operation?.cancel()
        operation = nil
        discardPreparedUpdate()
        offer = nil
        channel = value
        defaults.set(value.rawValue, forKey: Self.channelDefaultsKey)
        state = .idle
        lastAttempt = nil
        if canCheck {
            check(manual: true)
        }
    }

    public func setAutomaticallyDownloads(_ value: Bool) {
        automaticallyDownloads = value
        defaults.set(value, forKey: Self.autoDownloadDefaultsKey)
    }

    public func check(manual: Bool = true) {
        guard canCheck, let current = AppReleaseVersion(currentVersion), let team else { return }
        // Keep a prepared update until installation or a channel change.
        if case .ready = state { return }
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 {
            if manual { state = .recentlyChecked }
            return
        }
        if !manual,
           let last = defaults.object(forKey: "\(Self.lastCheckKeyPrefix)\(channel.rawValue)") as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 {
            return
        }
        lastAttempt = .now
        let token = generation
        let selectedChannel = channel
        state = .checking
        operation = Task { [weak self, client] in
            do {
                let result = try await client.check(current: current, channel: selectedChannel, team: team)
                try Task.checkCancellation()
                guard let self, token == self.generation else { return }
                self.defaults.set(Date(), forKey: "\(Self.lastCheckKeyPrefix)\(selectedChannel.rawValue)")
                self.offer = result
                if let result {
                    self.state = .available(result.manifest.version)
                    if self.automaticallyDownloads { self.download() }
                } else {
                    self.state = .current
                }
            } catch is CancellationError {
            } catch let updateError as AppUpdateError {
                guard let self, token == self.generation else { return }
                self.state = .failed(updateError)
            } catch {
                guard let self, token == self.generation else { return }
                self.state = .failed(.unavailable)
            }
        }
    }

    public func download() {
        guard !state.busy, let offer, let team else { return }
        let token = generation
        let version = offer.manifest.version
        state = .downloading(version, 0)
        operation = Task { [weak self, client] in
            var directory: URL?
            do {
                let root = Self.updatesCacheRoot()
                let work = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: work,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                directory = work
                let image = work.appendingPathComponent(offer.manifest.fileName)
                try await client.download(offer, to: image) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self, token == self.generation else { return }
                        if case .downloading(let v, _) = self.state {
                            self.state = .downloading(v, fraction)
                        }
                    }
                }
                let task = Task.detached {
                    try AppUpdatePackage.prepare(image: image, offer: offer, directory: work, team: team)
                }
                let app = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                try Task.checkCancellation()
                guard let self, token == self.generation else { throw CancellationError() }
                self.stagedApp = app
                if let name = UUID(uuidString: work.lastPathComponent),
                   let data = try? JSONEncoder().encode(PreparedUpdate(directory: name, manifest: offer.manifest)) {
                    self.defaults.set(data, forKey: Self.preparedUpdateDefaultsKey)
                }
                self.state = .ready(version)
            } catch {
                // A failed detach may leave a volume here. Never recurse through it.
                if let directory, !FileManager.default.fileExists(atPath: directory.appendingPathComponent("mount").path) {
                    try? FileManager.default.removeItem(at: directory)
                }
                guard let self, token == self.generation, !(error is CancellationError) else { return }
                let mapped = (error as? AppUpdateError) ?? .unavailable
                self.state = .failed(mapped)
            }
        }
    }

    public func install(reopenStandaloneWindow: Bool = false) async {
        guard case .ready = state,
              let stagedApp,
              let offer,
              let team,
              channel.accepts(offer.version) else { return }
        state = .installing
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        var args = ["--install-update", "--update-destination", Bundle.main.bundleURL.path]
        if reopenStandaloneWindow {
            args.append("--reopen-window")
        }
        configuration.arguments = args
        do {
            // Cached code must be revalidated immediately before it is launched.
            try await Task.detached {
                try AppUpdatePackage.verifyApp(
                    stagedApp,
                    version: offer.manifest.version,
                    build: offer.manifest.buildNumber,
                    team: team
                )
            }.value
            let installer = try await NSWorkspace.shared.openApplication(at: stagedApp, configuration: configuration)
            while !installer.isTerminated {
                try await Task.sleep(for: .seconds(1))
            }
            // Success terminates this old process. If it is still running, the
            // installer was cancelled or failed and checking can be retried.
            state = .failed(.installationFailed)
        } catch let updateError as AppUpdateError {
            state = .failed(updateError)
        } catch {
            state = .failed(.installationFailed)
        }
    }

    public func shutdown() {
        timer?.cancel()
        operation?.cancel()
    }

    #if DEBUG
    func previewState(_ previewState: State, channel: AppUpdateChannel = .stable) {
        self.channel = channel
        self.state = previewState
    }
    #endif

    private func discardPreparedUpdate() {
        defaults.removeObject(forKey: Self.preparedUpdateDefaultsKey)
        if let stagedApp {
            Self.removeCacheDirectory(stagedApp.deletingLastPathComponent())
        }
        stagedApp = nil
    }

    nonisolated private static func updatesCacheRoot() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(AppUpdateConstants.bundleIdentifier)/updates", isDirectory: true)
    }

    nonisolated private static func removeCacheDirectory(_ directory: URL) {
        guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("mount").path) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    nonisolated private static func pruneCache(retaining retained: URL?) {
        let root = updatesCacheRoot()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys)
        ) else { return }
        for entry in entries {
            guard entry != retained,
                  UUID(uuidString: entry.lastPathComponent) != nil,
                  let values = try? entry.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  Date().timeIntervalSince(modified) > 7 * 24 * 3600 else { continue }
            removeCacheDirectory(entry)
        }
    }

    private func restorePreparedUpdate() {
        guard let data = defaults.data(forKey: Self.preparedUpdateDefaultsKey),
              let cached = try? JSONDecoder().decode(PreparedUpdate.self, from: data),
              let version = AppReleaseVersion(cached.manifest.version),
              let current = AppReleaseVersion(currentVersion),
              version > current,
              channel.accepts(version),
              let team,
              (try? cached.manifest.validate(version: version, team: team, size: cached.manifest.size)) != nil else {
            defaults.removeObject(forKey: Self.preparedUpdateDefaultsKey)
            return
        }
        let app = Self.updatesCacheRoot()
            .appendingPathComponent("\(cached.directory.uuidString)/\(AppUpdateConstants.appBundleName)")
        guard FileManager.default.fileExists(atPath: app.path) else {
            defaults.removeObject(forKey: Self.preparedUpdateDefaultsKey)
            return
        }
        let downloadURL = URL(
            string: AppUpdateConstants.downloadURL(tag: "v\(version)", fileName: cached.manifest.fileName)
        )!
        offer = AppUpdateOffer(manifest: cached.manifest, downloadURL: downloadURL)
        stagedApp = app
        state = .ready(version.description)
    }
}
