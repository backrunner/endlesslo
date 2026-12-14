import AppKit
import CoreGraphics
import Metal
import MetalKit
import SwiftUI
import simd

/// Uniform payload for the fluid field fragment shader.
/// Every field is a 16-byte `SIMD4<Float>` (`float4`) so Swift and MSL agree on layout.
public struct FluidUniforms {
    /// x: widthPx, y: heightPx, z: flowTime (integrated, slows when paused), w: playFactor (0 … 1)
    public var header0: SIMD4<Float>
    /// x: cornerRadiusPx, y: veil (0 clear … 1 calmed behind the library sheet), z: wallTimeSec, w: reserved
    public var header1: SIMD4<Float>
    public var colorPrimary: SIMD4<Float>
    public var colorSecondary: SIMD4<Float>
    public var colorAccent: SIMD4<Float>
    public var energies: SIMD4<Float> // x: bass, y: mid, z: high, w: overall
    public var bands0: SIMD4<Float>
    public var bands1: SIMD4<Float>
    public var bands2: SIMD4<Float>
    public var bands3: SIMD4<Float>
    /// Signed track parameters: light position, tilt, accent balance and scale.
    public var variation: SIMD4<Float>

    public init(
        resolution: SIMD2<Float>,
        flowTime: Float,
        wallTime: Float = 0,
        playFactor: Float,
        cornerRadiusPx: Float,
        veil: Float = 0,
        colorPrimary: SIMD3<Float>,
        colorSecondary: SIMD3<Float>,
        colorAccent: SIMD3<Float>,
        energies: SIMD4<Float>,
        bands: [Float],
        variation: SIMD4<Float> = .zero
    ) {
        var b = bands
        if b.count < 16 {
            b.append(contentsOf: [Float](repeating: 0, count: 16 - b.count))
        }
        self.header0 = SIMD4<Float>(resolution.x, resolution.y, flowTime, playFactor)
        self.header1 = SIMD4<Float>(cornerRadiusPx, veil, wallTime, 0)
        self.colorPrimary = SIMD4<Float>(colorPrimary, 1.0)
        self.colorSecondary = SIMD4<Float>(colorSecondary, 1.0)
        self.colorAccent = SIMD4<Float>(colorAccent, 1.0)
        self.energies = energies
        self.variation = variation
        self.bands0 = SIMD4<Float>(b[0], b[1], b[2], b[3])
        self.bands1 = SIMD4<Float>(b[4], b[5], b[6], b[7])
        self.bands2 = SIMD4<Float>(b[8], b[9], b[10], b[11])
        self.bands3 = SIMD4<Float>(b[12], b[13], b[14], b[15])
    }
}

public enum FluidShaderLibrary {
    public static let metalSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct FluidUniforms {
        float4 header0; // x: width, y: height, z: flowTime, w: playFactor
        float4 header1; // x: cornerRadiusPx, y: veil, z: wallTime
        float4 colorPrimary;
        float4 colorSecondary;
        float4 colorAccent;
        float4 energies;
        float4 bands0;
        float4 bands1;
        float4 bands2;
        float4 bands3;
        float4 variation;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut endlesslo_fullscreen_vertex(uint vid [[vertex_id]]) {
        float2 pos = float2((vid << 1) & 2, vid & 2);
        VertexOut out;
        out.position = float4(pos * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(pos.x, 1.0 - pos.y);
        return out;
    }

    // 2D simplex noise in 0…1 (no grid-axis artefacts).
    static inline float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
    static inline float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
    static inline float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

    static inline float snoise(float2 v) {
        const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
        float2 i = floor(v + dot(v, C.yy));
        float2 x0 = v - i + dot(i, C.xx);
        float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
        float4 x12 = x0.xyxy + C.xxzz;
        x12.xy -= i1;
        i = mod289(i);
        float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
        float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
        m = m * m;
        m = m * m;
        float3 x = 2.0 * fract(p * C.www) - 1.0;
        float3 h = abs(x) - 0.5;
        float3 ox = floor(x + 0.5);
        float3 a0 = x - ox;
        m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
        float3 g;
        g.x = a0.x * x0.x + h.x * x0.y;
        g.yz = a0.yz * x12.xz + h.yz * x12.yw;
        return clamp(0.5 + 65.0 * dot(m, g), 0.0, 1.0);
    }

    static inline float fbm(float2 p, int octaves) {
        float sum = 0.0;
        float amp = 0.5;
        float norm = 0.0;
        const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
        for (int i = 0; i < octaves; ++i) {
            sum += amp * snoise(p);
            norm += amp;
            p = rot * p * 2.03 + float2(7.1, 3.9);
            amp *= 0.5;
        }
        return sum / norm;
    }

    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    // Signed distance in pixels to a continuous-corner rounded box matching macOS `.continuous`.
    static inline float sdContinuousRoundedBox(float2 fragPx, float2 halfSize, float radius) {
        float2 q = abs(fragPx) - (halfSize - radius);
        float2 m = max(q, 0.0);
        float cornerDist = pow(pow(m.x, 2.25) + pow(m.y, 2.25), 1.0 / 2.25);
        return min(max(q.x, q.y), 0.0) + cornerDist - radius;
    }

    // Gentle isotropic swell + low-frequency simplex drift: produces broad, silky
    // atmospheric currents instead of diagonal shear streaks.
    static inline float2 softWarp(float2 p, float t) {
        float2 q = p;
        q.x += 0.22 * sin(1.30 * q.y + 0.34 * t + 0.70) + 0.10 * cos(2.05 * q.y - 0.24 * t);
        q.y += 0.20 * cos(1.22 * q.x - 0.28 * t + 1.40) + 0.09 * sin(1.85 * q.x + 0.20 * t);
        float nx = snoise(q * 0.90 + float2(0.08 * t, -0.05 * t)) - 0.5;
        float ny = snoise(q * 0.90 + float2(-0.06 * t + 4.3, 0.07 * t + 2.1)) - 0.5;
        return q + 0.24 * float2(nx, ny);
    }

    // Luminance-based soft shoulder that compresses bright highlights smoothly
    // while keeping chromatic hues rich instead of desaturating to muddy grey.
    static inline float3 softToneMap(float3 c) {
        float l = max(dot(c, float3(0.2126, 0.7152, 0.0722)), 1e-5);
        float mapped = (l * (1.0 + 0.18 * l)) / (1.0 + 0.85 * l);
        float3 res = c * (mapped / l);
        // Gentle saturation lift in midtones/highlights to echo luminous dusk glass.
        float outL = dot(res, float3(0.2126, 0.7152, 0.0722));
        res = mix(float3(outL), res, 1.08);
        return clamp(res, 0.0, 1.0);
    }

    fragment float4 endlesslo_fluid_fragment(
        VertexOut in [[stage_in]],
        constant FluidUniforms &u [[buffer(0)]]
    ) {
        float2 res = max(u.header0.xy, float2(1.0));
        float t = u.header0.z;
        float play = clamp(u.header0.w, 0.0, 1.0);
        float veil = clamp(u.header1.y, 0.0, 1.0);
        float2 uv = in.uv;
        float2 fragPx = uv * res;

        // Pixel-exact window silhouette; everything outside is fully transparent.
        float cornerR = clamp(u.header1.x, 0.0, min(res.x, res.y) * 0.5);
        float sdfPx = sdContinuousRoundedBox(fragPx - res * 0.5, res * 0.5, cornerR);
        float windowAlpha = 1.0 - smoothstep(-0.85, 0.65, sdfPx);
        if (windowAlpha <= 0.001) {
            return float4(0.0);
        }

        // Only slow, global illumination responds to music. A bass transient
        // must never displace the field, bend its paths or relight a filament.
        float light = saturate(u.energies.w) * play;

        // One unit = window height; origin at the centre.
        float2 p = float2((uv.x - 0.5) * res.x / res.y, uv.y - 0.5);
        // Rotate and scale the currents about the upper field. Keep the
        // silhouette and legibility masks in window coordinates.
        float4 v = u.variation;
        float angle = 0.82 * v.y;
        float2x2 rotation = float2x2(cos(angle), sin(angle), -sin(angle), cos(angle));
        float2 pivot = float2(0.0, -0.17);
        float2 field = pivot + rotation * (p - pivot) * (1.0 + 0.24 * v.w);
        float2 w = softWarp(field, t);

        float3 pri = u.colorPrimary.rgb;
        float3 hueA = mix(u.colorSecondary.rgb, u.colorAccent.rgb, 0.50 * max(v.z, 0.0));
        float3 hueB = mix(u.colorAccent.rgb, u.colorSecondary.rgb, 0.32 * max(-v.z, 0.0));

        // 1. Chromatic deep canvas: rich dark tint of the station palette, never dead black.
        float3 deepUpper = pri * 0.78 + hueB * 0.10 + float3(0.010, 0.012, 0.022);
        float3 deepLower = pri * 0.46 + hueB * 0.05 + float3(0.007, 0.009, 0.016);
        float3 col = mix(deepUpper, deepLower, smoothstep(0.15, 0.98, uv.y));

        // 2. Smooth atmospheric mist fields carried by the flow.
        float2 current = mix(field, w, 0.52);
        float2 drift = current - float2(0.38 * v.x, -0.16);
        float mistA = fbm(drift * float2(1.12, 2.35) + float2(0.060 * t, -0.045 * t), 3);
        float mistB = fbm(w * 1.12 + float2(-0.048 * t + 3.7, 0.054 * t), 3);
        float veilNoise = fbm(w * 1.65 + v.xw * 0.40 + float2(-0.070 * t + 1.9, 0.042 * t), 3);
        float density = smoothstep(0.23, 0.77, mix(mistA, veilNoise, 0.32));

        // 3. Sculpted focal bloom (hueA) + sweeping complementary silk aura (hueB).
        //    Asymmetric orbits keep both hues visibly distinct like twilight optics.
        float2 centerA = float2(
            -0.05 + 0.36 * v.x + 0.18 * sin(0.36 * t + 0.6),
            -0.20 + 0.11 * cos(0.28 * t + 0.2)
        );
        float2 bend = float2(mistA - 0.5, mistB - 0.5) * float2(0.12, 0.26);
        float dA = length((current + bend - centerA) * float2(1.53, 1.75));
        float orbA = exp(-3.10 * dA * dA) * (0.78 + 0.36 * mistA);
        float haloA = exp(-1.45 * dA * dA) * (0.62 + 0.52 * mistA);

        float2 centerB = float2(
            0.10 - 0.32 * v.x - 0.24 * cos(0.31 * t + 1.0),
            -0.08 + 0.14 * sin(0.25 * t + 0.8)
        );
        float dB = length((current - bend - centerB) * float2(1.12, 1.32));
        float auraB = exp(-1.90 * dB * dB) * (0.72 + 0.48 * mistB);

        // Diagonal-sweeping organic aurora curve (never a flat horizontal shelf).
        float diag = field.y + 0.14 - 0.26 * field.x - 0.13 * sin(2.1 * field.x + 0.38 * t)
                   - 0.26 * (mistB - 0.5);
        float silkCurve = exp(-diag * diag * (24.0 + 12.0 * v.w))
                        * (0.55 + 0.45 * sin(1.6 * field.x - 0.30 * t + 1.2));

        // Subtle counter-flowing ribbon in the secondary hue so fluid motion reads clearly.
        float diag2 = field.y - (-0.22 - 0.22 * field.x + 0.12 * cos(1.9 * field.x - 0.32 * t) + 0.16 * (mistB - 0.5));
        float silkCurveB = exp(-diag2 * diag2 * 9.5) * (0.50 + 0.50 * cos(1.4 * field.x + 0.27 * t));

        // 4. Layered luminous blending with preserved chroma and delicate translucent folds.
        float breathe = 1.0 + 0.10 * light;
        float3 luminousCore = mix(hueA, pow(max(hueA, float3(0.001)), float3(0.56)), 0.55);

        col = mix(col, hueB * 0.86, clamp(auraB * (0.72 + 0.20 * v.z) + silkCurveB * 0.48, 0.0, 0.88));
        col = mix(col, hueA * 0.88, clamp((haloA * 0.56 + orbA * 0.52) * breathe, 0.0, 0.88));
        col += mix(hueA, hueB, 0.28) * silkCurve * (0.30 + 0.05 * light);
        col += hueB * silkCurveB * 0.22;
        col += luminousCore * pow(clamp(orbA, 0.0, 1.0), 1.85) * (0.32 + 0.05 * light);

        // Gentle sweeping silk caustics inside the upper light field (organic fluid texture).
        float upperMask = 1.0 - smoothstep(0.38, 0.86, uv.y);
        float foldPhase = 2.6 * (w.x * 0.55 + w.y * 0.85) + 2.4 * veilNoise - 0.35 * t;
        float silkFold = pow(0.5 + 0.5 * sin(foldPhase), 2.4) * smoothstep(0.28, 0.82, veilNoise);
        col += mix(hueA, hueB, 0.50) * silkFold * upperMask * 0.18;
        col *= 1.0 + upperMask * 0.70 * (density - 0.5);

        // 5. Composition: upper field carries the luminous atmosphere; lower field settles
        //    organically into deep chromatic calm so unbacked white type stays crisp.
        float organicY = uv.y + 0.06 * sin(2.2 * p.x + 0.30 * t) + 0.05 * (mistB - 0.5);
        float lower = smoothstep(0.36, 0.86, organicY);
        col = mix(col, deepLower * 0.90 + col * 0.30, lower);

        // Soft limiter in the lower field so bright drifts never form hot spots behind type.
        float lowLum = dot(col, float3(0.2126, 0.7152, 0.0722));
        col *= 1.0 / (1.0 + 7.5 * lower * max(lowLum - 0.10, 0.0));

        // Gentle, broad restraint along the top skyline so the tuner dots stay crisp without banding.
        float headerBand = 1.0 - smoothstep(0.0, 0.28, uv.y);
        col *= 1.0 / (1.0 + 1.1 * headerBand * max(lowLum - 0.30, 0.0));
        col *= mix(0.88, 1.0, smoothstep(0.0, 0.26, uv.y));

        // Soft photographic vignette without crushing corners to dead black.
        float vig = 1.0 - smoothstep(0.26, 1.14, length((uv - float2(0.5, 0.38)) * float2(1.16, 1.0)));
        col *= mix(0.76, 1.0, vig);

        // Paused: the fluid settles and dims gently.
        col *= mix(0.64, 1.0, play);

        // Behind the library / settings sheet: calmed and deepened so lists stay legible.
        float3 calm = deepLower * 0.56 + hueA * 0.024;
        col = mix(col, calm + (col - calm) * 0.22, veil);
        col *= mix(1.0, 0.56, veil);

        col = softToneMap(col * 1.08);

        // Subtle fixed film grain keeps dark gradients band-free and softly tactile.
        float grain = hash21(fragPx) - 0.5;
        col = clamp(col + grain * (1.45 / 255.0), 0.0, 1.0);

        return float4(col * windowAlpha, windowAlpha);
    }
    """#

    public static func makePipeline(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: metalSource, options: MTLCompileOptions())
        guard let vfn = library.makeFunction(name: "endlesslo_fullscreen_vertex"),
              let ffn = library.makeFunction(name: "endlesslo_fluid_fragment")
        else {
            throw NSError(
                domain: "EndlessLoMetal",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Missing Metal entrypoints"]
            )
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "EndlessLo.FluidFieldPipeline"
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = pixelFormat
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    /// Renders the fluid shader offscreen to a `CGImage` (used by tests and UI snapshots).
    public static func renderOffscreenCGImage(
        device: MTLDevice,
        pixelSize: CGSize,
        uniforms: FluidUniforms
    ) throws -> CGImage {
        let width = max(Int(pixelSize.width), 16)
        let height = max(Int(pixelSize.height), 16)
        let pipeline = try makePipeline(device: device, pixelFormat: .bgra8Unorm)
        guard let queue = device.makeCommandQueue() else {
            throw NSError(domain: "EndlessLoMetal", code: -2)
        }

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: texDesc),
              let cmdBuf = queue.makeCommandBuffer()
        else {
            throw NSError(domain: "EndlessLoMetal", code: -3)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else {
            throw NSError(domain: "EndlessLoMetal", code: -4)
        }
        var u = uniforms
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<FluidUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let bytesPerRow = width * 4
        var rawBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(
            &rawBytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rawBytes) as CFData),
              let cgImg = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              )
        else {
            throw NSError(domain: "EndlessLoMetal", code: -5)
        }
        return cgImg
    }
}

/// One clock for the flow. Input levels only affect a slow light envelope.
/// Time constants are in seconds, independent of display refresh rate.
struct FluidMotion {
    private(set) var flowTime: Double
    private(set) var playFactor: Float = 0
    private(set) var veil: Float = 0
    private(set) var level: Float = 0
    private var average: Float = 0
    private(set) var variation: SIMD4<Float>
    private var variationTarget: SIMD4<Float>

    init(flowTime: Double = 0, variation: SIMD4<Float> = .zero) {
        self.flowTime = flowTime
        self.variation = variation
        self.variationTarget = variation
    }

    /// Use a stable hash for replays. Suno decks carry a seed but no library ID.
    static func trackVariation(id: String, seed: UInt64) -> SIMD4<Float> {
        guard !id.isEmpty || seed != 0 else { return .zero }
        var bits = id.utf8.reduce(seed ^ 0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        // SplitMix64 finalizer distributes even neighbouring seeds across all four lanes.
        bits = (bits ^ (bits >> 30)) &* 0xbf58476d1ce4e5b9
        bits = (bits ^ (bits >> 27)) &* 0x94d049bb133111eb
        bits ^= bits >> 31
        func signed(_ shift: Int) -> Float { Float((bits >> shift) & 0xffff) / 32767.5 - 1 }
        return SIMD4(signed(0), signed(16), signed(32), signed(48))
    }

    mutating func advance(seconds: Double, playing: Bool, veiled: Bool, energy: Float,
                          variation targetVariation: SIMD4<Float> = .zero) {
        // Do not catch up after an occluded window or a stalled GPU frame.
        let dt = min(max(seconds, 0), 1.0 / 24.0)
        func ease(_ seconds: Double) -> Float { Float(-expm1(-dt / seconds)) }
        playFactor += ease(0.72) * ((playing ? 1 : 0) - playFactor)
        veil += ease(0.19) * ((veiled ? 1 : 0) - veil)
        // A second filter keeps the first derivative continuous on rapid skips.
        variationTarget += ease(0.55) * (targetVariation - variationTarget)
        variation += ease(0.85) * (variationTarget - variation)
        let target = playing && energy.isFinite ? min(max(energy, 0), 1) : 0
        average += ease(1.2) * (target - average)
        level += ease(2.8) * (average - level)
        flowTime += dt * (0.025 + 0.060 * Double(playFactor))
    }
}

public final class FluidFieldRenderer: NSObject, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let shaderState: ShaderLiveState
    public var cornerRadiusPoints: CGFloat
    /// True while the library sheet covers the card; the field eases into its calmed state.
    public var isVeiled: Bool = false

    public init?(
        device: MTLDevice,
        shaderState: ShaderLiveState,
        pixelFormat: MTLPixelFormat,
        cornerRadiusPoints: CGFloat
    ) {
        guard let queue = device.makeCommandQueue(),
              let pso = try? FluidShaderLibrary.makePipeline(device: device, pixelFormat: pixelFormat)
        else {
            return nil
        }
        self.commandQueue = queue
        self.pipeline = pso
        self.shaderState = shaderState
        self.cornerRadiusPoints = cornerRadiusPoints
        super.init()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        // Nothing to show: skip the frame entirely instead of rendering into a hidden window.
        guard let window = view.window,
              window.isVisible,
              window.occlusionState.contains(.visible)
        else {
            return
        }

        let (live, motion) = shaderState.renderFrame(at: CACurrentMediaTime(), veiled: isVeiled)

        guard let passDesc = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc)
        else {
            return
        }

        let scale = Float(window.backingScaleFactor)
        var uniforms = FluidUniforms(
            resolution: SIMD2<Float>(
                Float(max(view.drawableSize.width, 1)),
                Float(max(view.drawableSize.height, 1))
            ),
            flowTime: Float(motion.flowTime),
            playFactor: motion.playFactor,
            cornerRadiusPx: Float(cornerRadiusPoints) * scale,
            veil: motion.veil,
            colorPrimary: live.primary,
            colorSecondary: live.secondary,
            colorAccent: live.accent,
            energies: SIMD4<Float>(0, 0, 0, motion.level),
            bands: live.bands,
            variation: motion.variation
        )

        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<FluidUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

/// The full-window fluid field every component floats on.
public struct FluidFieldView: NSViewRepresentable {
    public let shaderState: ShaderLiveState
    public let cornerRadius: CGFloat
    public let isVeiled: Bool

    public init(shaderState: ShaderLiveState, cornerRadius: CGFloat, isVeiled: Bool = false) {
        self.shaderState = shaderState
        self.cornerRadius = cornerRadius
        self.isVeiled = isVeiled
    }

    public final class Coordinator {
        var renderer: FluidFieldRenderer?
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.preferredFramesPerSecond = 60
        mtkView.enableSetNeedsDisplay = false
        mtkView.framebufferOnly = true
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = false
        mtkView.layer?.backgroundColor = NSColor.clear.cgColor
        mtkView.layer?.cornerRadius = cornerRadius
        mtkView.layer?.cornerCurve = .continuous
        mtkView.layer?.masksToBounds = true

        if let dev = MTLCreateSystemDefaultDevice(),
           let renderer = FluidFieldRenderer(
               device: dev,
               shaderState: shaderState,
               pixelFormat: mtkView.colorPixelFormat,
               cornerRadiusPoints: cornerRadius
           )
        {
            renderer.isVeiled = isVeiled
            mtkView.device = dev
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }
        return mtkView
    }

    public func updateNSView(_ nsView: MTKView, context: Context) {
        if let renderer = context.coordinator.renderer {
            renderer.cornerRadiusPoints = cornerRadius
            renderer.isVeiled = isVeiled
        }
        nsView.layer?.cornerRadius = cornerRadius
    }
}
