import AppKit

/// Renders a README hero image: gradient background, app icon + name + tagline + feature list on the
/// left, the real app panel (with sample data) on a card on the right. Drawn offscreen with cacheDisplay,
/// so it needs no screen-recording permission and shows nothing from the user's own Mac.
@MainActor
enum Showcase {
    struct Spec {
        var title: String
        var tagline: String
        var bullets: [String]
        var colors: (NSColor, NSColor)
        var icon: NSImage
        var panel: NSView        // already sized to its content
        var cardColor = NSColor(white: 0.965, alpha: 1)
    }

    private final class Gradient: NSView {
        var colors: (NSColor, NSColor) = (.black, .black)
        override func draw(_ dirtyRect: NSRect) {
            NSGradient(starting: colors.0, ending: colors.1)?.draw(in: bounds, angle: 35)
        }
    }

    private final class Card: NSView {
        var fill = NSColor.white
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 30, dy: 30), xRadius: 18, yRadius: 18)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 30
            shadow.shadowOffset = NSSize(width: 0, height: -10)
            shadow.set()
            fill.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = NSColor.white.withAlphaComponent(alpha)
        l.drawsBackground = false
        l.isBezeled = false
        return l
    }

    static func render(_ spec: Spec, to path: String) {
        let panelSize = spec.panel.frame.size
        let width: CGFloat = 1280
        let height = max(760, panelSize.height + 140)
        let root = Gradient(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.colors = spec.colors

        // Left column.
        let leftX: CGFloat = 90, textW: CGFloat = 560
        var y = height / 2 + 250
        let icon = NSImageView(frame: NSRect(x: leftX - 14, y: y - 180, width: 180, height: 180))
        icon.image = spec.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(icon)
        y -= 200
        let title = label(spec.title, size: 64, weight: .bold, alpha: 1)
        title.frame = NSRect(x: leftX, y: y - 78, width: textW, height: 78)
        root.addSubview(title)
        y -= 92
        let tagline = label(spec.tagline, size: 24, weight: .medium, alpha: 0.92)
        tagline.frame = NSRect(x: leftX, y: y - 66, width: textW, height: 66)
        root.addSubview(tagline)
        y -= 90
        for b in spec.bullets {
            let l = label("•  " + b, size: 19, weight: .regular, alpha: 0.88)
            l.frame = NSRect(x: leftX, y: y - 28, width: textW, height: 28)
            root.addSubview(l)
            y -= 34
        }

        // Right: the panel on a card.
        let cardFrame = NSRect(x: width - panelSize.width - 60 - 90, y: (height - panelSize.height - 60) / 2,
                               width: panelSize.width + 60, height: panelSize.height + 60)
        let card = Card(frame: cardFrame)
        card.fill = spec.cardColor
        root.addSubview(card)
        spec.panel.frame.origin = NSPoint(x: cardFrame.minX + 30, y: cardFrame.minY + 30)
        root.addSubview(spec.panel)

        let win = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .aqua)
        win.contentView = root
        win.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        win.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5)) // icons / thumbnails load asynchronously
        root.layoutSubtreeIfNeeded()
        if let bmp = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) (\(bmp.pixelsWide)×\(bmp.pixelsHigh))")
        }
        win.orderOut(nil)
    }
}
