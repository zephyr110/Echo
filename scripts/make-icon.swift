#!/usr/bin/env swift
import AppKit

// 用法：swift scripts/make-icon.swift <out.iconset>         macOS：留白圆角 iconset，供 build-app.sh 用 iconutil 打成 .icns
//       swift scripts/make-icon.swift <out.png> --ios      iOS：单张 1024 满版不透明（无 alpha），圆角由系统遮罩
var args = CommandLine.arguments
let iosMode = args.contains("--ios")
args.removeAll { $0 == "--ios" }
guard args.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.iconset> | <out.png> --ios\n".utf8))
    exit(1)
}
let outURL = URL(fileURLWithPath: args[1], isDirectory: !iosMode)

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

// macOS 图标按惯例四周留白、圆角矩形占 824×824；iOS 图标满版直角不透明
let shape = iosMode
    ? NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    : NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
let gradient = NSGradient(colors: [
    NSColor(srgbRed: 0.29, green: 0.57, blue: 1.00, alpha: 1),
    NSColor(srgbRed: 0.09, green: 0.36, blue: 0.86, alpha: 1),
])

func drawIcon(pixels: Int) {
    NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    gradient?.draw(in: shape, angle: -90)
    if let glyph {
        let rect = NSRect(x: 512 - glyph.size.width / 2, y: 512 - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height)
        glyph.draw(in: rect)
    }
}

func render(pixels: Int) -> Data? {
    if iosMode {
        // NSGraphicsContext(bitmapImageRep:) 对无 alpha 的位图返回 nil（绘制静默落空成全黑），
        // 所以 iOS 不透明图标直接用 noneSkipLast 的 CGContext 画，PNG 因而没有 alpha 通道
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        drawIcon(pixels: pixels)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = cg.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    drawIcon(pixels: pixels)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

if iosMode {
    guard let data = render(pixels: 1024) else {
        FileHandle.standardError.write(Data("failed to render ios icon\n".utf8))
        exit(1)
    }
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: outURL)
    exit(0)
}

try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
for (name, px) in variants {
    guard let data = render(pixels: px) else {
        FileHandle.standardError.write(Data("failed to render \(name)\n".utf8))
        exit(1)
    }
    try data.write(to: outURL.appendingPathComponent("\(name).png"))
}
