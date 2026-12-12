// make_icon.swift — renders all LockKeeper artwork from source.
//
// Outputs (into the directory given as argv[1], default "Resources"):
//   icon-1024.png          app icon (1024x1024 design, rendered @2x)
//   menubar-icon.png       menu bar template glyph, outline style (36px = 18pt @2x)
//   menubar-icon-fill.png  menu bar template glyph, filled style (36px = 18pt @2x)
//
// The menu bar glyphs share the app icon's design language (cup + handle +
// saucer + padlock) so the status item and the app icon read as one brand.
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

// --- palette (shared by the app icon and the glyphs) ---
let navyTop = color(0x3946B0)
let navyBottom = color(0x10163F)
let white = color(0xF7F9FF)
let steam = color(0xF7F9FF, 0.55)
let gold = color(0xFFC53D)
let goldDark = color(0xE8AC1F)
let keyhole = color(0x142060)

// App icon geometry, in a 1024x1024 design space, y-up.
enum Design {
    static let cupRect = NSRect(x: 352, y: 350, width: 320, height: 310)
    static let cupRadius: CGFloat = 38
    static let cupStroke: CGFloat = 26
    static let handleCenter = NSPoint(x: 700, y: 522)
    static let handleRadius: CGFloat = 58
    static let handleStroke: CGFloat = 26
    static let saucerRect = NSRect(x: 296, y: 306, width: 432, height: 44)
    static let saucerRadius: CGFloat = 22
    static let steamX: [CGFloat] = [468, 556]
    static let steamStroke: CGFloat = 18
    static let steamBase: CGFloat = 690
    static let steamTip: CGFloat = 762
    static let lockBodyRect = NSRect(x: 446, y: 458, width: 132, height: 102)
    static let lockRadius: CGFloat = 22
    static let shackleCenter = NSPoint(x: 512, y: 560)
    static let shackleRadius: CGFloat = 42
    static let shackleStroke: CGFloat = 20
    static let keyholeCenter = NSPoint(x: 512, y: 522)
    static let keyholeRadius: CGFloat = 17
    static let keyholeStem = NSRect(x: 505, y: 478, width: 14, height: 30)
}

// Menu bar glyph geometry. Separate layout from the app icon: strokes are
// proportionally thicker so the design stays readable at 18 pt.
// All shapes are drawn as even-odd filled paths (no compositing tricks).
enum Glyph {
    static let cupRect = NSRect(x: 310, y: 330, width: 330, height: 330)
    static let cupRadius: CGFloat = 70
    static let cupStroke: CGFloat = 64
    static let handleCenter = NSPoint(x: 672, y: 505)
    static let handleRadius: CGFloat = 48
    static let handleStroke: CGFloat = 44
    static let saucerRect = NSRect(x: 245, y: 270, width: 460, height: 44)
    static let saucerRadius: CGFloat = 22
    static let lockBodyRect = NSRect(x: 415, y: 470, width: 120, height: 84)
    static let lockRadius: CGFloat = 20
    static let shackleCenter = NSPoint(x: 475, y: 554)
    static let shackleRadius: CGFloat = 36
    static let shackleStroke: CGFloat = 38
    static let keyholeCenter = NSPoint(x: 475, y: 520)
    static let keyholeRadius: CGFloat = 18
    static let keyholeStem = NSRect(x: 467, y: 482, width: 16, height: 26)
    // Bounding box of the content above; the glyph is fitted and centered.
    static let contentBounds = NSRect(x: 245, y: 270, width: 497, height: 390)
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

    // Handle (drawn first so the cup body overlaps its left half).
    let handle = NSBezierPath()
    handle.appendOval(in: NSRect(x: Design.handleCenter.x - Design.handleRadius,
                                 y: Design.handleCenter.y - Design.handleRadius,
                                 width: Design.handleRadius * 2, height: Design.handleRadius * 2))
    handle.lineWidth = Design.handleStroke
    white.setStroke()
    handle.stroke()

    // Saucer: a soft rounded bar under the cup.
    let saucer = NSBezierPath(roundedRect: Design.saucerRect,
                              xRadius: Design.saucerRadius, yRadius: Design.saucerRadius)
    white.setFill()
    saucer.fill()

    // Cup body.
    let cup = NSBezierPath(roundedRect: Design.cupRect,
                           xRadius: Design.cupRadius, yRadius: Design.cupRadius)
    white.setFill()
    cup.fill()

    // Steam: two wisps above the cup.
    steam.setStroke()
    for baseX in Design.steamX {
        let s = NSBezierPath()
        s.lineWidth = Design.steamStroke
        s.lineCapStyle = .round
        s.move(to: NSPoint(x: baseX, y: Design.steamBase))
        s.curve(to: NSPoint(x: baseX - 14, y: Design.steamTip),
                controlPoint1: NSPoint(x: baseX - 26, y: 712),
                controlPoint2: NSPoint(x: baseX + 16, y: 730))
        s.stroke()
    }

    // Padlock on the cup body.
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

func renderGlyphRep(filled: Bool, pixels: Int, previewBackground: NSColor? = nil) -> NSBitmapImageRep {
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
    // At the shipped 18 pt tile this renders the content at 16.2 pt.
    let s = CGFloat(pixels) / 2 * 0.9 / Glyph.contentBounds.width
    let half = CGFloat(pixels) / 4 // point-space center (9 pt at 36 px)
    let t = NSAffineTransform()
    t.translateX(by: half, yBy: half)
    t.scale(by: s)
    t.translateX(by: -Glyph.contentBounds.midX, yBy: -Glyph.contentBounds.midY)
    t.concat()

    let ink = NSColor.black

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

    if filled {
        // Solid cup with the padlock knocked out: one even-odd path
        // (cup + lock body + shackle ring -> transparent lock silhouette).
        let cup = NSBezierPath()
        cup.windingRule = .evenOdd
        cup.append(rounded(Glyph.cupRect, Glyph.cupRadius))
        cup.append(rounded(Glyph.lockBodyRect, Glyph.lockRadius))
        cup.append(shackleRing())
        ink.setFill()
        cup.fill()

        let handle = oval(at: Glyph.handleCenter, radius: Glyph.handleRadius)
        handle.lineWidth = Glyph.handleStroke
        ink.setStroke()
        handle.stroke()

        rounded(Glyph.saucerRect, Glyph.saucerRadius).fill()
    } else {
        // Cup as an even-odd ring (outer minus inner rounded rect).
        let ring = NSBezierPath()
        ring.windingRule = .evenOdd
        ring.append(rounded(Glyph.cupRect, Glyph.cupRadius))
        let inset = Glyph.cupStroke / 2
        ring.append(rounded(Glyph.cupRect.insetBy(dx: inset, dy: inset),
                            Glyph.cupRadius - inset))
        ink.setFill()
        ring.fill()

        let handle = oval(at: Glyph.handleCenter, radius: Glyph.handleRadius)
        handle.lineWidth = Glyph.handleStroke
        ink.setStroke()
        handle.stroke()

        // Saucer.
        rounded(Glyph.saucerRect, Glyph.saucerRadius).fill()

        // Shackle.
        let sh = NSBezierPath()
        sh.appendArc(withCenter: Glyph.shackleCenter, radius: Glyph.shackleRadius,
                     startAngle: 0, endAngle: 180, clockwise: false)
        sh.lineWidth = Glyph.shackleStroke
        sh.lineCapStyle = .round
        sh.stroke()

        // Solid lock body with the keyhole knocked out (even-odd).
        let lock = NSBezierPath()
        lock.windingRule = .evenOdd
        lock.append(rounded(Glyph.lockBodyRect, Glyph.lockRadius))
        lock.append(oval(at: Glyph.keyholeCenter, radius: Glyph.keyholeRadius))
        lock.appendRect(Glyph.keyholeStem)
        ink.setFill()
        lock.fill()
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

// menu bar glyphs
for (name, filled) in [("menubar-icon", false), ("menubar-icon-fill", true)] {
    let glyphPNG = renderGlyphRep(filled: filled, pixels: 36)
        .representation(using: .png, properties: [:])!
    writePNG(glyphPNG, to: "\(outDir)/\(name).png")
    if preview {
        let big = renderGlyphRep(filled: filled, pixels: 512,
                                 previewBackground: color(0xE8EAF2))
            .representation(using: .png, properties: [:])!
        writePNG(big, to: "\(outDir)/preview-\(name).png")
    }
}
