#!/usr/bin/env swift
// Render the DMG install window background: background.png (660x400) and
// background@2x.png (1320x800) next to each other so dmgbuild compiles the
// HiDPI pair. Usage: swift scripts/generate_dmg_background.swift <outdir>
import AppKit
import ImageIO
import UniformTypeIdentifiers

let W: CGFloat = 660
let H: CGFloat = 400
// Icon view layout, mirrored in scripts/dmg_settings.py (top-left origin).
let appIcon = CGPoint(x: 180, y: 170)
let appsIcon = CGPoint(x: 480, y: 170)

// Calm nocturnal palette inspired by EndlessLo's Late Study / Dusk aesthetic.
let bgTop = NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.18, alpha: 1)
let bgBottom = NSColor(calibratedRed: 0.04, green: 0.05, blue: 0.09, alpha: 1)
let glowWarm = NSColor(calibratedRed: 0.90, green: 0.56, blue: 0.24, alpha: 0.16)
let glowIndigo = NSColor(calibratedRed: 0.42, green: 0.30, blue: 0.64, alpha: 0.18)
let accent = NSColor(calibratedRed: 0.94, green: 0.94, blue: 0.96, alpha: 0.85)
let ringColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18)
let textColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92)
let mutedColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.52)

func draw(_ ctx: CGContext) {
    func y(_ top: CGFloat) -> CGFloat { H - top }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // Deep night gradient base.
    let gradient = CGGradient(
        colorsSpace: space,
        colors: [bgTop.cgColor, bgBottom.cgColor] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: W / 2, y: H),
        end: CGPoint(x: W / 2, y: 0),
        options: []
    )

    // Subtle atmospheric radial blooms echoing EndlessLo's fluid field.
    let warmGrad = CGGradient(
        colorsSpace: space,
        colors: [glowWarm.cgColor, NSColor.clear.cgColor] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawRadialGradient(
        warmGrad,
        startCenter: CGPoint(x: 150, y: y(90)),
        startRadius: 10,
        endCenter: CGPoint(x: 150, y: y(90)),
        endRadius: 280,
        options: []
    )

    let indigoGrad = CGGradient(
        colorsSpace: space,
        colors: [glowIndigo.cgColor, NSColor.clear.cgColor] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawRadialGradient(
        indigoGrad,
        startCenter: CGPoint(x: 520, y: y(120)),
        startRadius: 10,
        endCenter: CGPoint(x: 520, y: y(120)),
        endRadius: 270,
        options: []
    )

    // Quiet rounded frame behind the app icon.
    let ring = CGRect(
        x: appIcon.x - 74,
        y: y(appIcon.y + 74),
        width: 148,
        height: 148
    )
    ctx.setStrokeColor(ringColor.cgColor)
    ctx.setLineWidth(1.25)
    ctx.addPath(CGPath(roundedRect: ring, cornerWidth: 28, cornerHeight: 28, transform: nil))
    ctx.strokePath()

    // Minimalist directional arrow from EndlessLo.app to Applications.
    let arrowY = y(appIcon.y)
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: appIcon.x + 92, y: arrowY))
    arrow.addLine(to: CGPoint(x: appsIcon.x - 102, y: arrowY))
    ctx.setStrokeColor(accent.cgColor)
    ctx.setLineWidth(2.5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(arrow)
    ctx.strokePath()

    let head = CGMutablePath()
    head.move(to: CGPoint(x: appsIcon.x - 102, y: arrowY))
    head.addLine(to: CGPoint(x: appsIcon.x - 116, y: arrowY + 8))
    head.move(to: CGPoint(x: appsIcon.x - 102, y: arrowY))
    head.addLine(to: CGPoint(x: appsIcon.x - 116, y: arrowY - 8))
    ctx.addPath(head)
    ctx.strokePath()

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    func centered(_ string: String, _ top: CGFloat, _ font: NSFont, _ color: NSColor) {
        let label = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: color,
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: (W - size.width) / 2, y: y(top) - size.height))
    }
    centered(
        "Drag EndlessLo to Applications",
        318,
        NSFont.systemFont(ofSize: 15, weight: .medium),
        textColor
    )
    centered(
        "or double-click EndlessLo to install automatically",
        344,
        NSFont.systemFont(ofSize: 12, weight: .regular),
        mutedColor
    )
    NSGraphicsContext.restoreGraphicsState()
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else {
        fatalError("Cannot create \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("Cannot write \(url.path)")
    }
}

let outdir = URL(
    fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".",
    isDirectory: true
)
try FileManager.default.createDirectory(at: outdir, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let master = CGContext(
    data: nil, width: Int(W * 4), height: Int(H * 4), bitsPerComponent: 8,
    bytesPerRow: Int(W * 4) * 4, space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
master.scaleBy(x: 4, y: 4)
draw(master)
let image = master.makeImage()!
for scale in [1, 2] {
    let ctx = CGContext(
        data: nil, width: Int(W) * scale, height: Int(H) * scale, bitsPerComponent: 8,
        bytesPerRow: Int(W) * scale * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: W * CGFloat(scale), height: H * CGFloat(scale)))
    let name = scale == 2 ? "background@2x.png" : "background.png"
    writePNG(ctx.makeImage()!, to: outdir.appendingPathComponent(name))
}
print("DMG background written to \(outdir.path)")
