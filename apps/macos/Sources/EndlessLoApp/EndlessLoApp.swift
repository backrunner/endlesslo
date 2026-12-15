import AppKit
import EndlessLoUI
import Foundation

@MainActor
final class EndlessLoAppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: RadioViewModel?
    private var controller: WindowAndTrayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        let smokeCheck = args.contains("--smoke-check")

        if args.contains("--install-update") {
            Task { await AppInstaller.installPreparedUpdate() }
            return
        }

        if !smokeCheck && (AppInstaller.isRunningFromDiskImage(Bundle.main.bundleURL) || args.contains("--install")) {
            Task { await AppInstaller.installFromDiskImage() }
            return
        }

        if !smokeCheck {
            let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: AppUpdateConstants.bundleIdentifier)
                .first {
                    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                        && $0.bundleURL?.resolvingSymlinksInPath() == bundleURL
                }
            if let existing {
                existing.activate()
                NSApp.terminate(nil)
                return
            }
        }

        let openStandalone = args.contains("--window")
            || args.contains("--standalone")
            || args.contains("--reopen-window")

        NSApp.setActivationPolicy(openStandalone ? .regular : .accessory)

        let dataDir = ProcessInfo.processInfo.environment["ENDLESSLO_DATA_DIR"]
        let modelsDir = ProcessInfo.processInfo.environment["ENDLESSLO_MODELS_DIR"]

        let vm = RadioViewModel(
            dataDirectory: dataDir,
            modelsDirectory: modelsDir,
            enableUpdater: !smokeCheck
        )
        let ctrl = WindowAndTrayController(
            viewModel: vm,
            startInStandaloneWindow: openStandalone
        )
        self.viewModel = vm
        self.controller = ctrl

        if smokeCheck {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.controller?.teardown()
                exit(0)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            controller?.openStandaloneWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.teardown()
    }
}

@main
enum EndlessLoMain {
    static func main() {
        if CommandLine.arguments.contains("--build-info") {
            MainActor.assumeIsolated {
                print(AppInstaller.buildInfoJSON())
            }
            return
        }
        let app = NSApplication.shared
        let delegate = MainActor.assumeIsolated {
            EndlessLoAppDelegate()
        }
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
