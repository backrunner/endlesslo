import AppKit
import EndlessLoCore
@testable import EndlessLoUI
import Foundation
import Metal
import SwiftUI
import XCTest
import simd

final class EndlessLoTests: XCTestCase {
    @MainActor
    func testViewModelStationsAndCacheMinimumLimit() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EndlessLoSwiftTests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let vm = RadioViewModel(
            dataDirectory: tmpDir.path,
            modelsDirectory: "__disable_mlx__"
        )
        defer {
            vm.shutdown()
        }

        XCTAssertEqual(vm.stations.count, 12)
        let expectedNames = [
            "深夜自习", "雨夜爵士", "霓虹漫游", "竹林茶室", "海风午后", "星尘冥想",
            "暖炉木屋", "书房弦音", "梦泡微光", "像素小镇", "秘境竖琴", "晚安柔琴",
        ]
        XCTAssertEqual(vm.stations.map(\.name), expectedNames)
        for name in vm.stations.map(\.name) {
            XCTAssertEqual(name.count, 4, "Station \(name) must have 4 characters")
        }

        vm.selectStation(3) // 竹林茶室
        XCTAssertEqual(vm.stationIndex, 3)
        XCTAssertEqual(vm.stationName, "竹林茶室")

        vm.selectStation(11) // 晚安柔琴
        XCTAssertEqual(vm.stationIndex, 11)
        XCTAssertEqual(vm.stationName, "晚安柔琴")

        vm.stepStation(by: 1) // wrap around to 0
        XCTAssertEqual(vm.stationIndex, 0)
        vm.stepStation(by: -1) // wrap back to 11
        XCTAssertEqual(vm.stationIndex, 11)

        // Verify all 12 top-row shortcuts (1–9, 0, -, = and JIS physical keyCode 24)
        for (idx, key) in StationShortcut.keys.enumerated() {
            XCTAssertEqual(StationShortcut.label(for: idx), key)
            XCTAssertEqual(
                StationShortcut.stationIndex(characters: key, keyCode: 0, stationCount: vm.stations.count),
                idx
            )
        }
        XCTAssertEqual(
            StationShortcut.stationIndex(characters: "^", keyCode: 24, stationCount: vm.stations.count),
            11
        )
        XCTAssertNil(StationShortcut.stationIndex(characters: "x", keyCode: 7, stationCount: vm.stations.count))

        vm.setCacheBudgetMiB(64.0)
        XCTAssertEqual(vm.cacheBudgetMiB, 256.0, accuracy: 0.5)

        vm.setCacheBudgetMiB(1536.0)
        XCTAssertEqual(vm.cacheBudgetMiB, 1536.0, accuracy: 0.5)

        vm.updateVolume(0.65)
        XCTAssertEqual(vm.volume, 0.65, accuracy: 0.02)

        // Verify multilingual detection & live switching across zh, ja, en, ko
        XCTAssertEqual(AppLanguage.detectFromSystem(preferredLanguages: ["zh-Hans-CN"]), .zh)
        XCTAssertEqual(AppLanguage.detectFromSystem(preferredLanguages: ["ja-JP"]), .ja)
        XCTAssertEqual(AppLanguage.detectFromSystem(preferredLanguages: ["ko-KR"]), .ko)
        XCTAssertEqual(AppLanguage.detectFromSystem(preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(AppLanguage.detectFromSystem(preferredLanguages: ["de-DE"]), .en)

        for lang in AppLanguage.allCases {
            for st in vm.stations {
                let localized = EndlessLoL10n.stationName(id: st.id, lang: lang)
                XCTAssertFalse(localized.isEmpty)
                if lang.isCJKOrHangulFourCharStation {
                    XCTAssertEqual(
                        localized.count,
                        4,
                        "Station \(st.id) in \(lang.rawValue) ('\(localized)') must be 4 characters"
                    )
                }
            }
        }

        vm.selectStation(2) // neon_drift
        vm.setLanguagePreference(.ja)
        XCTAssertEqual(vm.localizedStationName, "夜間飛行")
        vm.setLanguagePreference(.en)
        XCTAssertEqual(vm.localizedStationName, "Neon Drift")
        vm.setLanguagePreference(.ko)
        XCTAssertEqual(vm.localizedStationName, "네온유영")
        vm.setLanguagePreference(.zh)
        XCTAssertEqual(vm.localizedStationName, "霓虹漫游")
    }

    func testFluidMotionIgnoresBeatsAndEasesSustainedChanges() {
        var quiet = FluidMotion()
        var pulse = FluidMotion()
        for frame in 0..<600 {
            quiet.advance(seconds: 1.0 / 60, playing: true, veiled: false, energy: 0)
            pulse.advance(seconds: 1.0 / 60, playing: true, veiled: false, energy: frame % 48 < 3 ? 1 : 0)
            XCTAssertEqual(quiet.flowTime, pulse.flowTime)
            XCTAssertLessThan(pulse.level, 0.075)
        }
        var slow = FluidMotion()
        var fast = FluidMotion()
        for _ in 0..<300 {
            slow.advance(seconds: 1.0 / 30, playing: true, veiled: false, energy: 1)
        }
        for _ in 0..<1200 {
            fast.advance(seconds: 1.0 / 120, playing: true, veiled: false, energy: 1)
        }
        XCTAssertGreaterThan(slow.level, 0.9)
        XCTAssertEqual(slow.level, fast.level, accuracy: 0.002)
        XCTAssertEqual(slow.flowTime, fast.flowTime, accuracy: 0.002)
        let prior = fast.flowTime
        fast.advance(seconds: 6, playing: false, veiled: true, energy: 0)
        XCTAssertLessThan(fast.flowTime - prior, 0.004)
    }

    func testFluidGeometryDoesNotReactToBassOrSpectrum() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let silent = try renderFluid(device: device, width: 320, height: 320, flowTime: 6, transient: 0).1
        let loud = try renderFluid(device: device, width: 320, height: 320, flowTime: 6, transient: 1).1
        XCTAssertTrue(CFEqual(silent, loud))
    }

    func testTrackChangeAltersMetalFieldAtTheSameInstant() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        func pixels(_ id: String) throws -> CFData {
            let variation = FluidMotion.trackVariation(id: id, seed: 42)
            return try renderFluid(device: device, width: 320, height: 320, flowTime: 6, variation: variation).1
        }
        let a = try pixels("local-a")
        let b = try pixels("local-b")
        XCTAssertTrue(CFEqual(a, try pixels("local-a")))
        let left = CFDataGetBytePtr(a)!
        let right = CFDataGetBytePtr(b)!
        var changed = 0
        for i in stride(from: 0, to: 320 * 160 * 4, by: 4) {
            if (0..<3).contains(where: { abs(Int(left[i + $0]) - Int(right[i + $0])) > 12 }) {
                changed += 1
            }
        }
        XCTAssertGreaterThan(changed, 320 * 160 / 4)
    }

    private func renderFluid(
        device: MTLDevice,
        width: Int,
        height: Int,
        flowTime: Float,
        playFactor: Float = 1.0,
        veil: Float = 0.0,
        transient: Float = 0.55,
        variation: SIMD4<Float> = .zero,
        station: StationItem? = nil
    ) throws -> (CGImage, CFData) {
        let uniforms = FluidUniforms(
            resolution: SIMD2<Float>(Float(width), Float(height)),
            flowTime: flowTime,
            playFactor: playFactor,
            cornerRadiusPx: 33.0,
            veil: veil,
            colorPrimary: SIMD3<Float>(station?.color_primary ?? [0.07, 0.09, 0.20]),
            colorSecondary: SIMD3<Float>(station?.color_secondary ?? [0.90, 0.56, 0.24]),
            colorAccent: SIMD3<Float>(station?.color_accent ?? [0.42, 0.30, 0.64]),
            energies: SIMD4<Float>(transient, transient, transient, 0.46),
            bands: [Float](repeating: transient, count: 16),
            variation: variation
        )
        let image = try FluidShaderLibrary.renderOffscreenCGImage(
            device: device,
            pixelSize: CGSize(width: width, height: height),
            uniforms: uniforms
        )
        guard let data = image.dataProvider?.data else {
            throw XCTSkip("Missing pixel data")
        }
        return (image, data)
    }

    /// Mean Rec. 709 luma (0…1) over a rectangle of a BGRA image.
    private func meanLuma(_ data: CFData, width: Int, x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let ptr = CFDataGetBytePtr(data)!
        var sum = 0.0
        var n = 0.0
        for y in stride(from: y0, to: y1, by: 2) {
            for x in stride(from: x0, to: x1, by: 2) {
                let o = (y * width + x) * 4
                sum += 0.0722 * Double(ptr[o]) + 0.7152 * Double(ptr[o + 1]) + 0.2126 * Double(ptr[o + 2])
                n += 1
            }
        }
        return sum / max(n, 1) / 255.0
    }

    func testTrackLightingAcrossStationPalettes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let json = try XCTUnwrap(endlesslo_get_stations_json(nil))
        defer { endlesslo_free_string(json) }
        let stations = try JSONDecoder().decode([StationItem].self, from: Data(String(cString: json).utf8))
        XCTAssertFalse(stations.isEmpty)
        for station in stations {
            for seed: UInt64 in 1...6 {
                let variation = FluidMotion.trackVariation(id: "\(station.id)_\(seed)", seed: seed)
                let (_, data) = try renderFluid(device: device, width: 200, height: 200,
                                                flowTime: Float(seed - 1) * 9.25,
                                                variation: variation, station: station)
                let top = meanLuma(data, width: 200, x0: 10, y0: 12, x1: 190, y1: 75)
                let bottom = meanLuma(data, width: 200, x0: 10, y0: 100, x1: 190, y1: 190)
                XCTAssertGreaterThan(top, 0.10, "\(station.id) track \(seed)")
                XCTAssertLessThan(bottom, 0.20, "\(station.id) track \(seed)")
            }
        }
    }

    func testFluidShaderFillsWindowWithTransparentCorners() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }
        let (image, data) = try renderFluid(device: device, width: 400, height: 400, flowTime: 8.5)
        XCTAssertEqual(image.width, 400)
        XCTAssertEqual(image.height, 400)
        let ptr = CFDataGetBytePtr(data)!
        func alpha(_ x: Int, _ y: Int) -> Int { Int(ptr[(y * 400 + x) * 4 + 3]) }

        // Outside the rounded silhouette the layer is fully transparent: no square bleed.
        XCTAssertEqual(alpha(0, 0), 0)
        XCTAssertEqual(alpha(399, 399), 0)
        // The field is full-window: opaque at the centre, along every edge, and under the controls.
        for (x, y) in [(200, 200), (200, 2), (2, 200), (397, 200), (200, 397), (60, 340), (340, 60)] {
            XCTAssertEqual(alpha(x, y), 255, "Fluid must cover (\(x), \(y))")
        }
    }

    func testFluidStaysDeepUnderComponentsAndMovesOverTime() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }
        // Sweep well past one pass of the slow noise: the field must hold up at every moment,
        // not only at a few hand-picked ones.
        var upperSum = 0.0
        var upperMin = 1.0
        var lowerMax = 0.0
        var frames: [CFData] = []
        let times: [Float] = stride(from: Float(0.0), through: 120.0, by: 3.0).map { $0 }
        for t in times {
            let (_, data) = try renderFluid(device: device, width: 400, height: 400, flowTime: t)
            frames.append(data)
            let upper = meanLuma(data, width: 400, x0: 20, y0: 24, x1: 380, y1: 150)
            // Station, track and controls occupy the lower half of the window.
            let lower = meanLuma(data, width: 400, x0: 20, y0: 200, x1: 380, y1: 380)
            if ProcessInfo.processInfo.environment["ENDLESSLO_PRINT_LUMA"] != nil {
                print(String(format: "luma t=%5.1f upper=%.3f lower=%.3f", t, upper, lower))
            }
            upperSum += upper
            upperMin = min(upperMin, upper)
            lowerMax = max(lowerMax, lower)
        }
        // The lower field carries white type with no plate behind it, so it must stay deep.
        XCTAssertLessThan(lowerMax, 0.20, "Lower field too bright for unbacked white type")
        // …while the upper field is where the fluid is allowed to glow,
        XCTAssertGreaterThan(upperSum / Double(times.count), lowerMax * 0.9)
        // and it never empties out: the gas is always present somewhere up there.
        XCTAssertGreaterThan(upperMin, 0.10, "Upper field went empty")

        // It is an animation: successive frames differ substantially.
        let a = CFDataGetBytePtr(frames[0])!
        let b = CFDataGetBytePtr(frames[3])!
        var changed = 0
        for i in stride(from: 0, to: 400 * 400 * 4, by: 16) where abs(Int(a[i + 1]) - Int(b[i + 1])) > 6 {
            changed += 1
        }
        XCTAssertGreaterThan(changed, 400 * 400 / 4 / 5, "Fluid should visibly move between frames")

        // Behind the library sheet the field calms: darker overall than the open field.
        let (_, open) = try renderFluid(device: device, width: 400, height: 400, flowTime: 9.0)
        let (_, veiled) = try renderFluid(device: device, width: 400, height: 400, flowTime: 9.0, veil: 1.0)
        XCTAssertLessThan(
            meanLuma(veiled, width: 400, x0: 20, y0: 20, x1: 380, y1: 380),
            meanLuma(open, width: 400, x0: 20, y0: 20, x1: 380, y1: 380) * 0.6
        )
    }

    @MainActor
    func testSurfaceGeometry() {
        for size in [WindowAndTrayController.trayPanelSize, WindowAndTrayController.standaloneWindowSize] {
            // Small and square: the content takes about half the height, the fluid the rest.
            XCTAssertEqual(size.width, size.height)
            XCTAssertLessThanOrEqual(size.width, 340)
        }
        XCTAssertGreaterThanOrEqual(PlayerSurfaceView.cornerRadius(for: .standaloneWindow), 24)
        XCTAssertGreaterThanOrEqual(PlayerSurfaceView.cornerRadius(for: .trayPopover), 20)
    }

    func testUntitledFavoritesDecodeOldAndNewMetadata() throws {
        let old = #"{"id":"old","station_id":"study_desk","station_name":"深夜自习","title":"legacy","seed":4,"bpm":72,"keyscale":"F major","duration_sec":59.9,"play_count":1}"#
        let current = #"{"id":"new","station_id":"study_desk","station_name":"深夜自习","created_at":1750000000,"bpm":72,"keyscale":"F major","duration_sec":154.1,"play_count":2}"#
        let decoder = JSONDecoder()
        let clip = try decoder.decode(LikedTrackItem.self, from: Data(old.utf8))
        let song = try decoder.decode(LikedTrackItem.self, from: Data(current.utf8))
        XCTAssertEqual(clip.durationLabel, "1:00")
        XCTAssertNil(clip.created_at)
        XCTAssertEqual(song.durationLabel, "2:34")
        XCTAssertEqual(song.created_at, 1750000000)
        let data = try JSONEncoder().encode(clip)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("legacy"))
    }

    @MainActor
    func testRenderRetinaUISnapshotsForVisualAudit() throws {
        guard let outDirEnv = ProcessInfo.processInfo.environment["ENDLESSLO_SNAPSHOT_DIR"],
              !outDirEnv.isEmpty,
              let device = MTLCreateSystemDefaultDevice()
        else {
            return
        }

        let outDir = URL(fileURLWithPath: outDirEnv)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EndlessLoSnap_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vm = RadioViewModel(
            dataDirectory: tmpDir.path,
            modelsDirectory: "__disable_mlx__"
        )
        defer { vm.shutdown() }

        let sampleLiked: [LikedTrackItem] = [
            LikedTrackItem(
                id: "study_desk_01",
                station_id: "study_desk",
                station_name: "深夜自习",
                created_at: 1784516700,
                bpm: 72,
                keyscale: "F major",
                duration_sec: 160,
                play_count: 5
            ),
            LikedTrackItem(
                id: "rainy_jazz_02",
                station_id: "rainy_jazz",
                station_name: "雨夜爵士",
                created_at: 1784510520,
                bpm: 68,
                keyscale: "Ab major",
                duration_sec: 145,
                play_count: 3
            ),
            LikedTrackItem(
                id: "study_desk_03",
                station_id: "study_desk",
                station_name: "深夜自习",
                created_at: 1784432760,
                bpm: 72,
                keyscale: "C major",
                duration_sec: 160,
                play_count: 2
            ),
        ]

        func renderCompositePNG(
            filename: String,
            langPref: LanguagePreference = .zh,
            stationIdx: Int,
            mode: RadioViewModel.PresentationSurface,
            keyscale: String,
            bpm: Float,
            pos: Float,
            dur: Float,
            playMode: PlaybackModeState,
            liked: Bool,
            rediscovery: Bool,
            status: String,
            drawerOpen: Bool = false,
            stationsSheet: Bool = false,
            settings: Bool = false,
            revealed: Bool = true,
            trackSeed: UInt64 = 1,
            timeSec: Float
        ) throws {
            vm.setLanguagePreference(langPref)
            vm.selectStation(stationIdx)
            let st = vm.stations[stationIdx]
            vm.applyPreviewShowcaseState(
                keyscale: keyscale,
                bpm: bpm,
                position: pos,
                duration: dur,
                mode: playMode,
                liked: liked,
                rediscovery: rediscovery,
                status: status,
                likedItems: sampleLiked
            )
            vm.drawer = settings ? .settings : (stationsSheet ? .stations : (drawerOpen ? .library : nil))

            let size = mode == .standaloneWindow
                ? WindowAndTrayController.standaloneWindowSize
                : WindowAndTrayController.trayPanelSize
            let cornerR = PlayerSurfaceView.cornerRadius(for: mode)
            let scale: CGFloat = 2.0
            let pxSize = CGSize(width: size.width * scale, height: size.height * scale)

            let uniforms = FluidUniforms(
                resolution: SIMD2<Float>(Float(pxSize.width), Float(pxSize.height)),
                flowTime: timeSec,
                playFactor: 1.0,
                cornerRadiusPx: Float(cornerR * scale),
                veil: vm.isDrawerOpen ? 1.0 : 0.0,
                colorPrimary: SIMD3<Float>(st.color_primary[0], st.color_primary[1], st.color_primary[2]),
                colorSecondary: SIMD3<Float>(st.color_secondary[0], st.color_secondary[1], st.color_secondary[2]),
                colorAccent: SIMD3<Float>(st.color_accent[0], st.color_accent[1], st.color_accent[2]),
                energies: SIMD4<Float>(0.62, 0.48, 0.36, 0.54),
                bands: [0.74, 0.66, 0.58, 0.52, 0.46, 0.56, 0.42, 0.36, 0.38, 0.32, 0.28, 0.24, 0.22, 0.18, 0.15, 0.12],
                variation: playMode == .ambientBridge ? .zero :
                    FluidMotion.trackVariation(id: "\(st.id)_\(trackSeed)", seed: trackSeed)
            )
            let bgCG = try FluidShaderLibrary.renderOffscreenCGImage(
                device: device,
                pixelSize: pxSize,
                uniforms: uniforms
            )

            let surface = ZStack {
                Image(decorative: bgCG, scale: scale, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                PlayerSurfaceView(
                    viewModel: vm,
                    surfaceMode: mode,
                    isSnapshotCapture: true,
                    revealControls: revealed,
                    onSwitchMode: {},
                    onTogglePin: {},
                    onCloseSurface: {},
                    onQuitApp: {}
                )
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)

            // The README shows the player on transparent backgrounds. The library's
            // AppKit scroll view still needs the NSHostingView capture below.
            if !drawerOpen && ProcessInfo.processInfo.environment["ENDLESSLO_SNAPSHOT_STYLE"] == "transparent" {
                let renderer = ImageRenderer(content: surface.environment(\.displayScale, scale))
                renderer.scale = scale
                let image = try XCTUnwrap(renderer.cgImage)
                let bitmap = NSBitmapImageRep(cgImage: image)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: outDir.appendingPathComponent(filename))
                return
            }

            let pad: CGFloat = 24
            let canvasView = ZStack {
                // Neutral desk behind the card so its edge and shadow can be judged.
                Color(red: 0.115, green: 0.118, blue: 0.125)
                surface
                    .compositingGroup()
                    .shadow(color: Color.black.opacity(0.55), radius: 20, x: 0, y: 12)
            }
            .frame(width: size.width + pad * 2, height: size.height + pad * 2)

            let hostView = NSHostingView(rootView: canvasView)
            let canvasSize = NSSize(width: size.width + pad * 2, height: size.height + pad * 2)
            hostView.frame = NSRect(origin: .zero, size: canvasSize)
            hostView.appearance = NSAppearance(named: .darkAqua)
            hostView.layoutSubtreeIfNeeded()

            guard let rep = hostView.bitmapImageRepForCachingDisplay(in: hostView.bounds) else {
                XCTFail("Failed to allocate bitmapImageRep for \(filename)")
                return
            }
            hostView.cacheDisplay(in: hostView.bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try pngData.write(to: outDir.appendingPathComponent(filename))
        }

        try renderCompositePNG(
            filename: "01_standalone_study_desk.png",
            stationIdx: 0,
            mode: .standaloneWindow,
            keyscale: "F major",
            bpm: 72,
            pos: 70,
            dur: 160,
            playMode: .playingCached,
            liked: true,
            rediscovery: false,
            status: "深夜自习 · 正在播放",
            timeSec: 12.4
        )
        try renderCompositePNG(
            filename: "02_tray_neon_drift.png",
            stationIdx: 2,
            mode: .trayPopover,
            keyscale: "A minor",
            bpm: 78,
            pos: 47,
            dur: 145,
            playMode: .playingCached,
            liked: true,
            rediscovery: true,
            status: "霓虹漫游 · 跨日重现",
            timeSec: 27.8
        )
        try renderCompositePNG(
            filename: "03_standalone_bamboo_tea_rest.png",
            stationIdx: 3,
            mode: .standaloneWindow,
            keyscale: "D major",
            bpm: 64,
            pos: 35,
            dur: 130,
            playMode: .streamingLive,
            liked: false,
            rediscovery: false,
            status: "竹林茶室 · 实时流式播放",
            revealed: false,
            timeSec: 41.2
        )
        try renderCompositePNG(
            filename: "04_library.png",
            stationIdx: 1,
            mode: .standaloneWindow,
            keyscale: "Ab major",
            bpm: 68,
            pos: 55,
            dur: 145,
            playMode: .playingCached,
            liked: true,
            rediscovery: false,
            status: "雨夜爵士 · 正在播放",
            drawerOpen: true,
            timeSec: 19.5
        )
        try renderCompositePNG(
            filename: "05_library_ocean.png",
            langPref: .zh,
            stationIdx: 4,
            mode: .standaloneWindow,
            keyscale: "G major",
            bpm: 75,
            pos: 77,
            dur: 155,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "海风午后 · 正在播放",
            drawerOpen: true,
            timeSec: 33.1
        )
        try renderCompositePNG(
            filename: "06_i18n_ja_main.png",
            langPref: .ja,
            stationIdx: 1,
            mode: .standaloneWindow,
            keyscale: "Ab major",
            bpm: 68,
            pos: 60,
            dur: 145,
            playMode: .playingCached,
            liked: true,
            rediscovery: true,
            status: "",
            timeSec: 18.2
        )
        try renderCompositePNG(
            filename: "07_i18n_en_main.png",
            langPref: .en,
            stationIdx: 2,
            mode: .standaloneWindow,
            keyscale: "A minor",
            bpm: 78,
            pos: 47,
            dur: 145,
            playMode: .streamingLive,
            liked: true,
            rediscovery: false,
            status: "",
            timeSec: 27.8
        )
        try renderCompositePNG(
            filename: "08_i18n_ko_main.png",
            langPref: .ko,
            stationIdx: 5,
            mode: .trayPopover,
            keyscale: "C major",
            bpm: 60,
            pos: 87,
            dur: 175,
            playMode: .playingCached,
            liked: true,
            rediscovery: false,
            status: "",
            timeSec: 44.6
        )
        try renderCompositePNG(
            filename: "09_i18n_en_library.png",
            langPref: .en,
            stationIdx: 4,
            mode: .trayPopover,
            keyscale: "G major",
            bpm: 75,
            pos: 77,
            dur: 155,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "",
            drawerOpen: true,
            timeSec: 33.1
        )
        try renderCompositePNG(
            filename: "10_tray_stardust_ja_rest.png",
            langPref: .ja,
            stationIdx: 5,
            mode: .trayPopover,
            keyscale: "C major",
            bpm: 60,
            pos: 87,
            dur: 175,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "",
            revealed: false,
            timeSec: 44.6
        )
        try renderCompositePNG(
            filename: "11_tray_ko_library.png",
            langPref: .ko,
            stationIdx: 0,
            mode: .trayPopover,
            keyscale: "F major",
            bpm: 72,
            pos: 77,
            dur: 160,
            playMode: .playingCached,
            liked: true,
            rediscovery: false,
            status: "",
            drawerOpen: true,
            timeSec: 19.5
        )
        try renderCompositePNG(
            filename: "12_tray_stations_zh.png",
            langPref: .zh,
            stationIdx: 6,
            mode: .trayPopover,
            keyscale: "G major",
            bpm: 68,
            pos: 52,
            dur: 150,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "",
            stationsSheet: true,
            timeSec: 15.2
        )
        try renderCompositePNG(
            filename: "13_tray_stations_en.png",
            langPref: .en,
            stationIdx: 9,
            mode: .trayPopover,
            keyscale: "C major",
            bpm: 72,
            pos: 40,
            dur: 145,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "",
            stationsSheet: true,
            timeSec: 22.0
        )
        try renderCompositePNG(
            filename: "14_standalone_cabin_folk.png",
            langPref: .zh,
            stationIdx: 6,
            mode: .standaloneWindow,
            keyscale: "G major",
            bpm: 68,
            pos: 64,
            dur: 152,
            playMode: .playingCached,
            liked: true,
            rediscovery: false,
            status: "",
            revealed: true,
            timeSec: 16.8
        )
        try renderCompositePNG(
            filename: "15_standalone_dream_haze_rest.png",
            langPref: .zh,
            stationIdx: 8,
            mode: .standaloneWindow,
            keyscale: "E major",
            bpm: 69,
            pos: 48,
            dur: 150,
            playMode: .playingCached,
            liked: false,
            rediscovery: false,
            status: "",
            revealed: false,
            timeSec: 28.4
        )
        // Compare tracks at a fixed flow time and audio level.
        for seed: UInt64 in 1...3 {
            try renderCompositePNG(
                filename: "neon-track-\(seed).png", stationIdx: 2, mode: .trayPopover,
                keyscale: "A minor", bpm: 78, pos: 47, dur: 145, playMode: .playingCached,
                liked: true, rediscovery: false, status: "", trackSeed: seed, timeSec: 27.8
            )
        }
        #if DEBUG
        let fixtures: [(LanguagePreference, GenerationController.Installation, Bool)] = [
            (.zh, .missing, false), (.en, .downloading(0.63), true),
            (.ja, .ready, false), (.ko, .failed, true),
        ]
        for (language, installation, connected) in fixtures {
            vm.generation.previewSettings(installation: installation, connected: connected)
            try renderCompositePNG(
                filename: "settings_\(language.rawValue).png", langPref: language, stationIdx: 2,
                mode: .trayPopover, keyscale: "C major", bpm: 77, pos: 0, dur: 0,
                playMode: .ambientBridge, liked: false, rediscovery: false, status: "",
                settings: true, timeSec: 18.2
            )
        }
        #endif
    }
}
