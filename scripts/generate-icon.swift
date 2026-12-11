// Generates app/Resources/AppIcon.icns via CoreGraphics + iconutil.
// Usage: swift -module-cache-path "${TMPDIR:-/tmp}/touchbar-canvas-swift-module-cache" scripts/generate-icon.swift

import AppKit

func renderIcon(pixelSize: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixelSize) / 1024.0
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.clear(CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize)))

    let inset = 100.0 * s
    let bodyRect = CGRect(x: inset, y: inset, width: 824.0 * s, height: 824.0 * s)
    let cornerRadius = 185.0 * s
    let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 28 * s, color: NSColor(white: 0, alpha: 0.42).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(NSColor(srgbRed: 0.06, green: 0.065, blue: 0.075, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let colors = [
        NSColor(srgbRed: 0.11, green: 0.115, blue: 0.13, alpha: 1).cgColor,
        NSColor(srgbRed: 0.045, green: 0.048, blue: 0.055, alpha: 1).cgColor,
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: bodyRect.maxY), end: CGPoint(x: 0, y: bodyRect.minY), options: [])
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor)
    ctx.setLineWidth(max(1.0, 3.0 * s))
    ctx.strokePath()
    ctx.restoreGState()

    let stripW = 620.0 * s
    let stripH = 172.0 * s
    let stripRect = CGRect(
        x: (1024.0 * s - stripW) / 2.0,
        y: (1024.0 * s - stripH) / 2.0,
        width: stripW,
        height: stripH
    )
    let stripPath = CGPath(roundedRect: stripRect, cornerWidth: 44.0 * s, cornerHeight: 44.0 * s, transform: nil)

    ctx.saveGState()
    ctx.addPath(stripPath)
    ctx.setFillColor(NSColor(white: 1, alpha: 0.055).cgColor)
    ctx.fillPath()
    ctx.addPath(stripPath)
    ctx.setStrokeColor(NSColor(white: 1, alpha: 0.22).cgColor)
    ctx.setLineWidth(max(1.0, 5.0 * s))
    ctx.strokePath()
    ctx.restoreGState()

    let pillH = 74.0 * s
    let pillY = stripRect.midY - pillH / 2.0
    let pillR = 24.0 * s
    let pills: [(x: CGFloat, w: CGFloat, color: NSColor)] = [
        (stripRect.minX + 46.0 * s, 96.0 * s, NSColor(white: 1, alpha: 0.86)),
        (stripRect.minX + 174.0 * s, 260.0 * s, NSColor(srgbRed: 0.20, green: 0.85, blue: 0.78, alpha: 0.95)),
        (stripRect.minX + 466.0 * s, 108.0 * s, NSColor(white: 1, alpha: 0.86)),
    ]

    for pill in pills {
        let r = CGRect(x: pill.x, y: pillY, width: pill.w, height: pillH)
        let p = CGPath(roundedRect: r, cornerWidth: pillR, cornerHeight: pillR, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(pill.color.cgColor)
        ctx.fillPath()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconsetDir = "/tmp/TouchBarCanvasAppIcon.iconset"
let outIcns = root.appendingPathComponent("app/Resources/AppIcon.icns").path
let fm = FileManager.default

try? fm.removeItem(atPath: iconsetDir)
try fm.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)
try fm.createDirectory(atPath: root.appendingPathComponent("app/Resources").path, withIntermediateDirectories: true)

let specs: [(name: String, px: Int)] = [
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

for spec in specs {
    let rep = renderIcon(pixelSize: spec.px)
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: URL(fileURLWithPath: "\(iconsetDir)/\(spec.name)"))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir, "-o", outIcns]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
try? fm.removeItem(atPath: iconsetDir)
print("Generated \(outIcns)")
