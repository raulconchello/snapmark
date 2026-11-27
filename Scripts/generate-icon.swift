#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates Resources/AppIcon.icns matching favicon.svg at all standard macOS iconset resolutions.

let args = CommandLine.arguments
let outputICNS = args.count > 1 ? args[1] : "Resources/AppIcon.icns"

func renderIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Flip to top-left origin so SVG 128x128 coordinates map cleanly
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 128.0, y: -s / 128.0)

    // Rounded squircle background
    let bgRect = CGRect(x: 6, y: 6, width: 116, height: 116)
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 28, cornerHeight: 28, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.118, green: 0.141, blue: 0.212, alpha: 1),
        CGColor(red: 0.067, green: 0.078, blue: 0.125, alpha: 1),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 6, y: 6), end: CGPoint(x: 122, y: 122), options: [])
    }
    ctx.restoreGState()

    // Subtle border
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.20, green: 0.235, blue: 0.341, alpha: 1))
    ctx.setLineWidth(3)
    ctx.strokePath()

    // Screenshot corner brackets
    func drawCorner(_ pts: [CGPoint], alpha: CGFloat) {
        let p = CGMutablePath()
        p.move(to: pts[0])
        for pt in pts.dropFirst() { p.addLine(to: pt) }
        ctx.addPath(p)
        ctx.setStrokeColor(CGColor(red: 0.90, green: 0.925, blue: 1.0, alpha: alpha))
        ctx.setLineWidth(6.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    drawCorner([CGPoint(x: 28, y: 46), CGPoint(x: 28, y: 28), CGPoint(x: 46, y: 28)], alpha: 1.0)
    drawCorner([CGPoint(x: 82, y: 28), CGPoint(x: 100, y: 28), CGPoint(x: 100, y: 46)], alpha: 0.45)
    drawCorner([CGPoint(x: 28, y: 82), CGPoint(x: 28, y: 100), CGPoint(x: 46, y: 100)], alpha: 0.45)
    drawCorner([CGPoint(x: 100, y: 82), CGPoint(x: 100, y: 100), CGPoint(x: 82, y: 100)], alpha: 1.0)

    // Hand-drawn coral-to-orange markup swoosh + arrowhead
    let swoosh = CGMutablePath()
    swoosh.move(to: CGPoint(x: 36, y: 86))
    swoosh.addCurve(to: CGPoint(x: 88, y: 38), control1: CGPoint(x: 46, y: 58), control2: CGPoint(x: 66, y: 56))

    let head = CGMutablePath()
    head.move(to: CGPoint(x: 72, y: 34))
    head.addLine(to: CGPoint(x: 94, y: 34))
    head.addLine(to: CGPoint(x: 91, y: 56))

    let strokedSwoosh = swoosh.copy(strokingWithWidth: 10, lineCap: .round, lineJoin: .round, miterLimit: 4)
    let strokedHead = head.copy(strokingWithWidth: 9.5, lineCap: .round, lineJoin: .round, miterLimit: 4)

    ctx.saveGState()
    ctx.addPath(strokedSwoosh)
    ctx.addPath(strokedHead)
    ctx.clip()
    let accentColors = [
        CGColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1),
        CGColor(red: 1.0, green: 0.541, blue: 0.239, alpha: 1),
    ] as CFArray
    if let accentGrad = CGGradient(colorsSpace: colorSpace, colors: accentColors, locations: [0, 1]) {
        ctx.drawLinearGradient(accentGrad, start: CGPoint(x: 30, y: 92), end: CGPoint(x: 98, y: 30), options: [])
    }
    ctx.restoreGState()

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    try data.write(to: url)
}

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SnapMark-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    guard let img = renderIcon(size: px) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    try savePNG(img, to: tempDir.appendingPathComponent(name))
}

let outURL = URL(fileURLWithPath: outputICNS)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    exit(proc.terminationStatus)
}
print(outURL.path)
