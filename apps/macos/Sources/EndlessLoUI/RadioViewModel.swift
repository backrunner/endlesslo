import Combine
import EndlessLoCore
import Foundation
import simd

public struct StationItem: Identifiable, Codable, Equatable {
    public let index: Int
    public let id: String
    public let name: String
    public let subtitle: String
    public let style_tag: String
    public let bpm_range: [Int]
    public let color_primary: [Float]
    public let color_secondary: [Float]
    public let color_accent: [Float]
}

/// Top number-row direct-tune shortcuts (`1`–`9`, `0`, `-`, `=`) covering all 12 stations.
public enum StationShortcut {
    public static let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "="]

    /// Display glyph for a zero-based station index, or `nil` if beyond the number row.
    public static func label(for index: Int) -> String? {
        guard index >= 0, index < keys.count else { return nil }
        return keys[index]
    }

    /// Resolves a bare number-row keypress (`1`–`9`, `0`, `-`, `=`, plus JIS `^` on physical `=` keyCode 24).
    public static func stationIndex(characters: String?, keyCode: UInt16, stationCount: Int) -> Int? {
        let resolved: Int?
        if let ch = characters, let idx = keys.firstIndex(of: ch) {
            resolved = idx
        } else {
            switch keyCode {
            case 27: resolved = 10 // physical '-' key
            case 24: resolved = 11 // physical '=' key ('^' on JIS)
            default: resolved = nil
            }
        }
        guard let idx = resolved, idx >= 0, idx < stationCount else { return nil }
        return idx
    }
}

public struct LikedTrackItem: Identifiable, Codable, Equatable {
    public let id: String
    public let station_id: String
    public let station_name: String
    public let created_at: Int64?
    public let bpm: Float
    public let keyscale: String
    public let duration_sec: Float
    public let play_count: UInt32

    public init(
        id: String,
        station_id: String,
        station_name: String,
        created_at: Int64? = nil,
        bpm: Float,
        keyscale: String,
        duration_sec: Float,
        play_count: UInt32
    ) {
        self.id = id
        self.station_id = station_id
        self.station_name = station_name
        self.created_at = created_at
        self.bpm = bpm
        self.keyscale = keyscale
        self.duration_sec = duration_sec
        self.play_count = play_count
    }

    public var durationLabel: String {
        let seconds = max(0, Int(duration_sec.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

public enum PlaybackModeState: Int32 {
    case paused = 0
    case playingCached = 1
    case ambientBridge = 2
    case streamingLive = 3

    public var badgeTitle: String {
        switch self {
        case .paused:
            return "已暂停"
        case .playingCached:
            return "无损缓存"
        case .ambientBridge:
            return "氛围预热"
        case .streamingLive:
            return "实时流式"
        }
    }
}

/// One frame of high-rate visual state for the fluid field.
public struct FluidLiveFrame: Sendable {
    public var primary = SIMD3<Float>(0.07, 0.09, 0.20)
    public var secondary = SIMD3<Float>(0.90, 0.56, 0.24)
    public var accent = SIMD3<Float>(0.42, 0.30, 0.64)
    /// x: bass, y: mid, z: high, w: overall
    public var energies = SIMD4<Float>(0, 0, 0, 0)
    public var bands = [Float](repeating: 0, count: 16)
    public var isPlaying: Bool = true
    public var variation = SIMD4<Float>.zero

    public init() {}
}

/// High-rate visual state read by `FluidFieldRenderer` at 60 fps without forcing SwiftUI diffs.
public final class ShaderLiveState: @unchecked Sendable {
    private let lock = NSLock()
    private var frame = FluidLiveFrame()
    private var motion = FluidMotion()
    private var lastFrameTime: TimeInterval?

    public init() {}

    public func update(
        primary: SIMD3<Float>,
        secondary: SIMD3<Float>,
        accent: SIMD3<Float>,
        energies: SIMD4<Float>,
        bands: [Float],
        isPlaying: Bool,
        trackID: String = "",
        trackSeed: UInt64 = 0
    ) {
        let variation = FluidMotion.trackVariation(id: trackID, seed: trackSeed)
        lock.lock()
        frame.variation = variation
        frame.primary = primary
        frame.secondary = secondary
        frame.accent = accent
        frame.energies = energies
        if bands.count == 16 {
            frame.bands = bands
        }
        frame.isPlaying = isPlaying
        lock.unlock()
    }

    // Both presentation surfaces share one clock. Moving the player to the
    // desktop or reopening the panel continues the same scene.
    func renderFrame(at time: TimeInterval, veiled: Bool) -> (FluidLiveFrame, FluidMotion) {
        lock.lock()
        defer { lock.unlock() }
        if lastFrameTime == nil { motion = FluidMotion(variation: frame.variation) }
        let dt = time - (lastFrameTime ?? time)
        lastFrameTime = time
        motion.advance(seconds: dt, playing: frame.isPlaying, veiled: veiled,
                       energy: frame.energies.w, variation: frame.variation)
        return (frame, motion)
    }

    public func read() -> FluidLiveFrame {
        lock.lock()
        defer { lock.unlock() }
        return frame
    }
}

@MainActor
public final class RadioViewModel: ObservableObject {
    public enum PresentationSurface {
        case trayPopover
        case standaloneWindow
    }

    @Published public private(set) var stations: [StationItem] = []
    @Published public private(set) var likedTracks: [LikedTrackItem] = []

    @Published public private(set) var stationIndex: Int = 0
    @Published public private(set) var stationId: String = "study_desk"
    @Published public private(set) var stationName: String = "深夜自习"
    @Published public private(set) var stationSubtitle: String = "Warm Rhodes · Dusty Boom-Bap"

    @Published public private(set) var trackId: String = ""
    @Published public private(set) var trackKeyscale: String = "F major"
    @Published public private(set) var currentBpm: Float = 72.0
    @Published public private(set) var outputLufs: Float = -16.0

    @Published public private(set) var playbackMode: PlaybackModeState = .ambientBridge
    @Published public private(set) var isPlaying: Bool = true
    @Published public private(set) var isLiked: Bool = false
    @Published public private(set) var isRediscovery: Bool = false
    @Published public private(set) var isGenerating: Bool = false
    @Published public private(set) var isCrossfading: Bool = false
    @Published public private(set) var statusText: String = "深夜自习 · 准备就绪"

    @Published public private(set) var seekToken: UInt64 = 0
    @Published public private(set) var positionSec: Float = 0
    @Published public private(set) var durationSec: Float = 0
    @Published public var volume: Float = 0.82

    @Published public private(set) var cacheUsedBytes: UInt64 = 0
    @Published public private(set) var cacheRawEquivalentBytes: UInt64 = 0
    @Published public private(set) var cacheBudgetBytes: UInt64 = 1024 * 1024 * 1024
    @Published public private(set) var minCacheBudgetBytes: UInt64 = 256 * 1024 * 1024
    @Published public private(set) var cachedTracksCount: UInt32 = 0
    @Published public private(set) var likedTracksCount: UInt32 = 0
    @Published public private(set) var stationReadyTracks: UInt32 = 0

    enum Drawer { case stations, library, settings }
    @Published var drawer: Drawer?
    public var isDrawerOpen: Bool {
        get { drawer != nil }
        set { drawer = newValue ? .library : nil }
    }
    @Published public var isPinnedOnTop: Bool = false
    @Published public var languagePreference: LanguagePreference = {
        if let raw = UserDefaults.standard.string(forKey: "endlesslo.ui.language"),
           let pref = LanguagePreference(rawValue: raw)
        {
            return pref
        }
        return .system
    }()

    public var language: AppLanguage {
        languagePreference.resolved()
    }

    public func setLanguagePreference(_ pref: LanguagePreference) {
        languagePreference = pref
        UserDefaults.standard.set(pref.rawValue, forKey: "endlesslo.ui.language")
    }

    public var localizedStationName: String {
        EndlessLoL10n.stationName(id: stationId, lang: language)
    }

    public var localizedStationSubtitle: String {
        EndlessLoL10n.stationSubtitle(id: stationId, lang: language)
    }

    public var localizedStatusText: String {
        EndlessLoL10n.statusLine(
            stationId: stationId,
            mode: playbackMode,
            isRediscovery: isRediscovery,
            isGenerating: isGenerating,
            lang: language
        )
    }

    public let shaderState = ShaderLiveState()

    let generation: GenerationController
    public let updater: AppUpdater
    private var engine: OpaquePointer?
    private var pollTimer: Timer?
    private var isSurfaceVisible: Bool = true

    public init(dataDirectory: String? = nil, modelsDirectory: String? = nil, enableUpdater: Bool = true) {
        let engPtr: OpaquePointer? = Self.createEngine(
            dataDir: dataDirectory,
            modelsDir: modelsDirectory
        )
        self.engine = engPtr
        generation = GenerationController(engine: engPtr, modelsDirectory: modelsDirectory)
        updater = AppUpdater(preview: !enableUpdater)
        loadStations()
        pollOnce()
        refreshLikedTracks()
        configurePolling(highFrequency: true)
    }

    public func shutdown() {
        updater.shutdown()
        generation.shutdown()
        pollTimer?.invalidate()
        pollTimer = nil
        if let eng = engine {
            endlesslo_engine_destroy(eng)
            engine = nil
        }
    }

    deinit {
        if let eng = engine {
            endlesslo_engine_destroy(eng)
        }
    }

    private static func createEngine(dataDir: String?, modelsDir: String?) -> OpaquePointer? {
        switch (dataDir, modelsDir) {
        case (nil, nil):
            return endlesslo_engine_create(nil, nil)
        case (let d?, nil):
            return d.withCString { dPtr in
                endlesslo_engine_create(dPtr, nil)
            }
        case (nil, let m?):
            return m.withCString { mPtr in
                endlesslo_engine_create(nil, mPtr)
            }
        case (let d?, let m?):
            return d.withCString { dPtr in
                m.withCString { mPtr in
                    endlesslo_engine_create(dPtr, mPtr)
                }
            }
        }
    }

    public func setSurfaceVisible(_ visible: Bool) {
        guard isSurfaceVisible != visible else { return }
        isSurfaceVisible = visible
        configurePolling(highFrequency: visible)
        if visible {
            pollOnce()
            refreshLikedTracks()
        }
    }

    private func configurePolling(highFrequency: Bool) {
        pollTimer?.invalidate()
        let interval: TimeInterval = highFrequency ? (1.0 / 30.0) : 0.40
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollOnce()
            }
        }
        if let timer = pollTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    public func togglePlayPause() {
        guard let eng = engine else { return }
        endlesslo_toggle_play_pause(eng)
        pollOnce()
    }

    @discardableResult
    public func seek(to seconds: Double, token: UInt64) -> Bool {
        guard let eng = engine, token != 0, token == seekToken, seconds.isFinite else { return false }
        let accepted = endlesslo_seek(eng, token, seconds)
        pollOnce(forcePosition: true)
        return accepted
    }

    public func nextTrack() {
        guard let eng = engine else { return }
        endlesslo_next_track(eng)
        pollOnce()
    }

    public func selectStation(_ index: Int) {
        guard let eng = engine, index >= 0, index < stations.count else { return }
        endlesslo_switch_station(eng, index)
        pollOnce()
    }

    public func stepStation(by delta: Int) {
        let count = stations.count
        guard count > 0 else { return }
        let next = ((stationIndex + delta) % count + count) % count
        selectStation(next)
    }

    public func toggleLikeCurrent() {
        guard let eng = engine else { return }
        let liked = endlesslo_toggle_like_current(eng)
        isLiked = liked
        pollOnce()
        refreshLikedTracks()
    }

    public func playTrackById(_ id: String) {
        guard let eng = engine else { return }
        _ = id.withCString { ptr in
            endlesslo_play_track_by_id(eng, ptr)
        }
        pollOnce()
    }

    public func toggleLikeById(_ id: String) {
        guard let eng = engine else { return }
        _ = id.withCString { ptr in
            endlesslo_toggle_like_by_id(eng, ptr)
        }
        pollOnce()
        refreshLikedTracks()
    }

    public func updateVolume(_ newVolume: Float) {
        let clamped = min(max(newVolume, 0.0), 1.0)
        volume = clamped
        guard let eng = engine else { return }
        endlesslo_set_volume(eng, clamped)
    }

    public var cacheBudgetMiB: Double {
        Double(cacheBudgetBytes) / (1024.0 * 1024.0)
    }

    public var minCacheBudgetMiB: Double {
        Double(max(minCacheBudgetBytes, 256 * 1024 * 1024)) / (1024.0 * 1024.0)
    }

    public var compressionSavingsRatio: Double {
        guard cacheUsedBytes > 0, cacheRawEquivalentBytes > cacheUsedBytes else {
            return 1.0
        }
        return Double(cacheRawEquivalentBytes) / Double(cacheUsedBytes)
    }

    public func setCacheBudgetMiB(_ requestedMiB: Double) {
        guard let eng = engine else { return }
        let mib = UInt64(max(requestedMiB.rounded(), minCacheBudgetMiB))
        let enforcedBytes = endlesslo_set_cache_budget_mib(eng, mib)
        cacheBudgetBytes = enforcedBytes
        pollOnce()
    }

    public func pruneEphemeralCache() {
        guard let eng = engine else { return }
        endlesslo_prune_ephemeral_cache(eng)
        pollOnce()
        refreshLikedTracks()
    }

    private func loadStations() {
        guard let jsonPtr = endlesslo_get_stations_json(engine) else { return }
        defer { endlesslo_free_string(jsonPtr) }
        let jsonString = String(cString: jsonPtr)
        if let data = jsonString.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([StationItem].self, from: data)
        {
            stations = decoded
        }
    }

    public func refreshLikedTracks() {
        guard let eng = engine, let jsonPtr = endlesslo_get_liked_tracks_json(eng) else { return }
        defer { endlesslo_free_string(jsonPtr) }
        let jsonString = String(cString: jsonPtr)
        if let data = jsonString.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([LikedTrackItem].self, from: data)
        {
            likedTracks = decoded
        }
    }

    public func pollOnce(forcePosition: Bool = false) {
        guard let eng = engine else { return }
        var snap = EndlessLoSnapshot()
        var token: UInt64 = 0
        guard endlesslo_poll_player(eng, &snap, &token) else { return }

        generation.poll(playing: snap.is_playing)
        let pri = Self.decodeFloat3(snap.color_primary)
        let sec = Self.decodeFloat3(snap.color_secondary)
        let acc = Self.decodeFloat3(snap.color_accent)
        let bands = Self.decodeFloatTuple(snap.spectrum_bands, count: 16)
        let energies = SIMD4<Float>(
            snap.bass_energy,
            snap.mid_energy,
            snap.high_energy,
            snap.overall_energy
        )

        let stId = Self.decodeCString(snap.station_id)
        let trId = Self.decodeCString(snap.track_id)

        shaderState.update(
            primary: pri,
            secondary: sec,
            accent: acc,
            energies: energies,
            bands: bands,
            isPlaying: snap.is_playing,
            trackID: trId,
            trackSeed: snap.track_seed
        )

        let newIdx = Int(snap.station_index)
        if stationIndex != newIdx { stationIndex = newIdx }

        let newMode = PlaybackModeState(rawValue: snap.playback_mode) ?? .playingCached
        if playbackMode != newMode { playbackMode = newMode }

        if isPlaying != snap.is_playing { isPlaying = snap.is_playing }
        if isLiked != snap.is_liked { isLiked = snap.is_liked }
        if isRediscovery != snap.is_rediscovery { isRediscovery = snap.is_rediscovery }
        if isGenerating != snap.is_generating { isGenerating = snap.is_generating }
        if isCrossfading != snap.is_crossfading { isCrossfading = snap.is_crossfading }

        if forcePosition || seekToken != token || trackId != trId || abs(positionSec - snap.position_sec) >= 0.15 {
            positionSec = snap.position_sec
        }
        if seekToken != token { seekToken = token }
        if trackId != trId { trackId = trId }
        if durationSec != snap.duration_sec {
            durationSec = snap.duration_sec
        }
        if abs(currentBpm - snap.current_bpm) >= 0.5 {
            currentBpm = snap.current_bpm
        }
        if abs(outputLufs - snap.output_lufs) >= 0.2 {
            outputLufs = snap.output_lufs
        }
        if abs(volume - snap.volume) >= 0.01 {
            volume = snap.volume
        }

        if cacheUsedBytes != snap.cache_used_bytes { cacheUsedBytes = snap.cache_used_bytes }
        if cacheRawEquivalentBytes != snap.cache_raw_equivalent_bytes {
            cacheRawEquivalentBytes = snap.cache_raw_equivalent_bytes
        }
        if cacheBudgetBytes != snap.cache_budget_bytes { cacheBudgetBytes = snap.cache_budget_bytes }
        if minCacheBudgetBytes != snap.min_cache_budget_bytes {
            minCacheBudgetBytes = snap.min_cache_budget_bytes
        }
        if cachedTracksCount != snap.cached_tracks_count {
            cachedTracksCount = snap.cached_tracks_count
        }
        if likedTracksCount != snap.liked_tracks_count {
            likedTracksCount = snap.liked_tracks_count
            refreshLikedTracks()
        }
        if stationReadyTracks != snap.station_ready_tracks {
            stationReadyTracks = snap.station_ready_tracks
        }

        if stationId != stId { stationId = stId }

        let stName = Self.decodeCString(snap.station_name)
        if !stName.isEmpty && stationName != stName { stationName = stName }

        let stSub = Self.decodeCString(snap.station_subtitle)
        if !stSub.isEmpty && stationSubtitle != stSub { stationSubtitle = stSub }

        let trKey = Self.decodeCString(snap.track_keyscale)
        if trackKeyscale != trKey { trackKeyscale = trKey }

        let stText = Self.decodeCString(snap.status_text)
        if !stText.isEmpty && statusText != stText { statusText = stText }
    }

    private static func decodeCString<T>(_ tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
                String(cString: cPtr)
            }
        }
    }

    private static func decodeFloatTuple<T>(_ tuple: T, count: Int) -> [Float] {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: Float.self, capacity: count) { fPtr in
                Array(UnsafeBufferPointer(start: fPtr, count: count))
            }
        }
    }

    private static func decodeFloat3<T>(_ tuple: T) -> SIMD3<Float> {
        let arr = decodeFloatTuple(tuple, count: 3)
        return SIMD3<Float>(arr[0], arr[1], arr[2])
    }

    /// Populates realistic playback/library showcase telemetry for deterministic UI snapshot verification.
    public func applyPreviewShowcaseState(
        keyscale: String,
        bpm: Float,
        position: Float,
        duration: Float,
        mode: PlaybackModeState,
        liked: Bool,
        rediscovery: Bool,
        status: String,
        likedItems: [LikedTrackItem] = [],
        usedMB: Double = 142.8,
        rawMB: Double = 396.4,
        cachedCount: UInt32 = 24,
        readyCount: UInt32 = 2
    ) {
        pollTimer?.invalidate()
        trackId = likedItems.first?.id ?? "preview_track_01"
        trackKeyscale = keyscale
        currentBpm = bpm
        outputLufs = -16.0
        positionSec = position
        durationSec = duration
        playbackMode = mode
        seekToken = mode == .playingCached ? 1 : 0
        isPlaying = true
        isLiked = liked
        isRediscovery = rediscovery
        statusText = status
        likedTracks = likedItems
        likedTracksCount = UInt32(likedItems.count)
        cacheUsedBytes = UInt64(usedMB * 1024.0 * 1024.0)
        cacheRawEquivalentBytes = UInt64(rawMB * 1024.0 * 1024.0)
        cachedTracksCount = cachedCount
        stationReadyTracks = readyCount
    }
}
