import AppKit
import EndlessLoUI
import Foundation

@MainActor
final class EndlessLoAppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: RadioViewModel?
    private var controller: WindowAndTrayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        let openStandalone = args.contains("--window") || args.contains("--standalone")
        let smokeCheck = args.contains("--smoke-check")

        NSApp.setActivationPolicy(openStandalone ? .regular : .accessory)

        let dataDir = ProcessInfo.processInfo.environment["ENDLESSLO_DATA_DIR"]
        let modelsDir = ProcessInfo.processInfo.environment["ENDLESSLO_MODELS_DIR"]

        let vm = RadioViewModel(dataDirectory: dataDir, modelsDirectory: modelsDir)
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
        let app = NSApplication.shared
        let delegate = MainActor.assumeIsolated {
            EndlessLoAppDelegate()
        }
        app.delegate = delegate
        app.run()
    }
}
