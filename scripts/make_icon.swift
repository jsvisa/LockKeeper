// make_icon.swift — renders all LockKeeper artwork from source.
//
// Outputs (into the directory given as argv[1], default "Resources"):
//   icon-1024.png                        app icon (1024x1024 px, macOS squircle grid)
//   AppIcon.icns                         multi-resolution macOS icon bundle (via iconutil)
//   menubar-icon-locked-<state>.png      menu bar glyphs, dark bar (36px = 18pt @2x)
//   menubar-icon-unlocked-<state>.png      state ∈ { off, active, paused }
//   ...-light.png                        matching six glyphs for light menu bars
//
// Menu bar glyph system (no slash!): two axes, unmistakable at 18 pt —
//   Axis 1 · shackle:  closed & seated  = auto-lock on (effective timeout > 0)
//                      pivoted open     = auto-lock never / paused
//   Axis 2 · body:     outline + keyhole = keep-awake off
//                      solid cyan + bolt = caffeinate actually running
//                      bold amber outline + subtle tint + solid amber bolt
//                                       = configured on, paused by guard
//
// The shackle is always drawn strictly OUTSIDE the body rounded-rect
// (even-odd clip of canvas + body), so no leg stubs ever show through a
// translucent body and every seam at the body edge is razor sharp.
//
// Design language ("ChronoLock"): Midnight Sapphire, Satin Titanium, and
// Glacier Cyan; the locked-active body reuses the brand cyan so the menu bar
// reads as part of the same family as the 1024 px app icon.
//
// Pass --preview to also write preview-menubar-sheet.png: all six states on
// realistic dark (#232732) and light (#E8EAF0) menu bar strips at large
// readable scale.

import AppKit
import CoreGraphics

let outDir = CommandLine.arguments.count > 1 && !CommandLine.arguments[1].hasPrefix("-")
    ? CommandLine.arguments[1] : "Resources"
// --preview-out <file> writes the preview sheet to an explicit path (and
// implies --preview), so render scripts can keep preview PNGs out of Resources/.
let previewOutIdx = CommandLine.arguments.firstIndex(of: "--preview-out")
let previewOut: String? = previewOutIdx.flatMap {
    $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil
}
let preview = CommandLine.arguments.contains("--preview") || previewOut != nil

try! FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha)
}

// MARK: - Shared Palette (Midnight Sapphire · Satin Titanium · Glacier Cyan)

enum Palette {
    // Menu bar glyphs — dark menu bar
    static let darkNeutral  = rgba(0xF5F7FB)
    static let darkCyan     = rgba(0x38D0FF)
    static let darkAmber    = rgba(0xF59E0B)
    static let darkAmberTint = rgba(0xF59E0B, 0.16)

    // Menu bar glyphs — light menu bar
    static let lightNeutral = rgba(0x1C2433)
    static let lightCyan    = rgba(0x0277C2)
    static let lightAmber   = rgba(0xD97706)
    static let lightAmberTint = rgba(0xD97706, 0.12)

    // Preview strips
    static let stripDark  = rgba(0x232732)
    static let stripLight = rgba(0xE8EAF0)

    // App icon surfaces & highlights
    static let bgTop     = rgba(0x233E6B)
    static let bgMid     = rgba(0x122342)
    static let bgBot     = rgba(0x081224)
    static let faceTop   = rgba(0x152D50)
    static let faceBot   = rgba(0x081326)
    static let glow      = rgba(0x38BDF8, 0.36)
    static let accentHi  = rgba(0xC8ECFF)
    static let accentMid = rgba(0x38D0FF)
    static let accentLo  = rgba(0x0284C7)
}

// MARK: - App Icon Geometry (1024x1024 canvas, y-up, macOS squircle grid)

enum Design {
    static let canvas: CGFloat = 1024
    static let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let squircleExponent: CGFloat = 4.6

    static let dialCenter = CGPoint(x: 512, y: 424)
    static let dialRadius: CGFloat = 238
    static let bezelWidth: CGFloat = 38
    static let faceRadius: CGFloat = dialRadius - bezelWidth

    static let shackleRadius: CGFloat = 112
    static let shackleArcY: CGFloat = 688
    static let shackleStroke: CGFloat = 54

    // 12:00 -> 4:00 (120 deg clockwise = 20-minute default AC idle timeout)
    static let scheduleEndAngle: CGFloat = -.pi / 6.0
    static let arcTrackRadius: CGFloat = faceRadius - 42
}

// MARK: - Menu Bar Glyph Geometry (canonical 36x36 px = 18pt @2x, y-up)
// Designed directly on the 36px pixel grid so the vertical shackle uprights
// snap cleanly to integer pixel columns.

enum Glyph {
    static let grid: CGFloat = 36.0
    static let cx: CGFloat = 18.0

    // Padlock body (rounded rectangle): x 10..26, y 6.5..17.5
    static let bodyX: CGFloat = 10.0
    static let bodyW: CGFloat = 16.0
    static let bodyY: CGFloat = 6.5
    static let bodyH: CGFloat = 11.0
    static let bodyRadius: CGFloat = 3.0
    static let bodyStroke: CGFloat = 2.2

    // Shackle (U-arch): closed = legs seated 1.7px into the body top
    static let shackleRadius: CGFloat = 4.6
    static let shackleStroke: CGFloat = 2.4
    static let shackleArcY: CGFloat = 23.8
    static let shackleFootY: CGFloat = 15.8
    // Open shackle: pivot on the seated right leg tip, lean the arch right so
    // the left leg lifts off the body with a clear gap.
    static let openAngle: CGFloat = 32.0 * .pi / 180.0

    // Keyhole (outline .off state)
    static let keyholeCenter = CGPoint(x: 18.0, y: 12.8)
    static let keyholeRadius: CGFloat = 1.5
    static let keyholeStemW: CGFloat = 2.2
    static let keyholeStemBottom: CGFloat = 8.4

    // Lightning bolt (knocked out of active/paused bodies)
    static let bolt: [CGPoint] = [
        CGPoint(x: 18.4, y: 16.2),
        CGPoint(x: 14.2, y: 11.2),
        CGPoint(x: 18.0, y: 11.2),
        CGPoint(x: 17.6, y: 7.8),
        CGPoint(x: 21.8, y: 12.8),
        CGPoint(x: 18.0, y: 12.8),
    ]
}

// Keep-awake runtime state mirrored from the app (the script is standalone).
enum KAState {
    case off
    case active
    case paused
}

// MARK: - CoreGraphics helpers

func makeBitmap(pixelsWide: Int, pixelsHigh: Int, pointSize: NSSize? = nil,
                draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelsWide,
        pixelsHigh: pixelsHigh,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    // Keep 1:1 pixel coordinates while drawing; apply logical @2x pointSize afterwards
    // so NSGraphicsContext does not inject an extra backing scale transform.
    rep.size = NSSize(width: pixelsWide, height: pixelsHigh)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.interpolationQuality = .high
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    draw(cg)
    NSGraphicsContext.restoreGraphicsState()
    if let pt = pointSize {
        rep.size = pt
    }
    return rep
}

func squirclePath(in rect: CGRect, n: CGFloat = Design.squircleExponent) -> CGPath {
    let cx = rect.midX, cy = rect.midY
    let rx = rect.width / 2, ry = rect.height / 2
    let path = CGMutablePath()
    let steps = 256
    for i in 0...steps {
        let theta = CGFloat(i) / CGFloat(steps) * 2.0 * .pi
        let ct = cos(theta), st = sin(theta)
        let x = cx + rx * (ct >= 0 ? 1 : -1) * pow(abs(ct), 2.0 / n)
        let y = cy + ry * (st >= 0 ? 1 : -1) * pow(abs(st), 2.0 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
        else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func drawLinearGradient(_ cg: CGContext, colors: [CGColor], locations: [CGFloat],
                        start: CGPoint, end: CGPoint) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations)!
    cg.drawLinearGradient(grad, start: start, end: end,
                          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGradient(_ cg: CGContext, colors: [CGColor], locations: [CGFloat],
                        center: CGPoint, radius: CGFloat) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations)!
    cg.drawRadialGradient(grad, startCenter: center, startRadius: 0,
                          endCenter: center, endRadius: radius,
                          options: [.drawsAfterEndLocation])
}

// MARK: - App Icon Renderer

func renderAppIconRep(pixels: Int) -> NSBitmapImageRep {
    makeBitmap(pixelsWide: pixels, pixelsHigh: pixels) { cg in
        cg.saveGState()
        cg.scaleBy(x: CGFloat(pixels) / Design.canvas, y: CGFloat(pixels) / Design.canvas)

        let sq = squirclePath(in: Design.squircleRect)

        // Soft macOS elevation drop shadow
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: rgba(0x000000, 0.38))
        cg.setFillColor(Palette.bgBot)
        cg.addPath(sq)
        cg.fillPath()
        cg.restoreGState()

        // Deep Midnight Sapphire squircle body
        cg.saveGState()
        cg.addPath(sq)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [Palette.bgTop, Palette.bgMid, Palette.bgBot],
                           locations: [0.0, 0.50, 1.0],
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100))
        // Overhead atmospheric sheen
        drawRadialGradient(cg,
                           colors: [rgba(0x93C5FD, 0.13), rgba(0x93C5FD, 0.0)],
                           locations: [0.0, 1.0],
                           center: CGPoint(x: 512, y: 900), radius: 520)
        // Ambient cyan halo behind chronometer dial
        drawRadialGradient(cg,
                           colors: [Palette.glow, rgba(0x000000, 0.0)],
                           locations: [0.0, 1.0],
                           center: CGPoint(x: 512, y: 440), radius: 430)

        // Directional inner rim border (catches light cleanly in both Dark and Light Docks)
        let rimPath = sq.copy(strokingWithWidth: 7, lineCap: .round, lineJoin: .round, miterLimit: 4)
        cg.saveGState()
        cg.addPath(rimPath)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [rgba(0xFFFFFF, 0.32), rgba(0x93C5FD, 0.12), rgba(0x38BDF8, 0.18)],
                           locations: [0.0, 0.55, 1.0],
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100))
        cg.restoreGState()
        cg.restoreGState()

        let cx = Design.dialCenter.x
        let cy = Design.dialCenter.y
        let dialR = Design.dialRadius
        let faceR = Design.faceRadius
        let shackleR = Design.shackleRadius
        let shackleArcY = Design.shackleArcY
        let endAng = Design.scheduleEndAngle

        // 1. Machined Satin-Titanium Shackle
        let shackle = CGMutablePath()
        shackle.move(to: CGPoint(x: cx - shackleR, y: cy + dialR - 46))
        shackle.addLine(to: CGPoint(x: cx - shackleR, y: shackleArcY))
        shackle.addArc(center: CGPoint(x: cx, y: shackleArcY), radius: shackleR,
                       startAngle: .pi, endAngle: 0, clockwise: true)
        shackle.addLine(to: CGPoint(x: cx + shackleR, y: cy + dialR - 46))
        let strokedShackle = shackle.copy(strokingWithWidth: Design.shackleStroke,
                                          lineCap: .round, lineJoin: .round, miterLimit: 4)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: rgba(0x000000, 0.50))
        cg.setFillColor(rgba(0xCBD5E1))
        cg.addPath(strokedShackle)
        cg.fillPath()
        cg.restoreGState()

        cg.saveGState()
        cg.addPath(strokedShackle)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [rgba(0xFFFFFF), rgba(0xE2E8F0), rgba(0x94A3B8), rgba(0x526278)],
                           locations: [0.0, 0.34, 0.76, 1.0],
                           start: CGPoint(x: cx - 50, y: 845), end: CGPoint(x: cx + 40, y: 585))
        // Smooth radial specular highlight across the top of the arch (no hard line-cap seams)
        drawRadialGradient(cg,
                           colors: [rgba(0xFFFFFF, 0.62), rgba(0xFFFFFF, 0.0)],
                           locations: [0.0, 1.0],
                           center: CGPoint(x: cx, y: shackleArcY + shackleR + 18), radius: 130)
        // Soft ambient occlusion where the shackle legs seat into the circular bezel
        drawLinearGradient(cg,
                           colors: [rgba(0x091224, 0.0), rgba(0x091224, 0.44)],
                           locations: [0.0, 1.0],
                           start: CGPoint(x: cx, y: cy + dialR + 28), end: CGPoint(x: cx, y: cy + dialR - 22))
        cg.restoreGState()

        // 2. Machined Circular Watch Bezel + Inner Chamfer
        let outerOval = CGRect(x: cx - dialR, y: cy - dialR, width: dialR * 2, height: dialR * 2)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -22), blur: 40, color: rgba(0x000000, 0.56))
        cg.setFillColor(rgba(0xCBD5E1))
        cg.fillEllipse(in: outerOval)
        cg.restoreGState()

        cg.saveGState()
        cg.addEllipse(in: outerOval)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [rgba(0xFFFFFF), rgba(0xDEE6F0), rgba(0x9AA9BE), rgba(0x5C6C84)],
                           locations: [0.0, 0.30, 0.72, 1.0],
                           start: CGPoint(x: cx - 85, y: cy + dialR), end: CGPoint(x: cx + 85, y: cy - dialR))
        cg.setStrokeColor(rgba(0xFFFFFF, 0.80))
        cg.setLineWidth(5)
        cg.strokeEllipse(in: outerOval.insetBy(dx: 3, dy: 3))
        cg.restoreGState()

        // Inner CNC chamfer step leading down into the sapphire face
        let chamferOval = CGRect(x: cx - faceR - 8, y: cy - faceR - 8,
                                 width: (faceR + 8) * 2, height: (faceR + 8) * 2)
        cg.saveGState()
        cg.addEllipse(in: chamferOval)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [rgba(0x3B4B63), rgba(0xD5E0EC)],
                           locations: [0.0, 1.0],
                           start: CGPoint(x: cx, y: cy + faceR + 8), end: CGPoint(x: cx, y: cy - faceR - 8))
        cg.restoreGState()

        // 3. Recessed Deep Sapphire Watch Face
        let faceOval = CGRect(x: cx - faceR, y: cy - faceR, width: faceR * 2, height: faceR * 2)
        cg.saveGState()
        cg.addEllipse(in: faceOval)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [Palette.faceTop, Palette.faceBot],
                           locations: [0.0, 1.0],
                           start: CGPoint(x: cx, y: cy + faceR), end: CGPoint(x: cx, y: cy - faceR))

        // Luminous 20-minute countdown sector wedge (12:00 -> 4:00), neatly bounded inside the tick ring
        let wedge = CGMutablePath()
        wedge.move(to: CGPoint(x: cx, y: cy))
        wedge.addArc(center: CGPoint(x: cx, y: cy), radius: Design.arcTrackRadius,
                     startAngle: .pi / 2, endAngle: endAng, clockwise: true)
        wedge.closeSubpath()
        cg.saveGState()
        cg.addPath(wedge)
        cg.clip()
        drawRadialGradient(cg,
                           colors: [Palette.accentMid.copy(alpha: 0.42)!, Palette.accentMid.copy(alpha: 0.12)!],
                           locations: [0.0, 1.0],
                           center: CGPoint(x: cx, y: cy), radius: Design.arcTrackRadius)
        cg.restoreGState()

        // Curved sapphire crystal glass sheen across top half
        cg.saveGState()
        let glassRect = CGRect(x: cx - faceR * 1.15, y: cy + faceR * 0.08,
                               width: faceR * 2.3, height: faceR * 1.4)
        cg.addEllipse(in: glassRect)
        cg.clip()
        drawLinearGradient(cg,
                           colors: [rgba(0xFFFFFF, 0.15), rgba(0xFFFFFF, 0.02)],
                           locations: [0.0, 1.0],
                           start: CGPoint(x: cx, y: cy + faceR), end: CGPoint(x: cx, y: cy + 12))
        cg.restoreGState()

        // Recessed inner bezel cast shadow
        cg.setStrokeColor(rgba(0x000000, 0.48))
        cg.setLineWidth(14)
        cg.strokeEllipse(in: faceOval.insetBy(dx: -4, dy: -4))
        cg.restoreGState()

        // 4. Precision 12-hour dial indices (clean outer perimeter, zero overlap with schedule arc)
        for i in 0..<12 {
            let ang = CGFloat(i) * (.pi / 6.0)
            let isMajor = (i % 3 == 0)
            let r1 = faceR - (isMajor ? 27 : 20)
            let r2 = faceR - 10
            cg.setStrokeColor(rgba(0xE2E8F0, isMajor ? 0.90 : 0.36))
            cg.setLineWidth(isMajor ? 7.5 : 4.5)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: cx + cos(ang) * r1, y: cy + sin(ang) * r1))
            cg.addLine(to: CGPoint(x: cx + cos(ang) * r2, y: cy + sin(ang) * r2))
            cg.strokePath()
        }

        // 5. Glowing schedule sweep arc on its own concentric inner track (12:00 -> 4:00)
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 18, color: Palette.accentMid.copy(alpha: 0.85)!)
        cg.setStrokeColor(Palette.accentMid)
        cg.setLineWidth(11)
        cg.setLineCap(.round)
        cg.addArc(center: CGPoint(x: cx, y: cy), radius: Design.arcTrackRadius,
                  startAngle: .pi / 2, endAngle: endAng, clockwise: true)
        cg.strokePath()
        cg.restoreGState()

        // 6. Luminous 12:00 & 4:00 baton hands + center jewel cap
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -5), blur: 18,
                     color: Palette.accentMid.copy(alpha: 0.70)!)

        cg.setStrokeColor(Palette.accentHi)
        cg.setLineWidth(28)
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: cx, y: cy))
        cg.addLine(to: CGPoint(x: cx, y: cy + 104))
        cg.strokePath()

        cg.setStrokeColor(Palette.accentMid)
        cg.setLineWidth(28)
        cg.move(to: CGPoint(x: cx, y: cy))
        cg.addLine(to: CGPoint(x: cx + cos(endAng) * 98, y: cy + sin(endAng) * 98))
        cg.strokePath()

        // Machined center jewel pin
        cg.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: rgba(0x000000, 0.45))
        cg.setFillColor(rgba(0xFFFFFF))
        cg.fillEllipse(in: CGRect(x: cx - 22, y: cy - 22, width: 44, height: 44))
        cg.setShadow(offset: .zero, blur: 0, color: nil)
        cg.setFillColor(Palette.accentLo)
        cg.fillEllipse(in: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18))
        cg.restoreGState()

        cg.restoreGState()
    }
}

// MARK: - Menu Bar Glyph Renderer (colored non-template, dual dark/light palettes)

func shacklePath(autoLockActive: Bool) -> CGPath {
    let legs = CGMutablePath()
    legs.move(to: CGPoint(x: Glyph.cx - Glyph.shackleRadius, y: Glyph.shackleFootY))
    legs.addLine(to: CGPoint(x: Glyph.cx - Glyph.shackleRadius, y: Glyph.shackleArcY))
    legs.addArc(center: CGPoint(x: Glyph.cx, y: Glyph.shackleArcY),
                radius: Glyph.shackleRadius, startAngle: .pi, endAngle: 0, clockwise: true)
    legs.addLine(to: CGPoint(x: Glyph.cx + Glyph.shackleRadius, y: Glyph.shackleFootY))
    guard !autoLockActive else { return legs }
    // Open: pivot on the seated right leg tip and lean the arch right, so the
    // left leg lifts off the body with an unmistakable gap.
    let px = Glyph.cx + Glyph.shackleRadius
    let py = Glyph.shackleFootY
    var t = CGAffineTransform(translationX: -px, y: -py)
        .concatenating(CGAffineTransform(rotationAngle: -Glyph.openAngle))
        .concatenating(CGAffineTransform(translationX: px, y: py))
    return legs.copy(using: &t) ?? legs as CGPath
}

func bodyRect() -> CGRect {
    CGRect(x: Glyph.bodyX, y: Glyph.bodyY, width: Glyph.bodyW, height: Glyph.bodyH)
}

func renderGlyphRep(autoLockActive: Bool, state: KAState, isDark: Bool,
                    pixels: Int, previewBackground: CGColor? = nil) -> NSBitmapImageRep {
    let ptSize = NSSize(width: CGFloat(pixels) / 2.0, height: CGFloat(pixels) / 2.0) // @2x density
    return makeBitmap(pixelsWide: pixels, pixelsHigh: pixels, pointSize: ptSize) { cg in
        if let bg = previewBackground {
            cg.setFillColor(bg)
            cg.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        }

        // Draw the glyph inside a transparency layer when a preview backdrop
        // is present, so CGBlendMode.clear knockouts reveal the backdrop
        // cleanly without punching holes through the preview strip itself.
        if previewBackground != nil {
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        let scale = CGFloat(pixels) / Glyph.grid
        cg.saveGState()
        cg.scaleBy(x: scale, y: scale)

        let neutral = isDark ? Palette.darkNeutral : Palette.lightNeutral
        let accent = isDark ? Palette.darkCyan : Palette.lightCyan
        let amber = isDark ? Palette.darkAmber : Palette.lightAmber
        let amberTint = isDark ? Palette.darkAmberTint : Palette.lightAmberTint

        // 1. Shackle (always neutral: the auto-lock axis), drawn strictly
        // OUTSIDE the body rounded-rect. Even-odd clip of canvas + body:
        // no leg stubs can ever show through a translucent body fill, and
        // legs meet the body edge with a razor-sharp seam on every state.
        let body = bodyRect()
        let clip = CGMutablePath()
        clip.addRect(CGRect(x: 0, y: 0, width: Glyph.grid, height: Glyph.grid))
        clip.addPath(CGPath(roundedRect: body, cornerWidth: Glyph.bodyRadius,
                           cornerHeight: Glyph.bodyRadius, transform: nil))
        cg.saveGState()
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.addPath(clip)
        cg.clip(using: .evenOdd)
        cg.setStrokeColor(neutral)
        cg.setLineWidth(Glyph.shackleStroke)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.addPath(shacklePath(autoLockActive: autoLockActive))
        cg.strokePath()
        cg.endTransparencyLayer()
        cg.restoreGState()

        // 2. Body (the keep-awake runtime axis).
        switch state {
        case .off:
            // Monochrome outline body with a crisp keyhole inside.
            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setStrokeColor(neutral)
            cg.setLineWidth(Glyph.bodyStroke)
            cg.setLineJoin(.round)
            cg.addPath(CGPath(roundedRect: body, cornerWidth: Glyph.bodyRadius,
                             cornerHeight: Glyph.bodyRadius, transform: nil))
            cg.strokePath()
            cg.setFillColor(neutral)
            cg.fillEllipse(in: CGRect(x: Glyph.keyholeCenter.x - Glyph.keyholeRadius,
                                      y: Glyph.keyholeCenter.y - Glyph.keyholeRadius,
                                      width: Glyph.keyholeRadius * 2, height: Glyph.keyholeRadius * 2))
            cg.fill(CGRect(x: Glyph.keyholeCenter.x - Glyph.keyholeStemW / 2,
                           y: Glyph.keyholeStemBottom,
                           width: Glyph.keyholeStemW,
                           height: Glyph.keyholeCenter.y - Glyph.keyholeStemBottom))
            cg.endTransparencyLayer()
            cg.restoreGState()

        case .active:
            // Solid cyan body with a razor-sharp knocked-out lightning bolt.
            // The fill covers the body edge, so the shackle seat reads clean.
            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            let rounded = CGPath(roundedRect: body, cornerWidth: Glyph.bodyRadius,
                                 cornerHeight: Glyph.bodyRadius, transform: nil)
            cg.addPath(rounded)
            cg.setFillColor(accent)
            cg.fillPath()
            cg.addPath(rounded)
            cg.setStrokeColor(accent)
            cg.setLineWidth(Glyph.bodyStroke)
            cg.setLineJoin(.round)
            cg.strokePath()

            // Knock the bolt out with .clear inside this layer so the bar
            // shows through the shape.
            cg.setBlendMode(.clear)
            cg.setFillColor(rgba(0x000000))
            cg.addLines(between: Glyph.bolt)
            cg.closePath()
            cg.fillPath()
            cg.endTransparencyLayer()
            cg.restoreGState()

        case .paused:
            // Bold amber outline + subtle tint + SOLID amber bolt: crisp at
            // 18 pt on both dark and light bars (a knocked-out bolt against
            // a pale tint has almost no contrast in light mode).
            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            let rounded = CGPath(roundedRect: body, cornerWidth: Glyph.bodyRadius,
                                 cornerHeight: Glyph.bodyRadius, transform: nil)
            cg.addPath(rounded)
            cg.setFillColor(amberTint)
            cg.fillPath()
            cg.addPath(rounded)
            cg.setStrokeColor(amber)
            cg.setLineWidth(Glyph.bodyStroke)
            cg.setLineJoin(.round)
            cg.strokePath()

            cg.setBlendMode(.normal)
            cg.setFillColor(amber)
            cg.addLines(between: Glyph.bolt)
            cg.closePath()
            cg.fillPath()
            cg.endTransparencyLayer()
            cg.restoreGState()
        }

        cg.restoreGState()

        if previewBackground != nil {
            cg.endTransparencyLayer()
        }
    }
}

// MARK: - Output Generation

func writePNG(_ rep: NSBitmapImageRep, to path: String) {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("failed to encode PNG for \(path)\n", stderr)
        exit(1)
    }
    try! data.write(to: URL(fileURLWithPath: path))
    print("wrote \(path)")
}

// 1. App icon PNG (1024x1024) + multi-resolution AppIcon.icns
let appIcon1024 = renderAppIconRep(pixels: 1024)
writePNG(appIcon1024, to: "\(outDir)/icon-1024.png")

let iconsetDir = "\(outDir)/AppIcon.iconset"
try? FileManager.default.removeItem(atPath: iconsetDir)
try! FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)
let iconsetSlots: [(String, Int)] = [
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
for (name, px) in iconsetSlots {
    let rep = px == 1024 ? appIcon1024 : renderAppIconRep(pixels: px)
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(iconsetDir)/\(name)"))
}
let icnsPath = "\(outDir)/AppIcon.icns"
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir, "-o", icnsPath]
try! iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(atPath: iconsetDir)
if iconutil.terminationStatus != 0 {
    fputs("iconutil failed with exit status \(iconutil.terminationStatus)\n", stderr)
    exit(1)
}
print("wrote \(icnsPath)")

// 2. Menu bar glyphs (6 states x 2 palettes = 12 files), plus removal of the
// obsolete dial/slash assets so no dead files linger in the bundle.
for legacy in ["menubar-icon", "menubar-icon-fill", "menubar-icon-off", "menubar-icon-fill-off"] {
    for suffix in ["", "-light"] {
        try? FileManager.default.removeItem(atPath: "\(outDir)/\(legacy)\(suffix).png")
    }
}

let glyphStates: [(lock: String, autoLockActive: Bool, state: KAState, kindName: String)] = [
    ("locked", true, .off, "off"),
    ("locked", true, .active, "active"),
    ("locked", true, .paused, "paused"),
    ("unlocked", false, .off, "off"),
    ("unlocked", false, .active, "active"),
    ("unlocked", false, .paused, "paused"),
]
for (suffix, isDark) in [("", true), ("-light", false)] {
    for variant in glyphStates {
        let name = "menubar-icon-\(variant.lock)-\(variant.kindName)"
        let rep = renderGlyphRep(autoLockActive: variant.autoLockActive,
                                 state: variant.state, isDark: isDark, pixels: 36)
        writePNG(rep, to: "\(outDir)/\(name)\(suffix).png")
    }
}

// 3. Preview sheet: all six states on realistic dark and light menu bar
// strips at large readable scale (only with --preview).
if preview {
    let cell: CGFloat = 144          // glyph drawn at 4x of the 36px grid
    let cellGap: CGFloat = 16
    let captionH: CGFloat = 30
    let padX: CGFloat = 24
    let padTop: CGFloat = 20
    let stripGap: CGFloat = 30
    let stripW = padX * 2 + CGFloat(glyphStates.count) * cell + CGFloat(glyphStates.count - 1) * cellGap
    let stripH = padTop + cell + captionH
    let sheetW = stripW
    let sheetH = stripH * 2 + stripGap + 20

    func captionText(_ s: String, isDark: Bool) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: isDark
                ? NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.98, alpha: 0.85)
                : NSColor(calibratedRed: 0.11, green: 0.14, blue: 0.20, alpha: 0.85),
        ])
    }

    let sheet = makeBitmap(pixelsWide: Int(sheetW * 2), pixelsHigh: Int(sheetH * 2),
                           pointSize: NSSize(width: sheetW, height: sheetH)) { cg in
        cg.scaleBy(x: 2, y: 2)
        cg.interpolationQuality = .high
        for (row, darkStrip) in [true, false].enumerated() {
            let stripColor = darkStrip ? Palette.stripDark : Palette.stripLight
            let stripY = CGFloat(1 - row) * (stripH + stripGap) + 10
            cg.saveGState()
            cg.setFillColor(stripColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: 0, y: stripY, width: stripW, height: stripH),
                              cornerWidth: 12, cornerHeight: 12, transform: nil))
            cg.fillPath()
            cg.restoreGState()

            for (i, variant) in glyphStates.enumerated() {
                let x = padX + CGFloat(i) * (cell + cellGap)
                let img = NSImage(size: NSSize(width: cell, height: cell))
                img.addRepresentation(renderGlyphRep(autoLockActive: variant.autoLockActive,
                                                     state: variant.state,
                                                     isDark: darkStrip,
                                                     pixels: 288,
                                                     previewBackground: stripColor))
                img.draw(in: CGRect(x: x, y: stripY + padTop, width: cell, height: cell))
                let caption = captionText("\(variant.lock) · \(variant.kindName)", isDark: darkStrip)
                let cs = caption.size()
                caption.draw(at: NSPoint(x: x + (cell - cs.width) / 2,
                                         y: stripY + padTop + cell + 8))
            }
        }
    }
    writePNG(sheet, to: previewOut ?? "\(outDir)/preview-menubar-sheet.png")
}
