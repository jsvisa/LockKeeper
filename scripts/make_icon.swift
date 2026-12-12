// make_icon.swift — renders all LockKeeper artwork from source.
//
// Outputs (into the directory given as argv[1], default "Resources"):
//   icon-1024.png                    app icon (1024x1024 px, macOS squircle grid)
//   AppIcon.icns                     multi-resolution macOS icon bundle (via iconutil)
//   menubar-icon.png                 outline glyph, dark menu bar (36px = 18pt @2x)
//   menubar-icon-fill.png            filled glyph (keep-awake on), dark bar
//   menubar-icon-off.png             slashed outline (schedule off), dark bar
//   menubar-icon-fill-off.png        slashed filled (schedule off + keep-awake), dark bar
//   menubar-icon*-light.png          matching four glyphs for light menu bars
//
// Design language ("ChronoLock"): a circular chronometer padlock uniting a
// closed machined shackle (lock) with a watch dial set to 12:00-4:00 (the
// 20-minute default auto-lock countdown). Midnight Sapphire, Satin Titanium,
// and Glacier Cyan across both the 1024 px app icon and the 18 pt menu bar
// glyphs.
//
// Pass --preview to also write preview-*.png files next to the outputs.

import AppKit
import CoreGraphics

let outDir = CommandLine.arguments.count > 1 && !CommandLine.arguments[1].hasPrefix("-")
    ? CommandLine.arguments[1] : "Resources"
let preview = CommandLine.arguments.contains("--preview")

try! FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha)
}

// MARK: - Shared Palette (Midnight Sapphire · Satin Titanium · Glacier Cyan)

enum Palette {
    // Menu bar glyphs — dark appearance (e.g. #4A5068 slate, #1E222B dark)
    static let darkNeutral      = rgba(0xF5F7FB)
    static let darkAccent       = rgba(0x38D0FF)
    static let darkAccentOff    = rgba(0x7AD9F7, 0.74)
    static let darkNeutralOffA: CGFloat = 0.62
    static let darkSlash        = rgba(0xF5F7FB, 0.96)

    // Menu bar glyphs — light appearance (e.g. #E8EAF2, #F8F9FC)
    static let lightNeutral     = rgba(0x1C2433)
    static let lightAccent      = rgba(0x0277C2)
    static let lightAccentOff   = rgba(0x0277C2, 0.58)
    static let lightNeutralOffA: CGFloat = 0.54
    static let lightSlash       = rgba(0x1C2433, 0.96)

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
// Designed directly on the 36px pixel grid so the vertical 12:00 hand and
// symmetric shackle uprights snap cleanly to integer pixel columns.

enum Glyph {
    static let grid: CGFloat = 36.0
    static let cx: CGFloat = 18.0
    static let dialY: CGFloat = 14.6
    static let dialRadius: CGFloat = 11.2
    static let ringStroke: CGFloat = 2.5

    static let shackleRadius: CGFloat = 5.0
    static let shackleStroke: CGFloat = 2.4
    static let shackleArcY: CGFloat = 26.9

    static let handAngle: CGFloat = -.pi / 6.0 // 4:00 (matches Design)
    static let outlineHandTop: CGFloat = 5.0
    static let outlineHandSide: CGFloat = 4.6
    static let outlineHandStroke: CGFloat = 2.15

    static let fillHandTop: CGFloat = 5.8
    static let fillHandSide: CGFloat = 5.4
    static let fillHandStroke: CGFloat = 2.3

    // macOS SF-Symbols style 45-degree top-left to bottom-right off slash
    static let slashFrom = CGPoint(x: 5.4, y: 31.4)
    static let slashTo = CGPoint(x: 30.6, y: 6.2)
    static let slashStroke: CGFloat = 2.2
    static let slashMoatWidth: CGFloat = 4.4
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

func renderGlyphRep(filled: Bool, disabled: Bool = false, isDark: Bool,
                    pixels: Int, previewBackground: CGColor? = nil) -> NSBitmapImageRep {
    let ptSize = NSSize(width: CGFloat(pixels) / 2.0, height: CGFloat(pixels) / 2.0) // @2x density
    return makeBitmap(pixelsWide: pixels, pixelsHigh: pixels, pointSize: ptSize) { cg in
        if let bg = previewBackground {
            cg.setFillColor(bg)
            cg.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        }

        // Draw glyph inside a transparency layer when a preview backdrop is present,
        // so CGBlendMode.clear knockouts reveal the backdrop cleanly without punching
        // transparent holes through the preview card itself.
        if previewBackground != nil {
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        let scale = CGFloat(pixels) / Glyph.grid
        cg.saveGState()
        cg.scaleBy(x: scale, y: scale)

        let accent  = isDark ? (disabled ? Palette.darkAccentOff : Palette.darkAccent)
                             : (disabled ? Palette.lightAccentOff : Palette.lightAccent)
        let slashCol = isDark ? Palette.darkSlash : Palette.lightSlash

        let cx = Glyph.cx
        let dialY = Glyph.dialY
        let dialR = Glyph.dialRadius
        let rMid = dialR - Glyph.ringStroke / 2
        let shackleR = Glyph.shackleRadius
        // Analytical intersection of shackle legs with the circular dial midline (seamless join)
        let shackleFootY = dialY + sqrt(max(0, rMid * rMid - shackleR * shackleR))

        // Closed U-shackle + dial structure.
        // In disabled mode, opaque shapes are composited inside per-role
        // transparency layers so overlapping strokes (shackle/ring join) never
        // double-alpha, and in filled mode the dial area is cleared before
        // filling so the shackle never bleeds through a translucent dial.
        let opaqueNeutral = isDark ? Palette.darkNeutral : Palette.lightNeutral
        let neutralAlpha: CGFloat = disabled ? (isDark ? Palette.darkNeutralOffA : Palette.lightNeutralOffA) : 1.0

        let shackle = CGMutablePath()
        let footY = filled ? (dialY + dialR * 0.62) : shackleFootY
        shackle.move(to: CGPoint(x: cx - shackleR, y: footY))
        shackle.addLine(to: CGPoint(x: cx - shackleR, y: Glyph.shackleArcY))
        shackle.addArc(center: CGPoint(x: cx, y: Glyph.shackleArcY), radius: shackleR,
                       startAngle: .pi, endAngle: 0, clockwise: true)
        shackle.addLine(to: CGPoint(x: cx + shackleR, y: footY))

        if filled {
            // 1. Shackle clipped cleanly outside the dial circle
            cg.saveGState()
            cg.setAlpha(neutralAlpha)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setStrokeColor(opaqueNeutral)
            cg.setLineWidth(Glyph.shackleStroke)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.addPath(shackle)
            cg.strokePath()
            cg.setBlendMode(.clear)
            cg.fillEllipse(in: CGRect(x: cx - dialR, y: dialY - dialR,
                                      width: dialR * 2, height: dialR * 2))
            cg.endTransparencyLayer()
            cg.restoreGState()

            // 2. Keep-Awake ON: solid luminous dial with crisp knocked-out 12:00-4:00 hands
            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setFillColor(accent)
            cg.fillEllipse(in: CGRect(x: cx - dialR, y: dialY - dialR,
                                      width: dialR * 2, height: dialR * 2))

            cg.setBlendMode(.clear)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(Glyph.fillHandStroke)
            cg.move(to: CGPoint(x: cx, y: dialY + Glyph.fillHandTop))
            cg.addLine(to: CGPoint(x: cx, y: dialY))
            cg.addLine(to: CGPoint(x: cx + cos(Glyph.handAngle) * Glyph.fillHandSide,
                                   y: dialY + sin(Glyph.handAngle) * Glyph.fillHandSide))
            cg.strokePath()
            cg.endTransparencyLayer()
            cg.restoreGState()
        } else {
            // 1. Seamless shackle + circular dial bezel in one uniform transparency layer
            cg.saveGState()
            cg.setAlpha(neutralAlpha)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setStrokeColor(opaqueNeutral)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(Glyph.shackleStroke)
            cg.addPath(shackle)
            cg.strokePath()

            cg.setLineWidth(Glyph.ringStroke)
            cg.strokeEllipse(in: CGRect(x: cx - rMid, y: dialY - rMid,
                                        width: rMid * 2, height: rMid * 2))
            cg.endTransparencyLayer()
            cg.restoreGState()

            // 2. Schedule ON, Keep-Awake OFF: luminous accent 12:00-4:00 hands
            cg.setStrokeColor(accent)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(Glyph.outlineHandStroke)
            cg.move(to: CGPoint(x: cx, y: dialY + Glyph.outlineHandTop))
            cg.addLine(to: CGPoint(x: cx, y: dialY))
            cg.addLine(to: CGPoint(x: cx + cos(Glyph.handAngle) * Glyph.outlineHandSide,
                                   y: dialY + sin(Glyph.handAngle) * Glyph.outlineHandSide))
            cg.strokePath()
        }

        // macOS SF-Symbols style 45-degree off slash with transparent knockout moat
        if disabled {
            cg.saveGState()
            cg.setBlendMode(.clear)
            cg.setLineCap(.round)
            cg.setLineWidth(Glyph.slashMoatWidth)
            cg.move(to: Glyph.slashFrom)
            cg.addLine(to: Glyph.slashTo)
            cg.strokePath()
            cg.restoreGState()

            cg.saveGState()
            cg.setStrokeColor(slashCol)
            cg.setLineCap(.round)
            cg.setLineWidth(Glyph.slashStroke)
            cg.move(to: Glyph.slashFrom)
            cg.addLine(to: Glyph.slashTo)
            cg.strokePath()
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

// 2. Menu bar glyphs (4 states x 2 palettes = 8 files)
let variants: [(String, Bool, Bool)] = [
    ("menubar-icon", false, false),
    ("menubar-icon-fill", true, false),
    ("menubar-icon-off", false, true),
    ("menubar-icon-fill-off", true, true),
]
for (suffix, isDark) in [("", true), ("-light", false)] {
    for (base, filled, disabled) in variants {
        let rep = renderGlyphRep(filled: filled, disabled: disabled, isDark: isDark, pixels: 36)
        writePNG(rep, to: "\(outDir)/\(base)\(suffix).png")
        if preview {
            let bg = isDark ? rgba(0x4A5068) : rgba(0xE8EAF2)
            let big = renderGlyphRep(filled: filled, disabled: disabled, isDark: isDark,
                                     pixels: 512, previewBackground: bg)
            writePNG(big, to: "\(outDir)/preview-\(isDark ? "" : "light-")\(base).png")
        }
    }
}
