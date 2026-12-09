// Vector template glyphs for the menu bar and Touch Bar Control Strip tray.

import AppKit

@MainActor
enum AppIcons {
    private static let cachedMenuBarNormal: NSImage = makeMenuBarIcon(hasError: false)
    private static let cachedMenuBarError: NSImage = makeMenuBarIcon(hasError: true)

    /// Monochrome 20×18pt template icon for NSStatusBar.
    static func menuBarIcon(hasError: Bool = false) -> NSImage {
        hasError ? cachedMenuBarError : cachedMenuBarNormal
    }

    private static func makeMenuBarIcon(hasError: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let frameRect = NSRect(x: 1.5, y: 4.0, width: 17.0, height: 10.0)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.0, yRadius: 3.0)
            framePath.lineWidth = 1.35
            framePath.stroke()

            let pills: [(x: CGFloat, w: CGFloat)] = [
                (3.6, 2.6),
                (7.2, 6.4),
                (14.6, 1.8),
            ]
            for pill in pills {
                let rect = NSRect(x: pill.x, y: 7.3, width: pill.w, height: 3.4)
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            }

            if hasError {
                // Knock out a small halo and draw a solid warning dot in the top-right corner.
                let haloRect = NSRect(x: 14.0, y: 11.5, width: 5.5, height: 5.5)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: haloRect).fill()

                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let dotRect = NSRect(x: 14.8, y: 12.3, width: 3.9, height: 3.9)
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    /// Monochrome 20×20pt template icon for the Control Strip tray item.
    static func touchBarTrayIcon() -> NSImage {
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let frameRect = NSRect(x: 1.5, y: 4.5, width: 17.0, height: 11.0)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.2, yRadius: 3.2)
            framePath.lineWidth = 1.4
            framePath.stroke()

            let pills: [(x: CGFloat, w: CGFloat)] = [
                (3.6, 2.6),
                (7.2, 6.4),
                (14.6, 1.8),
            ]
            for pill in pills {
                let rect = NSRect(x: pill.x, y: 8.2, width: pill.w, height: 3.6)
                NSBezierPath(roundedRect: rect, xRadius: 1.6, yRadius: 1.6).fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}
