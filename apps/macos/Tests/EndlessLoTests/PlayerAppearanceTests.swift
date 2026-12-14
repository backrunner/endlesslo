import simd
import AppKit
@testable import EndlessLoUI
import SwiftUI
import XCTest

final class PlayerAppearanceTests: XCTestCase {
    @MainActor
    func testRecordIsAMonochromeMenuBarTemplate() throws {
        _ = NSApplication.shared
        let glyph = WindowAndTrayController.makeTrayGlyphImage()
        XCTAssertTrue(glyph.isTemplate)
        XCTAssertEqual(glyph.size, NSSize(width: 18, height: 18))
        for scale: CGFloat in [1, 2] {
            let renderer = ImageRenderer(content: Image(nsImage: glyph)
                .renderingMode(.template).foregroundStyle(.black))
            renderer.scale = scale
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let center = bitmap.pixelsWide / 2
            func alpha(_ offset: Int) throws -> CGFloat {
                try XCTUnwrap(bitmap.colorAt(x: center, y: center + Int(scale) * offset)).alphaComponent
            }
            XCTAssertEqual(bitmap.pixelsWide, Int(scale) * 18)
            XCTAssertLessThan(try alpha(8), 0.1)
            XCTAssertGreaterThan(try alpha(4), 0.9)
            XCTAssertLessThan(try alpha(1), 0.1)
            XCTAssertGreaterThan(try alpha(0), 0.6)

            guard let path = ProcessInfo.processInfo.environment["ENDLESSLO_SNAPSHOT_DIR"], !path.isEmpty else { continue }
            let out = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let strip = HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { dark in
                    HStack(spacing: 14) {
                        Image(systemName: "headphones")
                        Image(nsImage: glyph).renderingMode(.template)
                        Image(systemName: "wifi")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(dark ? Color.white : Color.black)
                    .frame(width: 116, height: 28)
                    .background(Color(white: dark ? 0.15 : 0.93))
                }
            }
            let preview = ImageRenderer(content: strip)
            preview.scale = scale
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(preview.cgImage))
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("menu-bar-\(Int(scale))x.png"))
        }
    }

    func testTrackVariationIsStableAndUsesSeedForSuno() {
        let a = FluidMotion.trackVariation(id: "local-a", seed: 42)
        let b = FluidMotion.trackVariation(id: "local-b", seed: 42)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, FluidMotion.trackVariation(id: "local-a", seed: 42))
        XCTAssertEqual(FluidMotion.trackVariation(id: "", seed: 0), .zero)
        XCTAssertNotEqual(FluidMotion.trackVariation(id: "", seed: 42),
                          FluidMotion.trackVariation(id: "", seed: 43))
        let live = ShaderLiveState()
        func play(_ id: String, paused: Bool = false) {
            live.update(primary: .zero, secondary: .zero, accent: .zero, energies: .zero,
                        bands: [], isPlaying: !paused, trackID: id, trackSeed: 42)
        }
        play("local-a")
        XCTAssertEqual(live.renderFrame(at: 0, veiled: false).1.variation, a)
        play("local-a", paused: true)
        XCTAssertEqual(live.renderFrame(at: 1, veiled: true).1.variation, a)
        play("local-b")
        var frame = live.renderFrame(at: 1.016, veiled: false).1
        XCTAssertLessThan(simd_distance(frame.variation, a), 0.003)
        for i in 1...420 {
            frame = live.renderFrame(at: 1.016 + Double(i) / 60, veiled: false).1
        }
        XCTAssertLessThan(simd_distance(frame.variation, b), 0.004)
        let reopened = live.renderFrame(at: 99, veiled: false).1
        XCTAssertLessThan(reopened.flowTime - frame.flowTime, 0.004)
    }
}
