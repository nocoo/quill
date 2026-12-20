import Foundation
import AppKit
import ImageIO

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let masterURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("assets/brand/icon.png")
guard let masterSource = CGImageSourceCreateWithURL(masterURL as CFURL, nil),
      let masterIcon = CGImageSourceCreateImageAtIndex(masterSource, 0, nil) else {
    fatalError("Failed to load assets/brand/icon.png")
}

func renderIcon(size: Int) -> CGImage {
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

    ctx.interpolationQuality = .high
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    ctx.draw(masterIcon, in: cardRect)
    ctx.restoreGState()

    guard let image = ctx.makeImage() else {
        fatalError("Failed to make CGImage")
    }
    return image
}

func encodeIcon(_ image: CGImage, type: String, quality: Double? = nil) -> Data {
    let buffer = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(buffer, type as CFString, 1, nil) else {
        fatalError("Failed to create image destination for \(type)")
    }
    let props: [CFString: Any] = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] } ?? [:]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to encode \(type)")
    }
    return buffer as Data
}

// Deduplicated icns slots: JPEG 2000 shrinks >=128px artwork sharply while keeping alpha;
// PNG stays smaller and pixel-crisp for tiny <=64px slots.
let entries: [(tag: String, pixels: Int, type: String, quality: Double?)] = [
    ("ic10", 1024, "public.jpeg-2000", 0.85),
    ("ic14", 512, "public.jpeg-2000", 0.85),
    ("ic13", 256, "public.jpeg-2000", 0.85),
    ("ic07", 128, "public.jpeg-2000", 0.85),
    ("ic12", 64, "public.png", nil),
    ("ic11", 32, "public.png", nil),
    ("ic04", 16, "public.png", nil)
]

var chunks = Data()
for entry in entries {
    let payload = encodeIcon(renderIcon(size: entry.pixels), type: entry.type, quality: entry.quality)
    var length = UInt32(payload.count + 8).bigEndian
    chunks.append(Data(entry.tag.utf8))
    chunks.append(Data(bytes: &length, count: 4))
    chunks.append(payload)
}

var icns = Data("icns".utf8)
var totalLength = UInt32(chunks.count + 8).bigEndian
icns.append(Data(bytes: &totalLength, count: 4))
icns.append(chunks)
try icns.write(to: outputURL)
