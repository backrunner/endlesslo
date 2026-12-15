import AppKit
import CryptoKit
@testable import EndlessLoUI
import Foundation
import XCTest

private final class UpdateStubProtocol: URLProtocol {
    static var reply: ((URLRequest) throws -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (status, headers, body) = try Self.reply!(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class AppUpdaterTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateStubProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        UpdateStubProtocol.reply = nil
    }

    func testReleaseOrderingAndMalformedVersions() throws {
        let ordered = [
            "0.1.0", "0.1.1-beta.1", "0.1.1-beta.2", "0.1.1-beta.10",
            "0.1.1", "0.2.0-beta.1", "0.2.0", "1.0.0-beta.1", "1.0.0",
        ]
        let versions = try ordered.map { try XCTUnwrap(AppReleaseVersion($0)) }
        XCTAssertEqual(versions.sorted(), versions)
        for (left, right) in zip(versions, versions.dropFirst()) {
            XCTAssertLessThan(left, right)
        }
        XCTAssertEqual(AppReleaseVersion("0.1.1-beta.10")?.description, "0.1.1-beta.10")

        let invalid = [
            "v0.1.0", "0.1", "0.1.0.1", "01.2.3", "0.02.3", "0.1.0-beta.0",
            "0.1.0-beta.01", "0.1.0-beta.-1", "0.1.0-beta.1-extra", "0.1.0-nightly.1",
            "0.1.0+metadata", "0.1.0-rc.1", "0.1.0\n", "0.1.99999999999999999999999999999999",
        ]
        for value in invalid {
            XCTAssertNil(AppReleaseVersion(value), "Should reject malformed version \(value)")
        }
    }

    private func makeRelease(
        _ version: String,
        draft: Bool = false,
        prerelease: Bool? = nil,
        urlPrefix: String = "https://github.com/backrunner/endlesslo",
        manifest: Bool = true
    ) throws -> GitHubAppRelease {
        let tag = "v\(version)"
        let names = ["EndlessLo-\(version)-arm64.dmg"] + (manifest ? ["EndlessLo-update.json"] : [])
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag,
            "draft": draft,
            "prerelease": prerelease ?? version.contains("-"),
            "assets": names.map {
                [
                    "name": $0,
                    "size": 100,
                    "state": "uploaded",
                    "browser_download_url": "\(urlPrefix)/releases/download/\(tag)/\($0)",
                ]
            },
        ])
        return try JSONDecoder().decode(GitHubAppRelease.self, from: data)
    }

    func testUpdateChannelSelectionAndPromotions() throws {
        let releases = try [
            makeRelease("0.2.0-beta.2"),
            makeRelease("0.1.9"),
            makeRelease("0.2.0-beta.10"),
            makeRelease("0.2.0"),
            makeRelease("0.3.0-beta.1"),
        ]
        let current = try XCTUnwrap(AppReleaseVersion("0.2.0-beta.2"))
        XCTAssertEqual(
            GitHubAppRelease.candidates(releases, newerThan: current, channel: .stable).map(\.tagName),
            ["v0.2.0"]
        )
        XCTAssertEqual(
            GitHubAppRelease.candidates(releases, newerThan: current, channel: .beta).map(\.tagName),
            ["v0.3.0-beta.1", "v0.2.0", "v0.2.0-beta.10"]
        )
        let newerBeta = try XCTUnwrap(AppReleaseVersion("0.3.0-beta.1"))
        XCTAssertTrue(GitHubAppRelease.candidates(releases, newerThan: newerBeta, channel: .stable).isEmpty)
    }

    func testRejectedUpdateCandidates() throws {
        let releases = try [
            makeRelease("1.0.0", draft: true),
            makeRelease("1.1.0-beta.1", prerelease: false),
            makeRelease("1.2.0", prerelease: true),
            makeRelease("1.3.0", manifest: false),
            makeRelease("1.4.0", urlPrefix: "https://github.com/another/project"),
        ]
        let current = try XCTUnwrap(AppReleaseVersion("0.1.0"))
        XCTAssertTrue(GitHubAppRelease.candidates(releases, newerThan: current, channel: .beta).isEmpty)
    }

    private func makeManifest(_ changes: [String: Any] = [:]) throws -> AppUpdateManifest {
        var fields: [String: Any] = [
            "schemaVersion": 1,
            "version": "0.2.0-beta.2",
            "channel": "beta",
            "buildNumber": "2.1",
            "bundleIdentifier": "studio.endlesslo.macos",
            "teamIdentifier": "ABCDEFGHIJ",
            "minimumSystemVersion": "14.0",
            "architecture": "arm64",
            "fileName": "EndlessLo-0.2.0-beta.2-arm64.dmg",
            "size": 100,
            "sha256": String(repeating: "a", count: 64),
        ]
        fields.merge(changes) { _, value in value }
        return try JSONDecoder().decode(AppUpdateManifest.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testManifestValidation() throws {
        let version = try XCTUnwrap(AppReleaseVersion("0.2.0-beta.2"))
        try makeManifest().validate(version: version, team: "ABCDEFGHIJ", size: 100)
        let invalidMutations: [[String: Any]] = [
            ["schemaVersion": 2],
            ["version": "0.2.0"],
            ["channel": "stable"],
            ["teamIdentifier": "WRONGTEAM1"],
            ["bundleIdentifier": "com.other.app"],
            ["architecture": "x86_64"],
            ["fileName": "../other.dmg"],
            ["size": 101],
            ["size": 0],
            ["sha256": "bad"],
            ["minimumSystemVersion": "14.0.0.1"],
            ["buildNumber": ""],
        ]
        for change in invalidMutations {
            XCTAssertThrowsError(try makeManifest(change).validate(version: version, team: "ABCDEFGHIJ", size: 100)) { error in
                XCTAssertEqual(error as? AppUpdateError, .invalidRelease)
            }
        }
    }

    func testAppUpdateClientChecksAndDownloadsWithProgress() async throws {
        let payload = Data(repeating: 0x42, count: 128 * 1024 + 17)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifestJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "version": "0.2.0",
            "channel": "stable",
            "buildNumber": "10.1",
            "bundleIdentifier": "studio.endlesslo.macos",
            "teamIdentifier": "ABCDEFGHIJ",
            "minimumSystemVersion": "14.0",
            "architecture": "arm64",
            "fileName": "EndlessLo-0.2.0-arm64.dmg",
            "size": payload.count,
            "sha256": sha,
        ])
        let releasesJSON = try JSONSerialization.data(withJSONObject: [[
            "tag_name": "v0.2.0",
            "draft": false,
            "prerelease": false,
            "assets": [
                [
                    "name": "EndlessLo-update.json",
                    "size": manifestJSON.count,
                    "state": "uploaded",
                    "browser_download_url": "https://github.com/backrunner/endlesslo/releases/download/v0.2.0/EndlessLo-update.json",
                ],
                [
                    "name": "EndlessLo-0.2.0-arm64.dmg",
                    "size": payload.count,
                    "state": "uploaded",
                    "browser_download_url": "https://github.com/backrunner/endlesslo/releases/download/v0.2.0/EndlessLo-0.2.0-arm64.dmg",
                ],
            ],
        ]])

        UpdateStubProtocol.reply = { request in
            let url = try XCTUnwrap(request.url?.absoluteString)
            if url.hasPrefix("https://api.github.com/repos/backrunner/endlesslo/releases") {
                return (200, ["Content-Type": "application/json"], releasesJSON)
            }
            if url.hasSuffix("/EndlessLo-update.json") {
                return (200, ["Content-Type": "application/json"], manifestJSON)
            }
            if url.hasSuffix("/EndlessLo-0.2.0-arm64.dmg") {
                return (200, ["Content-Length": "\(payload.count)"], payload)
            }
            return (404, [:], Data())
        }

        let client = AppUpdateClient(session: session, isOperatingSystemAtLeast: { _ in true })
        let offer = try await client.check(
            current: try XCTUnwrap(AppReleaseVersion("0.1.0")),
            channel: .stable,
            team: "ABCDEFGHIJ"
        )
        let unwrappedOffer = try XCTUnwrap(offer)
        XCTAssertEqual(unwrappedOffer.manifest.version, "0.2.0")
        XCTAssertEqual(unwrappedOffer.releaseURL.absoluteString, "https://github.com/backrunner/endlesslo/releases/tag/v0.2.0")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EndlessLoClientTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func append(_ value: Double) {
                lock.lock()
                values.append(value)
                lock.unlock()
            }
            var snapshot: [Double] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }
        let target = dir.appendingPathComponent("EndlessLo.dmg")
        let recorder = ProgressRecorder()
        try await client.download(unwrappedOffer, to: target) { fraction in
            recorder.append(fraction)
        }
        let fractions = recorder.snapshot
        XCTAssertEqual(try Data(contentsOf: target), payload)
        XCTAssertEqual(fractions.last, 1.0)
        XCTAssertGreaterThanOrEqual(fractions.count, 2)
    }

    func testAppUpdateClientHandlesRateLimitAndIncompatibleOS() async throws {
        UpdateStubProtocol.reply = { _ in (429, [:], Data()) }
        let client = AppUpdateClient(session: session, isOperatingSystemAtLeast: { _ in false })
        do {
            _ = try await client.check(
                current: try XCTUnwrap(AppReleaseVersion("0.1.0")),
                channel: .stable,
                team: "ABCDEFGHIJ"
            )
            XCTFail("Expected rateLimited error")
        } catch let error as AppUpdateError {
            XCTAssertEqual(error, .rateLimited)
        }

        let manifestJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "version": "0.2.0",
            "channel": "stable",
            "buildNumber": "10.1",
            "bundleIdentifier": "studio.endlesslo.macos",
            "teamIdentifier": "ABCDEFGHIJ",
            "minimumSystemVersion": "99.0",
            "architecture": "arm64",
            "fileName": "EndlessLo-0.2.0-arm64.dmg",
            "size": 100,
            "sha256": String(repeating: "a", count: 64),
        ])
        let releasesJSON = try JSONSerialization.data(withJSONObject: [[
            "tag_name": "v0.2.0",
            "draft": false,
            "prerelease": false,
            "assets": [
                [
                    "name": "EndlessLo-update.json",
                    "size": manifestJSON.count,
                    "state": "uploaded",
                    "browser_download_url": "https://github.com/backrunner/endlesslo/releases/download/v0.2.0/EndlessLo-update.json",
                ],
                [
                    "name": "EndlessLo-0.2.0-arm64.dmg",
                    "size": 100,
                    "state": "uploaded",
                    "browser_download_url": "https://github.com/backrunner/endlesslo/releases/download/v0.2.0/EndlessLo-0.2.0-arm64.dmg",
                ],
            ],
        ]])
        UpdateStubProtocol.reply = { request in
            if request.url?.absoluteString.hasSuffix("/EndlessLo-update.json") == true {
                return (200, [:], manifestJSON)
            }
            return (200, [:], releasesJSON)
        }
        do {
            _ = try await client.check(
                current: try XCTUnwrap(AppReleaseVersion("0.1.0")),
                channel: .stable,
                team: "ABCDEFGHIJ"
            )
            XCTFail("Expected incompatibleSystem error")
        } catch let error as AppUpdateError {
            XCTAssertEqual(error, .incompatibleSystem)
        }
    }

    func testChecksumFailureRejectedBeforeMounting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("EndlessLo.dmg")
        try Data("corrupt image".utf8).write(to: image)
        let offer = AppUpdateOffer(
            manifest: try makeManifest(),
            downloadURL: URL(string: "https://github.com/backrunner/endlesslo")!
        )
        XCTAssertThrowsError(try AppUpdatePackage.prepare(image: image, offer: offer, directory: directory, team: "ABCDEFGHIJ")) { error in
            XCTAssertEqual(error as? AppUpdateError, .checksumMismatch)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("mount").path))
    }

    func testUnsignedAppRejected() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        XCTAssertThrowsError(try AppUpdatePackage.verifyApp(app, version: "0.2.0-beta.2", team: "ABCDEFGHIJ")) { error in
            XCTAssertEqual(error as? AppUpdateError, .invalidSignature)
        }
    }

    private func makeBundle(_ directory: URL, name: String, id: String = "studio.endlesslo.macos", version: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": version],
            format: .xml,
            options: 0
        )
        try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data(version.utf8).write(to: url.appendingPathComponent("version"))
        return url
    }

    func testAtomicBundleInstallationUpgradeRollbackAndSafety() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = try makeBundle(root, name: "Source.app", version: "2")
        let destination = root.appendingPathComponent("Applications/EndlessLo.app")
        try AppBundleInstallation.install(source: source, destination: destination, bundleIdentifier: "studio.endlesslo.macos")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("version"), encoding: .utf8), "2")

        try Data("3".utf8).write(to: source.appendingPathComponent("version"))
        try AppBundleInstallation.install(source: source, destination: destination, bundleIdentifier: "studio.endlesslo.macos")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("version"), encoding: .utf8), "3")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path), ["EndlessLo.app"])

        // Failed copy preserves existing installation and cleans up stage.
        XCTAssertThrowsError(
            try AppBundleInstallation.install(source: source, destination: destination, bundleIdentifier: "studio.endlesslo.macos") { _, stage in
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                throw CocoaError(.fileWriteOutOfSpace)
            }
        )
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("version"), encoding: .utf8), "3")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path), ["EndlessLo.app"])

        // Refuses to overwrite an unrelated bundle.
        let foreign = try makeBundle(root, name: "Other.app", id: "org.other.app", version: "1")
        XCTAssertThrowsError(
            try AppBundleInstallation.install(source: source, destination: foreign, bundleIdentifier: "studio.endlesslo.macos")
        ) { error in
            XCTAssertEqual(error as? AppBundleInstallation.InstallationError, .unrelatedDestination)
        }
        XCTAssertEqual(try String(contentsOf: foreign.appendingPathComponent("version"), encoding: .utf8), "1")
    }

    /// Runs only on the disposable CI release runner, using two notarized builds of
    /// this source. Never replaces an existing installation on a developer's Mac.
    @MainActor
    func testNotarizedUpdateInstallation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let fixturePath = env["ENDLESSLO_UPDATE_INSTALL_FIXTURE"] else {
            throw XCTSkip("Set ENDLESSLO_UPDATE_INSTALL_FIXTURE on a disposable release runner.")
        }
        XCTAssertEqual(env["GITHUB_ACTIONS"], "true")
        let fm = FileManager.default
        let fixture = URL(fileURLWithPath: fixturePath)
        let image = URL(fileURLWithPath: try XCTUnwrap(env["ENDLESSLO_UPDATE_INSTALL_DMG"]))
        let manifestURL = URL(fileURLWithPath: try XCTUnwrap(env["ENDLESSLO_UPDATE_INSTALL_MANIFEST"]))
        let manifest = try JSONDecoder().decode(AppUpdateManifest.self, from: Data(contentsOf: manifestURL))
        let version = try XCTUnwrap(AppReleaseVersion(manifest.version))
        try manifest.validate(version: version, team: manifest.teamIdentifier, size: manifest.size)

        let destinations = [
            URL(fileURLWithPath: "/Applications/EndlessLo.app"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/EndlessLo.app"),
        ]
        for destination in destinations {
            XCTAssertFalse(fm.fileExists(atPath: destination.path))
        }
        XCTAssertTrue(NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier).isEmpty)

        let work = fm.temporaryDirectory.appendingPathComponent("endlesslo-install-test-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        defer {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier) {
                if let url = app.bundleURL,
                   destinations.contains(where: { $0.path == url.path }) || url.path.hasPrefix(work.path + "/") {
                    app.forceTerminate()
                }
            }
            for destination in destinations { try? fm.removeItem(at: destination) }
            if !fm.fileExists(atPath: work.appendingPathComponent("mount").path) { try? fm.removeItem(at: work) }
        }

        let copiedImage = work.appendingPathComponent(manifest.fileName)
        try fm.copyItem(at: image, to: copiedImage)
        let offer = AppUpdateOffer(
            manifest: manifest,
            downloadURL: URL(string: AppUpdateConstants.downloadURL(tag: "v\(version)", fileName: manifest.fileName))!
        )
        let staged = try await Task.detached {
            try AppUpdatePackage.prepare(image: copiedImage, offer: offer, directory: work, team: manifest.teamIdentifier)
        }.value

        for destination in destinations {
            try await Task.detached {
                try AppUpdatePackage.verifyApp(fixture, version: "0.0.0-beta.1", team: manifest.teamIdentifier)
                try AppBundleInstallation.install(
                    source: fixture,
                    destination: destination,
                    bundleIdentifier: AppUpdateConstants.bundleIdentifier
                ) {
                    try AppUpdatePackage.run("/usr/bin/ditto", [$0.path, $1.path])
                }
            }.value

            let old = try await NSWorkspace.shared.openApplication(at: destination, configuration: NSWorkspace.OpenConfiguration())
            try await waitUntil { old.isFinishedLaunching && !old.isTerminated }

            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = ["--install-update", "--update-destination", destination.path]
            let installer = try await NSWorkspace.shared.openApplication(at: staged, configuration: config)
            try await waitUntil { old.isTerminated && installer.isTerminated }

            let installed = try XCTUnwrap(
                NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier)
                    .first {
                        $0.bundleURL?.path == destination.path
                            && $0.processIdentifier != old.processIdentifier
                            && !$0.isTerminated
                    }
            )
            try await waitUntil { installed.isFinishedLaunching && !installed.isTerminated }
            try await Task.detached {
                try AppUpdatePackage.verifyApp(
                    destination,
                    version: manifest.version,
                    build: manifest.buildNumber,
                    team: manifest.teamIdentifier
                )
            }.value

            try await Task.sleep(for: .seconds(2))
            XCTAssertFalse(installed.isTerminated)
            installed.terminate()
            try await waitUntil { installed.isTerminated }
            try fm.removeItem(at: destination)
        }
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(90)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(condition(), "Timed out waiting for updater handoff condition")
    }
}
