import AppKit
@testable import EndlessLoUI
import SwiftUI
import XCTest

final class PlayerInteractionTests: XCTestCase {
    @MainActor
    func testArrowShortcutsKeepIntentionalModifiers() {
        let flags: NSEvent.ModifierFlags = [.function, .numericPad, .capsLock]
        XCTAssertEqual(WindowAndTrayController.shortcutModifiers(flags.union(.command), keyCode: 124), .command)
        XCTAssertEqual(WindowAndTrayController.shortcutModifiers(flags.union(.shift), keyCode: 123), .shift)
        XCTAssertTrue(WindowAndTrayController.shortcutModifiers(flags, keyCode: 125).isEmpty)
        XCTAssertEqual(WindowAndTrayController.shortcutModifiers(.function, keyCode: 49), .function)
    }

    @MainActor
    func testDraggingBackgroundLeavesProgressAndVolumeAvailable() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = RadioViewModel(dataDirectory: dir.path, modelsDirectory: "__disable_mlx__")
        defer { vm.shutdown() }
        vm.updateVolume(0)
        for surface in [RadioViewModel.PresentationSurface.trayPopover, .standaloneWindow] {
            let size = surface == .trayPopover
                ? WindowAndTrayController.trayPanelSize : WindowAndTrayController.standaloneWindowSize
            let rect = NSRect(origin: .zero, size: size)
            let window: NSWindow = surface == .trayPopover
                ? BorderlessTrayPanel(contentRect: rect) : BorderlessStandaloneWindow(contentRect: rect)
            XCTAssertTrue(window.isMovable)
            XCTAssertFalse(window.isMovableByWindowBackground)
            vm.applyPreviewShowcaseState(keyscale: "", bpm: 85, position: 20, duration: 100,
                                         mode: .playingCached, liked: false, rediscovery: false, status: "")
            let player = PlayerSurfaceView(viewModel: vm, surfaceMode: surface, revealControls: true,
                                           onSwitchMode: {}, onTogglePin: {}, onCloseSurface: {}, onQuitApp: {})
            let host = NSHostingView(rootView: player)
            host.frame = rect
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let margin = SurfaceMetrics.make(surface).margin
            let parent = try XCTUnwrap(host.superview)
            func hit(_ x: CGFloat, _ y: CGFloat) throws -> NSView {
                try XCTUnwrap(host.hitTest(parent.convert(NSPoint(x: x, y: y), from: nil)))
            }
            let center = try hit(rect.midX, rect.midY)
            XCTAssertTrue(center is WindowDragRegion.DragView, "\(surface) center \(center)")
            let transportY = margin - 6 + SurfaceMetrics.transportHeight / 2
            let line = try hit(rect.midX, margin + SurfaceMetrics.transportHeight + SurfaceMetrics.transportGap - 4.5)
            XCTAssertFalse(line is WindowDragRegion.DragView, "\(surface) progress \(line)")
            let volume = try hit(rect.maxX - margin - 20, transportY)
            XCTAssertFalse(volume is WindowDragRegion.DragView, "\(surface) volume \(volume)")
            window.contentView = nil
        }
    }

    @MainActor
    func testTrayRestoresMovedPanelWhileThatDisplayIsAvailable() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = RadioViewModel(dataDirectory: dir.path, modelsDirectory: "__disable_mlx__")
        vm.updateVolume(0)
        let controller = WindowAndTrayController(viewModel: vm)
        defer { controller.teardown() }
        controller.showTrayPanel()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? BorderlessTrayPanel }
            .first { $0.delegate === controller })
        let anchor = panel.frame.origin
        let placed = NSPoint(x: screen.visibleFrame.minX + 30, y: screen.visibleFrame.minY + 40)
        panel.setFrameOrigin(placed)
        XCTAssertNotEqual(panel.frame.origin, anchor)
        controller.hideTrayPanel()
        panel.setFrameOrigin(anchor)
        controller.showTrayPanel()
        XCTAssertEqual(panel.frame.origin, placed)
    }
}
