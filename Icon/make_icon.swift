// Draws the SoundMixer app icon (1024×1024 PNG) following the macOS icon grid:
// an 824 pt rounded square centred on a 1024 canvas, with a soft drop shadow.
// Usage: swift make_icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// Squircle-ish body on the standard grid.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = 185
let bodyPath = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0x2B2F8F))
ctx.fillPath()
ctx.restoreGState()

// Background gradient: deep indigo (bottom) → bright blue (top).
ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [color(0x3B1FA8), color(0x3A5BFF), color(0x2FA8FF)] as CFArray,
                    locations: [0, 0.6, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 300, y: 100), end: CGPoint(x: 724, y: 924), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Soft top highlight.
let hl = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])

// Three faders: track + glowing fill below the knob + knob.
let xs: [CGFloat] = [330, 512, 694]
let knobs: [CGFloat] = [610, 420, 700] // knob centre heights (y up)
let trackBottom: CGFloat = 250, trackTop: CGFloat = 774
let trackW: CGFloat = 34
for (x, k) in zip(xs, knobs) {
    // Track.
    let track = CGRect(x: x - trackW / 2, y: trackBottom, width: trackW, height: trackTop - trackBottom)
    ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
    ctx.setFillColor(color(0x000000, 0.22))
    ctx.fillPath()
    // Level fill (white→cyan glow) from bottom to knob.
    let fill = CGRect(x: x - trackW / 2, y: trackBottom, width: trackW, height: k - trackBottom)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: fill, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
    ctx.clip()
    let lv = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [color(0x7CF3FF, 0.95), color(0xFFFFFF, 0.95)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(lv, start: CGPoint(x: x, y: trackBottom), end: CGPoint(x: x, y: k), options: [])
    ctx.restoreGState()
    // Knob.
    let knob = CGRect(x: x - 78, y: k - 34, width: 156, height: 68)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x000000, 0.35))
    ctx.addPath(CGPath(roundedRect: knob, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
    // Knob groove.
    let groove = CGRect(x: x - 40, y: k - 4, width: 80, height: 8)
    ctx.addPath(CGPath(roundedRect: groove, cornerWidth: 4, cornerHeight: 4, transform: nil))
    ctx.setFillColor(color(0x3A5BFF, 0.35))
    ctx.fillPath()
}
ctx.restoreGState()

// Thin inner stroke for definition.
ctx.addPath(bodyPath)
ctx.setStrokeColor(color(0xFFFFFF, 0.18))
ctx.setLineWidth(3)
ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
