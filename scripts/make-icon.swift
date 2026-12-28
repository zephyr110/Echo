#!/usr/bin/env swift
import AppKit

// 用法：swift scripts/make-icon.swift <out.iconset>
// 生成 AppIcon.iconset，再由 build-app.sh 用 iconutil 打包成 .icns
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.iconset>\n".utf8))
    exit(1)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

func tintedGlyph() -> NSImage? {
    guard let symbol = NSImage(systemSymbolName: "bubble.left.and.bubble.right.fill", accessibilityDescription: nil) else {
        return nil
    }
    let glyph = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 430, weight: .medium)) ?? symbol
    let image = NSImage(size: glyph.size)
    image.lockFocus()
    let bounds = NSRect(origin: .zero, size: glyph.size)
    glyph.draw(in: bounds)
    NSColor.white.set()
    bounds.fill(using: .sourceAtop)
    image.unlockFocus()
    return image
}

let glyph = tintedGlyph()

func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // 按 macOS 图标惯例四周留白，圆角矩形占 824×824
    let shape = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.29, green: 0.57, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.09, green: 0.36, blue: 0.86, alpha: 1),
    ])
    gradient?.draw(in: shape, angle: -90)
    if let glyph {
        let rect = NSRect(x: 512 - glyph.size.width / 2, y: 512 - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height)
        glyph.draw(in: rect)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (name, px) in variants {
    guard let data = render(pixels: px) else {
        FileHandle.standardError.write(Data("failed to render \(name)\n".utf8))
        exit(1)
    }
    try data.write(to: outDir.appendingPathComponent("\(name).png"))
}
