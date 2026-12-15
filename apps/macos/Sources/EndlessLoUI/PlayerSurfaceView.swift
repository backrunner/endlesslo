import AppKit
import CoreGraphics
import SwiftUI

/// The player surface. A full-window fluid field carries all the colour and motion. On it:
/// the station, progress, and controls that appear under the pointer.
public struct PlayerSurfaceView: View {
    @ObservedObject var viewModel: RadioViewModel
    let surfaceMode: RadioViewModel.PresentationSurface
    let isSnapshotCapture: Bool
    let onSwitchMode: () -> Void
    let onTogglePin: () -> Void
    let onCloseSurface: () -> Void
    let onQuitApp: () -> Void

    /// True while the pointer is over the surface. Controls exist only then.
    @State private var pointerInside: Bool
    @GestureState private var scrubFraction: CGFloat?

    /// Motion used whenever a sheet opens or closes.
    public static let sheetMotion = Animation.timingCurve(0.22, 0.86, 0.24, 1.0, duration: 0.36)
    /// Motion used when the controls arrive under the pointer or leave with it.
    static let revealMotion = Animation.timingCurve(0.22, 0.86, 0.24, 1.0, duration: 0.30)

    public static func cornerRadius(for surface: RadioViewModel.PresentationSurface) -> CGFloat {
        surface == .standaloneWindow ? 26 : 24
    }

    public init(
        viewModel: RadioViewModel,
        surfaceMode: RadioViewModel.PresentationSurface,
        isSnapshotCapture: Bool = false,
        revealControls: Bool = false,
        onSwitchMode: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onCloseSurface: @escaping () -> Void,
        onQuitApp: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.surfaceMode = surfaceMode
        self.isSnapshotCapture = isSnapshotCapture
        self._pointerInside = State(initialValue: revealControls)
        self.onSwitchMode = onSwitchMode
        self.onTogglePin = onTogglePin
        self.onCloseSurface = onCloseSurface
        self.onQuitApp = onQuitApp
    }

    private var isWindow: Bool { surfaceMode == .standaloneWindow }

    public var body: some View {
        let metrics = SurfaceMetrics.make(surfaceMode)
        let radius = Self.cornerRadius(for: surfaceMode)
        let sheetOpen = viewModel.isDrawerOpen

        return ZStack {
            // Full-window fluid field. Snapshot capture composites an offscreen render instead.
            if !isSnapshotCapture {
                FluidFieldView(
                    shaderState: viewModel.shaderState,
                    cornerRadius: radius,
                    isVeiled: sheetOpen
                )
                .overlay(WindowDragRegion())
                .background(PointerPresence(isInside: $pointerInside))
            }

            stage(metrics, revealed: pointerInside || scrubFraction != nil)
                .animation(Self.revealMotion, value: pointerInside || scrubFraction != nil)
                .opacity(sheetOpen ? 0.0 : 1.0)
                .offset(y: sheetOpen ? -6 : 0)
                .allowsHitTesting(!sheetOpen)

            if let drawer = viewModel.drawer {
                Group {
                    switch drawer {
                    case .stations:
                        StationsSheet(viewModel: viewModel, metrics: metrics, onClose: { setDrawer(nil) })
                    case .library:
                        LibrarySheet(viewModel: viewModel, metrics: metrics, onClose: { setDrawer(nil) })
                    case .settings:
                        SettingsSheet(viewModel: viewModel, controller: viewModel.generation,
                                      updater: viewModel.updater, isStandaloneWindow: isWindow,
                                      metrics: metrics, onClose: { setDrawer(nil) })
                    }
                }
                .transition(.opacity.combined(with: .offset(y: 10)))
                .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            // Directional specular rim: catches light softly at the top edge and fades into shadow below.
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.07),
                            Color.white.opacity(0.03),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        )
        .environment(\.colorScheme, .dark)
    }

    private func setDrawer(_ drawer: RadioViewModel.Drawer?) {
        withAnimation(Self.sheetMotion) {
            viewModel.drawer = drawer
        }
    }

    // MARK: - Stage

    /// At rest the surface balances top and bottom like an album sleeve: a quiet channel
    /// index anchors the skyline, the fluid fills the centre, and a restrained station title,
    /// whisper-quiet subtitle, and hairline progress line rest on an even bottom margin.
    /// Interactive controls arrive under the pointer and leave with it.
    private func stage(_ m: SurfaceMetrics, revealed: Bool) -> some View {
        let lang = viewModel.language
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                stationTuner(revealed: revealed)
                Spacer(minLength: 0)
                GlyphButton(
                    systemName: "ellipsis",
                    size: 13.5,
                    hitSize: 28,
                    help: EndlessLoL10n.moreOptionsTooltip(lang),
                    action: presentMoreOptionsMenu
                )
                .padding(.trailing, -7)
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)
            }
            .frame(height: 24)
            .padding(.top, m.margin - 6)

            // The field in the middle is left to the fluid.
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    stationName(m, revealed: revealed)
                    Spacer(minLength: 8)
                    if let timeLabel = formattedTimeLabel {
                        Text(timeLabel)
                            .font(Typeface.figures(11, .regular))
                            .foregroundStyle(Ink.faint)
                            .fixedSize()
                            .opacity(revealed ? 1 : 0)
                            .allowsHitTesting(false)
                    }
                }

                stationCaption(m)
                    .padding(.top, 3)

                progressLine
                    .padding(.top, 5)
                    .padding(.bottom, -7)
            }
            // Without the pointer the progress line settles cleanly onto `margin` from the bottom edge.
            .offset(y: revealed ? 0 : SurfaceMetrics.restLiftOffset)

            transport(m)
                .padding(.top, SurfaceMetrics.transportGap)
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)
        }
        .padding(.horizontal, m.margin)
        .padding(.bottom, m.margin - 6)
    }

    private func presentMoreOptionsMenu() {
        let lang = viewModel.language
        let menu = NSMenu()

        let stations = ActionMenuItem(title: EndlessLoL10n.stationsMenuTitle(lang)) {
            setDrawer(.stations)
        }
        stations.keyEquivalent = "k"
        menu.addItem(stations)

        menu.addItem(ActionMenuItem(title: EndlessLoL10n.libraryMenuTitle(lang)) {
            viewModel.refreshLikedTracks()
            setDrawer(.library)
        })

        let settings = ActionMenuItem(title: GenerationLabel.settings.text(lang)) {
            setDrawer(.settings)
        }
        settings.keyEquivalent = ","
        menu.addItem(settings)

        if let readyVersion = viewModel.updater.readyVersion {
            menu.addItem(ActionMenuItem(
                title: GenerationLabel.restartMenuItem(version: readyVersion, language: lang)
            ) {
                Task { await viewModel.updater.install(reopenStandaloneWindow: isWindow) }
            })
        } else if let availableVersion = viewModel.updater.availableVersion {
            menu.addItem(ActionMenuItem(
                title: GenerationLabel.availableMenuItem(version: availableVersion, language: lang)
            ) {
                setDrawer(.settings)
            })
        }

        menu.addItem(.separator())

        if isWindow {
            let pin = ActionMenuItem(title: EndlessLoL10n.pinTooltip(pinned: false, lang: lang)) {
                onTogglePin()
            }
            pin.state = viewModel.isPinnedOnTop ? .on : .off
            menu.addItem(pin)
        }
        menu.addItem(ActionMenuItem(
            title: EndlessLoL10n.switchModeTitle(fromTray: !isWindow, lang: lang)
        ) { onSwitchMode() })

        menu.addItem(.separator())

        if isWindow {
            menu.addItem(ActionMenuItem(title: EndlessLoL10n.hideWindowMenuTitle(lang)) {
                onCloseSurface()
            })
        }
        menu.addItem(ActionMenuItem(title: EndlessLoL10n.quitAppTitle(lang)) { onQuitApp() })

        if let event = NSApp.currentEvent {
            NSMenu.popUpContextMenu(menu, with: event, for: NSApp.keyWindow?.contentView ?? NSView())
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    // MARK: - Station

    /// Quiet channel readout (`01 / 12`) anchored along the top edge. Under the pointer,
    /// clicking it opens the station sheet and subtle step arrows appear beside it.
    private func stationTuner(revealed: Bool) -> some View {
        let lang = viewModel.language
        let total = max(viewModel.stations.count, 1)
        let current = min(max(viewModel.stationIndex + 1, 1), total)
        return HStack(spacing: 6) {
            StationChannelButton(
                current: current,
                total: total,
                revealed: revealed,
                help: EndlessLoL10n.openStationsTooltip(lang),
                action: { setDrawer(.stations) }
            )
            HStack(spacing: 2) {
                GlyphButton(
                    systemName: "chevron.left",
                    size: 9.5,
                    weight: .medium,
                    hitSize: 18,
                    help: EndlessLoL10n.previousStationTooltip(lang),
                    action: { viewModel.stepStation(by: -1) }
                )
                GlyphButton(
                    systemName: "chevron.right",
                    size: 9.5,
                    weight: .medium,
                    hitSize: 18,
                    help: EndlessLoL10n.nextStationTooltip(lang),
                    action: { viewModel.stepStation(by: 1) }
                )
            }
            .opacity(revealed ? 1 : 0)
            .allowsHitTesting(revealed)
        }
    }

    private func stationName(_ m: SurfaceMetrics, revealed: Bool) -> some View {
        let lang = viewModel.language
        let isLatin = !lang.isCJKOrHangulFourCharStation
        return StationTitleButton(
            title: viewModel.localizedStationName,
            nameSize: m.nameSize,
            isLatin: isLatin,
            revealed: revealed,
            stationKey: viewModel.stationId + lang.rawValue,
            help: EndlessLoL10n.openStationsTooltip(lang),
            action: { setDrawer(.stations) }
        )
    }

    private func stationCaption(_ m: SurfaceMetrics) -> some View {
        let lang = viewModel.language
        let text: String = if !viewModel.isPlaying || viewModel.playbackMode == .paused {
            EndlessLoL10n.playbackModeBadge(.paused, lang: lang)
        } else {
            viewModel.localizedStationSubtitle
        }
        return Text(text)
            .font(Typeface.text(m.subtitleSize, .regular))
            .tracking(lang == .en ? 0.1 : 0.2)
            .foregroundStyle(Ink.muted.opacity(0.86))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .id(text + lang.rawValue)
            .transition(.opacity)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.35), value: text)
    }

    // MARK: - Now playing

    private var formattedTimeLabel: String? {
        let duration = Double(viewModel.durationSec)
        guard duration > 0.5 else { return nil }
        let displayedSec = scrubFraction.map { Double($0) * duration } ?? Double(viewModel.positionSec)
        let pos = max(0, Int(displayedSec.rounded(.down)))
        let dur = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d / %d:%02d", pos / 60, pos % 60, dur / 60, dur % 60)
    }

    private var progressLine: some View {
        let token = viewModel.seekToken
        let duration = Double(viewModel.durationSec)
        let enabled = token != 0 && duration > 0
        let progress = duration > 0 ? Double(viewModel.positionSec) / duration : 0
        return GeometryReader { geo in
            let width = max(1, geo.size.width)
            ProgressLine(progress: scrubFraction ?? progress, enabled: enabled, scrubbing: scrubFraction != nil)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($scrubFraction) { event, preview, transaction in
                            transaction.disablesAnimations = true
                            preview = min(max(event.location.x / width, 0), 1)
                        }
                        .onEnded { event in
                            let fraction = min(max(event.location.x / width, 0), 1)
                            viewModel.seek(to: duration * fraction, token: token)
                        }
                )
                .accessibilityElement()
                .accessibilityLabel(EndlessLoL10n.playbackPosition(viewModel.language))
                .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
                .accessibilityAdjustableAction { direction in
                    let delta = direction == .increment ? 5.0 : -5.0
                    viewModel.seek(to: Double(viewModel.positionSec) + delta, token: token)
                }
        }
        // A handoff cancels the old drag, even on a replay of the same song.
        .id(token)
        .allowsHitTesting(enabled)
        .accessibilityHidden(!enabled)
        .frame(height: 17)
    }

    // MARK: - Transport

    private func transport(_ m: SurfaceMetrics) -> some View {
        let lang = viewModel.language
        let canLike = !viewModel.trackId.isEmpty
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                GlyphButton(
                    systemName: viewModel.isPlaying ? "pause.fill" : "play.fill",
                    size: 14.5,
                    hitSize: SurfaceMetrics.transportHeight,
                    isOn: true,
                    help: EndlessLoL10n.playPauseTooltip(isPlaying: viewModel.isPlaying, lang: lang),
                    action: { viewModel.togglePlayPause() }
                )
                // Bare glyphs are centred in their targets; pull the first one flush with the left margin.
                .padding(.leading, -9)

                GlyphButton(
                    systemName: "forward.end.fill",
                    size: 12.5,
                    hitSize: SurfaceMetrics.transportHeight,
                    help: EndlessLoL10n.nextTrackTooltip(lang),
                    action: { viewModel.nextTrack() }
                )

                GlyphButton(
                    systemName: viewModel.isLiked ? "heart.fill" : "heart",
                    size: 12.5,
                    hitSize: SurfaceMetrics.transportHeight,
                    isOn: viewModel.isLiked,
                    help: EndlessLoL10n.likeTooltip(liked: viewModel.isLiked, lang: lang),
                    action: { viewModel.toggleLikeCurrent() }
                )
                .opacity(canLike ? 1.0 : 0.32)
                .disabled(!canLike)
            }

            Spacer(minLength: 10)

            HStack(spacing: 2) {
                GlyphButton(
                    systemName: viewModel.volume < 0.02
                        ? "speaker.slash.fill"
                        : (viewModel.volume < 0.45 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
                    size: 11.5,
                    hitSize: 24,
                    help: EndlessLoL10n.muteTooltip(lang),
                    action: { viewModel.updateVolume(viewModel.volume > 0.02 ? 0.0 : 0.82) }
                )

                LineSlider(
                    value: Binding(
                        get: { Double(viewModel.volume) },
                        set: { viewModel.updateVolume(Float($0)) }
                    ),
                    range: 0.0...1.0
                )
                .frame(width: m.volumeWidth, height: 24)
                .padding(.trailing, -LineSlider.inset)
            }
        }
        .frame(height: SurfaceMetrics.transportHeight)
    }
}

// MARK: - Parts

/// Track position: a delicate hairline, and the played length of it.
private struct ProgressLine: View {
    let progress: CGFloat
    let enabled: Bool
    let scrubbing: Bool
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width * min(max(progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Ink.rule)
                    .frame(height: 1.5)
                Capsule()
                    .fill(Color.white.opacity(0.84))
                    .frame(width: max(x, 0), height: 1.5)
                if enabled && (hovering || scrubbing) {
                    Circle()
                        .fill(Ink.strong)
                        .frame(width: 6.5, height: 6.5)
                        .offset(x: x - 3.25)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .onHover { hovering = $0 }
    }
}

/// Minimal channel index (`01 / 12`) along the top edge; clicks open the full station sheet.
private struct StationChannelButton: View {
    let current: Int
    let total: Int
    let revealed: Bool
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let primaryColor: Color = if isHovering {
            Ink.strong
        } else if revealed {
            Ink.body
        } else {
            Color.white.opacity(0.68)
        }
        let secondaryColor: Color = if isHovering {
            Ink.muted
        } else if revealed {
            Ink.faint
        } else {
            Color.white.opacity(0.32)
        }

        Button(action: action) {
            (
                Text(String(format: "%02d", current)).foregroundStyle(primaryColor)
                    + Text(String(format: " / %02d", total)).foregroundStyle(secondaryColor)
            )
            .font(Typeface.figures(11, .regular))
            .tracking(0.5)
            .fixedSize()
            .frame(height: 24)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Station title button: clicking the active station name opens the 12-station picker.
private struct StationTitleButton: View {
    let title: String
    let nameSize: CGFloat
    let isLatin: Bool
    let revealed: Bool
    let stationKey: String
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 5) {
                Text(title)
                    .font(Typeface.text(nameSize, .regular))
                    .tracking(isLatin ? -nameSize * 0.014 : nameSize * 0.04)
                    .foregroundStyle(Ink.strong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    // Subtle optical hang so full-width glyphs align cleanly with the subtitle and rule.
                    .offset(x: isLatin ? -0.5 : -0.6)
                    .id(stationKey)
                    .transition(.blurReplace)
                    .animation(.easeOut(duration: 0.45), value: stationKey)

                Image(systemName: "chevron.up.chevron.down")
                    .font(Typeface.text(9.5, .medium))
                    .foregroundStyle(isHovering ? Ink.body : Ink.faint)
                    .opacity(revealed ? 1 : 0)
                    .animation(.easeOut(duration: 0.14), value: isHovering)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Closure-backed `NSMenuItem` for the native overflow menu.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invoke() {
        handler()
    }
}
