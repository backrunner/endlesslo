import AppKit
import SwiftUI

/// Borderless, transparent, key-capable floating panel anchored beneath the macOS menu bar tray icon.
final class BorderlessTrayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        isMovable = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
    }
}

/// Borderless standalone desktop window (`独立窗口`): no title bar, no traffic lights, no frame.
/// The fluid surface itself is the window; it is dragged by any bare area and remembers where it was left.
final class BorderlessStandaloneWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        // Explicit `WindowDragRegion` calls `window.performDrag(with:)` so SwiftUI sliders never drag the window!
        isMovable = true
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }
}

@MainActor
public final class WindowAndTrayController: NSObject, NSWindowDelegate {
    private let viewModel: RadioViewModel
    private var statusItem: NSStatusItem?
    private var trayPanel: BorderlessTrayPanel?
    private var movedTrayOrigin: NSPoint?
    private var standaloneWindow: BorderlessStandaloneWindow?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    /// Both surfaces are small squares: the content needs about half the height, and the
    /// other half is left to the fluid.
    public static let trayPanelSize = NSSize(width: 300, height: 300)
    public static let standaloneWindowSize = NSSize(width: 320, height: 320)

    private static let standaloneOriginKey = "endlesslo.ui.windowOrigin"

    public init(viewModel: RadioViewModel, startInStandaloneWindow: Bool = false) {
        self.viewModel = viewModel
        super.init()
        setupStatusItem()
        setupKeyboardShortcuts()

        if startInStandaloneWindow {
            openStandaloneWindow()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.showTrayPanel()
            }
        }
    }

    public func teardown() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let keyMon = localKeyMonitor {
            NSEvent.removeMonitor(keyMon)
            localKeyMonitor = nil
        }
        trayPanel?.close()
        standaloneWindow?.close()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        viewModel.shutdown()
    }

    // MARK: - macOS Menu Bar Tray (`NSStatusItem`)

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = Self.makeTrayGlyphImage()
            button.imagePosition = .imageOnly
            button.toolTip = EndlessLoL10n.trayIconTooltip(viewModel.language)
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
    }

    static func makeTrayGlyphImage() -> NSImage {
        // A 16 pt record with transparent grooves. AppKit supplies the foreground
        // colour, including for a highlighted item on a translucent menu bar.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let record = CGMutablePath()
            for inset: CGFloat in [1, 6, 8] {
                record.addEllipse(in: rect.insetBy(dx: inset, dy: inset))
            }
            for angle: CGFloat in [-0.25, 0.75] {
                let groove = CGMutablePath()
                groove.addArc(center: center, radius: 5.5, startAngle: (angle - 0.15) * .pi,
                              endAngle: (angle + 0.15) * .pi, clockwise: false)
                record.addPath(groove.copy(strokingWithWidth: 1.25, lineCap: .round,
                                           lineJoin: .round, miterLimit: 1))
            }
            context.addPath(record)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleTrayOrFocusWindow()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            presentTrayQuickMenu()
        } else {
            toggleTrayOrFocusWindow()
        }
    }

    private func toggleTrayOrFocusWindow() {
        if let win = standaloneWindow, win.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            updateVisibilityTelemetry()
            return
        }
        if let panel = trayPanel, panel.isVisible {
            hideTrayPanel()
        } else {
            showTrayPanel()
        }
    }

    private func presentTrayQuickMenu() {
        let lang = viewModel.language
        statusItem?.button?.toolTip = EndlessLoL10n.trayIconTooltip(lang)

        let menu = NSMenu()
        let playItem = NSMenuItem(
            title: EndlessLoL10n.trayPlayPauseItem(
                isPlaying: viewModel.isPlaying,
                stationName: viewModel.localizedStationName,
                lang: lang
            ),
            action: #selector(menuTogglePlay),
            keyEquivalent: ""
        )
        playItem.target = self
        menu.addItem(playItem)

        let nextItem = NSMenuItem(
            title: EndlessLoL10n.trayNextItem(lang),
            action: #selector(menuNextTrack),
            keyEquivalent: ""
        )
        nextItem.target = self
        menu.addItem(nextItem)

        let likeItem = NSMenuItem(
            title: EndlessLoL10n.trayLikeItem(liked: viewModel.isLiked, lang: lang),
            action: #selector(menuToggleLike),
            keyEquivalent: ""
        )
        likeItem.target = self
        likeItem.isEnabled = !viewModel.trackId.isEmpty
        menu.addItem(likeItem)

        menu.addItem(.separator())

        let stationSubmenu = NSMenu()
        for st in viewModel.stations {
            let stName = EndlessLoL10n.stationName(id: st.id, lang: lang)
            let stStyle = EndlessLoL10n.stationStyleTag(id: st.id, lang: lang)
            let stItem = NSMenuItem(
                title: "\(stName)  ·  \(stStyle)",
                action: #selector(menuSelectStation(_:)),
                keyEquivalent: StationShortcut.label(for: st.index) ?? ""
            )
            stItem.keyEquivalentModifierMask = []
            stItem.tag = st.index
            stItem.state = (st.index == viewModel.stationIndex) ? .on : .off
            stItem.target = self
            stationSubmenu.addItem(stItem)
        }
        let stationsParent = NSMenuItem(
            title: "\(EndlessLoL10n.stationsMenuTitle(lang))  ·  \(viewModel.localizedStationName)",
            action: nil,
            keyEquivalent: ""
        )
        stationsParent.submenu = stationSubmenu
        menu.addItem(stationsParent)

        menu.addItem(.separator())

        let isStandalone = standaloneWindow?.isVisible == true
        let modeItem = NSMenuItem(
            title: EndlessLoL10n.switchModeTitle(fromTray: !isStandalone, lang: lang),
            action: #selector(menuToggleStandaloneMode),
            keyEquivalent: ""
        )
        modeItem.target = self
        menu.addItem(modeItem)

        let settings = NSMenuItem(title: GenerationLabel.settings.text(lang),
                                  action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        if let readyVersion = viewModel.updater.readyVersion {
            let updateItem = NSMenuItem(
                title: GenerationLabel.restartMenuItem(version: readyVersion, language: lang),
                action: #selector(menuInstallUpdate),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
        } else if let availableVersion = viewModel.updater.availableVersion {
            let updateItem = NSMenuItem(
                title: GenerationLabel.availableMenuItem(version: availableVersion, language: lang),
                action: #selector(openSettings),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
        }

        let langSubmenu = NSMenu()
        for (idx, pref) in LanguagePreference.allCases.enumerated() {
            let item = NSMenuItem(
                title: pref.menuTitle(in: lang),
                action: #selector(menuSelectLanguage(_:)),
                keyEquivalent: ""
            )
            item.tag = idx
            item.state = (viewModel.languagePreference == pref) ? .on : .off
            item.target = self
            langSubmenu.addItem(item)
        }
        let langParent = NSMenuItem(
            title: EndlessLoL10n.languageMenuTitle(lang),
            action: nil,
            keyEquivalent: ""
        )
        langParent.submenu = langSubmenu
        menu.addItem(langParent)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: EndlessLoL10n.quitAppTitle(lang),
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func openSettings() {
        withAnimation(PlayerSurfaceView.sheetMotion) { viewModel.drawer = .settings }
        if standaloneWindow?.isVisible == true {
            openStandaloneWindow()
        } else if trayPanel?.isVisible != true {
            showTrayPanel()
        }
    }

    @objc private func menuInstallUpdate() {
        let reopenWindow = standaloneWindow?.isVisible == true
        Task { await viewModel.updater.install(reopenStandaloneWindow: reopenWindow) }
    }

    @objc private func menuSelectLanguage(_ sender: NSMenuItem) {
        let all = LanguagePreference.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        viewModel.setLanguagePreference(all[sender.tag])
        statusItem?.button?.toolTip = EndlessLoL10n.trayIconTooltip(viewModel.language)
    }

    @objc private func menuTogglePlay() { viewModel.togglePlayPause() }
    @objc private func menuNextTrack() { viewModel.nextTrack() }
    @objc private func menuToggleLike() { viewModel.toggleLikeCurrent() }
    @objc private func menuSelectStation(_ sender: NSMenuItem) { viewModel.selectStation(sender.tag) }
    @objc private func menuToggleStandaloneMode() {
        if standaloneWindow?.isVisible == true {
            dockBackToTray()
        } else {
            openStandaloneWindow()
        }
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: - Tray Floating Panel

    private static func makeClippedHostView<V: View>(
        rootView: V,
        size: NSSize,
        cornerRadius: CGFloat
    ) -> NSHostingView<V> {
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        // The surface is always dark; keep native popups (tooltips, the overflow menu) in step.
        host.appearance = NSAppearance(named: .darkAqua)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layer?.isOpaque = false
        host.layer?.cornerRadius = cornerRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        return host
    }

    public func showTrayPanel() {
        let traySize = Self.trayPanelSize
        if trayPanel == nil {
            let panel = BorderlessTrayPanel(
                contentRect: NSRect(origin: .zero, size: traySize)
            )
            let rootView = PlayerSurfaceView(
                viewModel: viewModel,
                surfaceMode: .trayPopover,
                onSwitchMode: { [weak self] in self?.openStandaloneWindow() },
                onTogglePin: {},
                onCloseSurface: { [weak self] in self?.hideTrayPanel() },
                onQuitApp: { NSApp.terminate(nil) }
            )
            panel.contentView = Self.makeClippedHostView(
                rootView: rootView,
                size: traySize,
                cornerRadius: PlayerSurfaceView.cornerRadius(for: .trayPopover)
            )
            panel.delegate = self
            self.trayPanel = panel
        }

        guard let panel = trayPanel else { return }

        // A moved panel stays where the listener put it for this session.
        // Re-anchor if that display is no longer available.
        if let origin = movedTrayOrigin,
           NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSRect(origin: origin, size: traySize)) }) {
            panel.setFrameOrigin(origin)
        } else if let btnWindow = statusItem?.button?.window {
            let btnFrame = btnWindow.frame
            let screenFrame = btnWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            var x = btnFrame.midX - traySize.width / 2.0
            let y = btnFrame.minY - traySize.height - 8.0
            if screenFrame != .zero {
                x = min(max(x, screenFrame.minX + 10), screenFrame.maxX - traySize.width - 10)
            }
            panel.setFrame(NSRect(x: x, y: y, width: traySize.width, height: traySize.height), display: true)
        } else if let screen = NSScreen.main {
            let sf = screen.visibleFrame
            panel.setFrame(
                NSRect(
                    x: sf.maxX - traySize.width - 20,
                    y: sf.maxY - traySize.height - 12,
                    width: traySize.width,
                    height: traySize.height
                ),
                display: true
            )
        }

        panel.alphaValue = 0.0
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1.0
        }

        installOutsideClickMonitor()
        updateVisibilityTelemetry()
    }

    public func hideTrayPanel() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        trayPanel?.orderOut(nil)
        updateVisibilityTelemetry()
    }

    private func installOutsideClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, let panel = self.trayPanel, panel.isVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                // Do NOT auto-dismiss on mouseDown over the status bar icon itself;
                // otherwise `handleStatusItemClick` on mouseUp would bounce the popover back open!
                if let btnWin = self.statusItem?.button?.window,
                   btnWin.frame.insetBy(dx: -6, dy: -6).contains(mouseLoc)
                {
                    return
                }
                // Do NOT auto-dismiss if clicking inside an active popup NSMenu belonging to EndlessLo
                let inAppPopup = NSApp.windows.contains { w in
                    w.isVisible && w != panel && w != self.statusItem?.button?.window && w.frame.contains(mouseLoc)
                }
                if !panel.frame.contains(mouseLoc) && !inAppPopup {
                    self.hideTrayPanel()
                }
            }
        }
    }

    // MARK: - Standalone Borderless Rounded Desktop Window (`独立窗口`)

    public func openStandaloneWindow() {
        hideTrayPanel()

        let winSize = Self.standaloneWindowSize
        if standaloneWindow == nil {
            let rect = NSRect(origin: .zero, size: winSize)
            let win = BorderlessStandaloneWindow(contentRect: rect)
            win.delegate = self

            let rootView = PlayerSurfaceView(
                viewModel: viewModel,
                surfaceMode: .standaloneWindow,
                onSwitchMode: { [weak self] in self?.dockBackToTray() },
                onTogglePin: { [weak self] in self?.toggleWindowPin() },
                onCloseSurface: { [weak self] in self?.dockBackToTray() },
                onQuitApp: { NSApp.terminate(nil) }
            )
            win.contentView = Self.makeClippedHostView(
                rootView: rootView,
                size: winSize,
                cornerRadius: PlayerSurfaceView.cornerRadius(for: .standaloneWindow)
            )
            if !Self.restoreStandaloneOrigin(win) {
                win.center()
            }
            self.standaloneWindow = win
        }

        guard let win = standaloneWindow else { return }
        let wasVisible = win.isVisible

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        win.level = viewModel.isPinnedOnTop ? .floating : .normal
        if !wasVisible {
            win.alphaValue = 0.0
        }
        win.makeKeyAndOrderFront(nil)
        win.invalidateShadow()
        if !wasVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                win.animator().alphaValue = 1.0
            }
        }
        updateVisibilityTelemetry()
    }

    /// Puts the borderless window back where it was last left, if that spot is still on a screen.
    private static func restoreStandaloneOrigin(_ win: NSWindow) -> Bool {
        guard let saved = UserDefaults.standard.string(forKey: standaloneOriginKey) else {
            return false
        }
        let origin = NSPointFromString(saved)
        let frame = NSRect(origin: origin, size: win.frame.size)
        let onScreen = NSScreen.screens.contains { screen in
            screen.visibleFrame.intersection(frame).width >= 120
                && screen.visibleFrame.intersection(frame).height >= 120
        }
        guard onScreen else { return false }
        win.setFrameOrigin(origin)
        return true
    }

    public func windowDidMove(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === trayPanel, win.isVisible {
            movedTrayOrigin = win.frame.origin
            return
        }
        guard win === standaloneWindow else { return }
        UserDefaults.standard.set(NSStringFromPoint(win.frame.origin), forKey: Self.standaloneOriginKey)
    }

    public func dockBackToTray() {
        standaloneWindow?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        updateVisibilityTelemetry()
    }

    private func toggleWindowPin() {
        viewModel.isPinnedOnTop.toggle()
        standaloneWindow?.level = viewModel.isPinnedOnTop ? .floating : .normal
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        updateVisibilityTelemetry()
    }

    public func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        updateVisibilityTelemetry()
    }

    private func updateVisibilityTelemetry() {
        let visible = (trayPanel?.isVisible == true) || (standaloneWindow?.isVisible == true)
        viewModel.setSurfaceVisible(visible)
    }

    // MARK: - Keyboard Shortcuts
    // Space = Play/Pause, 1–9/0/-/= or ←/→ = Station, Cmd+K = Stations, ↑/↓ = Volume,
    // Cmd+Right = Next, Cmd+L = Like, Cmd+W / Esc = Close Sheet or Dock

    static func shortcutModifiers(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) -> NSEvent.ModifierFlags {
        var modifiers = flags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        // AppKit marks arrow keys with numericPad and function, including ⌘→.
        if (123...126).contains(keyCode) {
            modifiers.subtract([.numericPad, .function])
        }
        return modifiers
    }

    private func setupKeyboardShortcuts() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, NSApp.modalWindow == nil else { return event }
            let flags = Self.shortcutModifiers(event.modifierFlags, keyCode: event.keyCode)

            if flags.isEmpty && event.keyCode == 53 { // Escape closes drawer or tray popover
                if self.viewModel.isDrawerOpen {
                    withAnimation(PlayerSurfaceView.sheetMotion) {
                        self.viewModel.isDrawerOpen = false
                    }
                    return nil
                } else if self.trayPanel?.isVisible == true {
                    self.hideTrayPanel()
                    return nil
                }
            }

            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case ",":
                    self.openSettings()
                    return nil
                case "k":
                    withAnimation(PlayerSurfaceView.sheetMotion) {
                        self.viewModel.drawer = self.viewModel.drawer == .stations ? nil : .stations
                    }
                    return nil
                case "q":
                    NSApp.terminate(nil)
                    return nil
                case "w":
                    if self.standaloneWindow?.isVisible == true {
                        self.dockBackToTray()
                        return nil
                    } else if self.trayPanel?.isVisible == true {
                        self.hideTrayPanel()
                        return nil
                    }
                case "l":
                    self.viewModel.toggleLikeCurrent()
                    return nil
                default:
                    break
                }
                if event.keyCode == 124 { // Cmd + Right Arrow -> Next Track
                    self.viewModel.nextTrack()
                    return nil
                }
            } else if flags.isEmpty && event.keyCode == 49 { // Space -> Play/Pause
                self.viewModel.togglePlayPause()
                return nil
            } else if flags.subtracting([.numericPad]).isEmpty,
                      let stationIdx = StationShortcut.stationIndex(
                          characters: event.charactersIgnoringModifiers,
                          keyCode: event.keyCode,
                          stationCount: self.viewModel.stations.count
                      )
            { // 1–9, 0, -, = -> direct tune to stations 1–12
                self.viewModel.selectStation(stationIdx)
                if self.viewModel.drawer == .stations {
                    withAnimation(PlayerSurfaceView.sheetMotion) {
                        self.viewModel.drawer = nil
                    }
                }
                return nil
            } else if flags.isEmpty, !self.viewModel.isDrawerOpen {
                // Arrows step through stations (left / right) and move volume (up / down).
                switch event.keyCode {
                case 123:
                    self.viewModel.stepStation(by: -1)
                    return nil
                case 124:
                    self.viewModel.stepStation(by: 1)
                    return nil
                case 126:
                    self.viewModel.updateVolume(min(self.viewModel.volume + 0.06, 1.0))
                    return nil
                case 125:
                    self.viewModel.updateVolume(max(self.viewModel.volume - 0.06, 0.0))
                    return nil
                default:
                    break
                }
            }
            return event
        }
    }
}
