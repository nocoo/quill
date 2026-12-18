import Foundation
import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make-icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = s * 0.08
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cardRadius = s * 0.22
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.05, green: 0.055, blue: 0.075, alpha: 1.0),
        CGColor(red: 0.01, green: 0.01, blue: 0.015, alpha: 1.0)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: s * 0.5, y: s), end: CGPoint(x: s * 0.5, y: 0), options: [])
    }

    let glowColors = [
        CGColor(red: 0.96, green: 0.88, blue: 0.72, alpha: 0.20),
        CGColor(red: 0.96, green: 0.88, blue: 0.72, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.52),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.52),
            endRadius: s * 0.44,
            options: []
        )
    }

    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()
    ctx.restoreGState()

    let barHeights: [CGFloat] = [0.16, 0.28, 0.44, 0.56, 0.40, 0.24, 0.14]
    let barWidth = s * 0.052
    let gap = s * 0.032
    let totalW = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * gap
    let startX = (s - totalW) * 0.5

    let waveColors = [
        CGColor(red: 1.0, green: 0.98, blue: 0.93, alpha: 0.98),
        CGColor(red: 0.88, green: 0.77, blue: 0.59, alpha: 0.92)
    ] as CFArray
    let waveGrad = CGGradient(colorsSpace: colorSpace, colors: waveColors, locations: [0.0, 1.0])

    for (idx, frac) in barHeights.enumerated() {
        let h = s * frac
        let x = startX + CGFloat(idx) * (barWidth + gap)
        let y = (s - h) * 0.5
        let rect = CGRect(x: x, y: y, width: barWidth, height: h)
        let path = CGPath(roundedRect: rect, cornerWidth: barWidth * 0.5, cornerHeight: barWidth * 0.5, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        if let waveGrad {
            ctx.drawLinearGradient(waveGrad, start: CGPoint(x: x, y: y + h), end: CGPoint(x: x, y: y), options: [])
        }
        ctx.restoreGState()
    }

    guard let image = ctx.makeImage() else {
        fatalError("Failed to make CGImage")
    }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return png
}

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
    ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in specs {
    try renderIcon(size: pixels).write(to: outputDir.appendingPathComponent(name))
}
