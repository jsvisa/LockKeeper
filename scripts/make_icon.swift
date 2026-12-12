// make_icon.swift — renders all LockKeeper artwork from source.
//
// Outputs (into the directory given as argv[1], default "Resources"):
//   icon-1024.png          app icon (1024x1024 design, rendered @2x)
//   menubar-icon.png       menu bar template glyph, outline style (36px = 18pt @2x)
//   menubar-icon-fill.png  menu bar template glyph, filled style (36px = 18pt @2x)
//
// The design is a display/monitor with a padlock on its screen — "lock
// screen", not "password". The menu bar glyphs share the app icon's design
// language; the fill variant (keep-awake on) fills the screen and knocks the
// padlock out as a silhouette.
// Pass --preview to also write 512px previews next to the outputs.

import AppKit

let outDir = CommandLine.arguments.count > 1 && !CommandLine.arguments[1].hasPrefix("-")
    ? CommandLine.arguments[1] : "Resources"
let preview = CommandLine.arguments.contains("--preview")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

// --- palette ---
let navyTop = color(0x3946B0)
let navyBottom = color(0x10163F)
let white = color(0xF7F9FF)
let gold = color(0xFFC53D)
let goldDark = color(0xE8AC1F)
let keyhole = color(0x142060)

// App icon geometry, in a 1024x1024 design space, y-up.
enum Design {
    static let screenRect = NSRect(x: 232, y: 386, width: 560, height: 352)
    static let screenRadius: CGFloat = 60
    static let neckRect = NSRect(x: 462, y: 318, width: 100, height: 68)
    static let baseRect = NSRect(x: 380, y: 286, width: 264, height: 32)
    static let baseRadius: CGFloat = 16
    static let lockBodyRect = NSRect(x: 452, y: 486, width: 120, height: 110)
    static let lockRadius: CGFloat = 24
    static let shackleCenter = NSPoint(x: 512, y: 596)
    static let shackleRadius: CGFloat = 40
    static let shackleStroke: CGFloat = 24
    static let keyholeCenter = NSPoint(x: 512, y: 556)
    static let keyholeRadius: CGFloat = 17
    static let keyholeStem = NSRect(x: 505, y: 510, width: 14, height: 30)
}

// Menu bar glyph geometry. Proportionally thicker strokes so the design
// stays readable at 18 pt. All shapes are even-odd filled paths (no
// compositing tricks).
enum Glyph {
    static let screenRect = NSRect(x: 230, y: 330, width: 564, height: 340)
    static let screenRadius: CGFloat = 64
    static let screenStroke: CGFloat = 56
    static let neckRect = NSRect(x: 462, y: 262, width: 100, height: 68)
    static let baseRect = NSRect(x: 380, y: 230, width: 264, height: 32)
    static let baseRadius: CGFloat = 16
    static let lockBodyRect = NSRect(x: 417, y: 425, width: 190, height: 135)
    static let lockRadius: CGFloat = 28
    static let shackleCenter = NSPoint(x: 512, y: 560)
    static let shackleRadius: CGFloat = 50
    static let shackleStroke: CGFloat = 36
    static let keyholeCenter = NSPoint(x: 512, y: 500)
    static let keyholeRadius: CGFloat = 18
    static let keyholeStem = NSRect(x: 503, y: 452, width: 18, height: 48)
    // Bounding box of the content above; the glyph is fitted and centered.
    static let contentBounds = NSRect(x: 230, y: 230, width: 564, height: 398)
    // Diagonal slash drawn across the glyph when scheduling is disabled
    // (macOS-style "off" mark; spans the whole tile).
    static let slashFrom = NSPoint(x: 268, y: 264)
    static let slashTo = NSPoint(x: 756, y: 596)
    static let slashStroke: CGFloat = 42
}

// MARK: - app icon

func renderAppIcon() -> NSImage {
    let size: CGFloat = 1024
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocusFlipped(false)

    // Background: rounded square with a vertical gradient.
    let bgRect = NSRect(x: 0, y: 0, width: size, height: size)
    let bg = NSBezierPath(roundedRect: bgRect, xRadius: 224, yRadius: 224)
    bg.addClip()
    NSGradient(starting: navyTop, ending: navyBottom)!.draw(in: bg, angle: -90)

    // Display: filled screen, neck, base.
    white.setFill()
    NSBezierPath(roundedRect: Design.screenRect,
                 xRadius: Design.screenRadius, yRadius: Design.screenRadius).fill()
    NSBezierPath(rect: Design.neckRect).fill()
    NSBezierPath(roundedRect: Design.baseRect,
                 xRadius: Design.baseRadius, yRadius: Design.baseRadius).fill()

    // Padlock on the screen (gold), keyhole punched to the screen colour.
    let shackle = NSBezierPath()
    shackle.lineWidth = Design.shackleStroke
    shackle.lineCapStyle = .round
    goldDark.setStroke()
    shackle.appendArc(withCenter: Design.shackleCenter, radius: Design.shackleRadius,
                      startAngle: 0, endAngle: 180, clockwise: false)
    shackle.stroke()

    let lockBody = NSBezierPath(roundedRect: Design.lockBodyRect,
                                xRadius: Design.lockRadius, yRadius: Design.lockRadius)
    gold.setFill()
    lockBody.fill()

    keyhole.setFill()
    let hole = NSBezierPath()
    hole.appendOval(in: NSRect(x: Design.keyholeCenter.x - Design.keyholeRadius,
                               y: Design.keyholeCenter.y - Design.keyholeRadius,
                               width: Design.keyholeRadius * 2, height: Design.keyholeRadius * 2))
    hole.appendRect(Design.keyholeStem)
    hole.fill()

    image.unlockFocus()
    return image
}

// MARK: - menu bar glyphs (template images: black shapes, alpha carries the shape)

func renderGlyphRep(filled: Bool, disabled: Bool = false,
                    pixels: Int, previewBackground: NSColor? = nil,
                    neutral: NSColor = .black, accent: NSColor = .black) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels / 2, height: pixels / 2) // 2x density
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Previews get an opaque backdrop; the shipped files stay transparent
    // (template images carry their shape in the alpha channel only).
    if let bg = previewBackground {
        bg.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: pixels / 2, height: pixels / 2)).fill()
    }

    // Fit Glyph.contentBounds into 90% of the tile's point size, centered.
    // At the shipped 18 pt tile this renders the content at ~16 pt.
    let tilePt = CGFloat(pixels) / 2
    let s = min(tilePt * 0.9 / Glyph.contentBounds.width,
                tilePt * 0.9 / Glyph.contentBounds.height)
    let half = tilePt / 2 // point-space center (9 pt at 36 px)
    let t = NSAffineTransform()
    t.translateX(by: half, yBy: half)
    t.scale(by: s)
    t.translateX(by: -Glyph.contentBounds.midX, yBy: -Glyph.contentBounds.midY)
    t.concat()

    // Colored glyphs (non-template): neutral structure + gold lock accent,
    // echoing the app icon. Disabled variants dim both colors; the slash
    // carries the "off" semantics.
    let dim = disabled ? 0.6 : 1.0
    let neutral = neutral.withAlphaComponent(dim)
    let accent = accent.withAlphaComponent(dim)

    func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
    func oval(at center: NSPoint, radius: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        p.appendOval(in: NSRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2))
        return p
    }
    // Filled half-ring matching a stroked shackle (stroke -> fill conversion).
    func shackleRing() -> NSBezierPath {
        let p = NSBezierPath()
        let outer = Glyph.shackleRadius + Glyph.shackleStroke / 2
        let inner = Glyph.shackleRadius - Glyph.shackleStroke / 2
        p.appendArc(withCenter: Glyph.shackleCenter, radius: outer,
                    startAngle: 0, endAngle: 180, clockwise: false)
        p.appendArc(withCenter: Glyph.shackleCenter, radius: inner,
                    startAngle: 180, endAngle: 0, clockwise: true)
        p.close()
        return p
    }
    func standFill() {
        neutral.setFill()
        NSBezierPath(rect: Glyph.neckRect).fill()
        rounded(Glyph.baseRect, Glyph.baseRadius).fill()
    }

    // Slash stroke converted to a filled capsule, so it can join the even-odd
    // path and punch a transparent band through the filled screen (macOS-style
    // "off" mark; where it crosses the lock hole it stays ink, as in system
    // slashed glyphs).
    func slashCapsule() -> NSBezierPath {
        let a = Glyph.slashFrom, b = Glyph.slashTo
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let angDeg = atan2(dy, dx) * 180 / .pi
        let hw = Glyph.slashStroke / 2
        let nx = -dy / len * hw, ny = dx / len * hw
        let p = NSBezierPath()
        p.move(to: NSPoint(x: a.x + nx, y: a.y + ny))
        p.line(to: NSPoint(x: b.x + nx, y: b.y + ny))
        p.appendArc(withCenter: b, radius: hw,
                    startAngle: angDeg + 90, endAngle: angDeg - 90, clockwise: true)
        p.line(to: NSPoint(x: a.x - nx, y: a.y - ny))
        p.appendArc(withCenter: a, radius: hw,
                    startAngle: angDeg - 90, endAngle: angDeg + 90, clockwise: true)
        p.close()
        return p
    }
    // Diagonal slash painted on top (used for the outline glyph).
    func slashOverlay() {
        let line = NSBezierPath()
        line.move(to: Glyph.slashFrom)
        line.line(to: Glyph.slashTo)
        line.lineWidth = Glyph.slashStroke
        line.lineCapStyle = .round
        neutral.setStroke()
        line.stroke()
    }

    if filled {
        // Filled screen with the padlock knocked out: one even-odd path
        // (screen + lock body + shackle ring -> transparent lock silhouette).
        let screen = NSBezierPath()
        screen.windingRule = .evenOdd
        screen.append(rounded(Glyph.screenRect, Glyph.screenRadius))
        screen.append(rounded(Glyph.lockBodyRect, Glyph.lockRadius))
        screen.append(shackleRing())
        if disabled { screen.append(slashCapsule()) }
        accent.setFill()
        screen.fill()
        standFill()
    } else {
        // Screen as an even-odd ring (outer minus inner rounded rect).
        let ring = NSBezierPath()
        ring.windingRule = .evenOdd
        ring.append(rounded(Glyph.screenRect, Glyph.screenRadius))
        let inset = Glyph.screenStroke / 2
        ring.append(rounded(Glyph.screenRect.insetBy(dx: inset, dy: inset),
                            Glyph.screenRadius - inset))
        neutral.setFill()
        ring.fill()
        standFill()

        // Shackle (gold, part of the lock).
        let sh = NSBezierPath()
        sh.appendArc(withCenter: Glyph.shackleCenter, radius: Glyph.shackleRadius,
                     startAngle: 0, endAngle: 180, clockwise: false)
        sh.lineWidth = Glyph.shackleStroke
        sh.lineCapStyle = .round
        accent.setStroke()
        sh.stroke()

        // Solid lock body with the keyhole knocked out (even-odd).
        let lock = NSBezierPath()
        lock.windingRule = .evenOdd
        lock.append(rounded(Glyph.lockBodyRect, Glyph.lockRadius))
        lock.append(oval(at: Glyph.keyholeCenter, radius: Glyph.keyholeRadius))
        lock.appendRect(Glyph.keyholeStem)
        accent.setFill()
        lock.fill()

        // Painted-over slash; the outline has no large ink area to punch.
        if disabled {
            slashOverlay()
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ data: Data, to path: String) {
    try! data.write(to: URL(fileURLWithPath: path))
    print("wrote \(path)")
}

// app icon
let appIcon = renderAppIcon()
guard let tiff = appIcon.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    print("failed to render app icon")
    exit(1)
}
writePNG(png, to: "\(outDir)/icon-1024.png")

// menu bar glyphs: normal / filled, plus the slashed "scheduling off"
// variant of each; the app picks by state (AppDelegate.glyphResourceName).
// Two palettes (non-template colored glyphs): the dark-bar set keeps the
// plain names, the light-bar set gets a "-light" suffix — the app switches
// by effectiveAppearance. Gold echoes the app icon's padlock.
let palettes: [(String, NSColor, NSColor)] = [
    ("", color(0xF2F4F8), color(0xFFC53D)),   // dark bar: soft white + gold
    ("-light", color(0x2A2C31), color(0xC78800)), // light bar: near-black + darker gold
]
for (suffix, neutral, accent) in palettes {
    for (base, filled, disabled) in [("menubar-icon", false, false),
                                     ("menubar-icon-fill", true, false),
                                     ("menubar-icon-off", false, true),
                                     ("menubar-icon-fill-off", true, true)] {
        let glyphPNG = renderGlyphRep(filled: filled, disabled: disabled, pixels: 36,
                                      neutral: neutral, accent: accent)
            .representation(using: .png, properties: [:])!
        writePNG(glyphPNG, to: "\(outDir)/\(base)\(suffix).png")
        if preview {
            let isDark = suffix.isEmpty
            let big = renderGlyphRep(filled: filled, disabled: disabled, pixels: 512,
                                     previewBackground: isDark ? color(0x4A5068) : color(0xE8EAF2),
                                     neutral: neutral, accent: accent)
                .representation(using: .png, properties: [:])!
            writePNG(big, to: "\(outDir)/preview-\(isDark ? "" : "light-")\(base).png")
        }
    }
}
