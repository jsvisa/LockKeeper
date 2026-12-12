// make_icon.swift — renders the LockKeeper app icon (1024x1024 PNG).
//
// Design: flat, Apple-style rounded square in deep navy; a white coffee cup
// (keep awake) with a gold padlock on its body (lock scheduling), steam above.
//
// Usage: swift scripts/make_icon.swift Resources/icon-1024.png

import AppKit

let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Resources/icon-1024.png"

let size: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

let navyTop = color(0x3946B0)
let navyBottom = color(0x10163F)
let white = color(0xF7F9FF)
let steam = color(0xF7F9FF, 0.55)
let gold = color(0xFFC53D)
let goldDark = color(0xE8AC1F)
let keyhole = color(0x142060)

let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocusFlipped(false)

// Background: rounded square with a vertical gradient.
let bgRect = NSRect(x: 0, y: 0, width: size, height: size)
let bg = NSBezierPath(roundedRect: bgRect, xRadius: 224, yRadius: 224)
bg.addClip()
let gradient = NSGradient(starting: navyTop, ending: navyBottom)!
gradient.draw(in: bg, angle: -90)

// Handle (drawn first so the cup body overlaps its left half).
let handleCenter = NSPoint(x: 700, y: 522)
let handle = NSBezierPath()
handle.appendOval(in: NSRect(x: handleCenter.x - 58, y: handleCenter.y - 58,
                             width: 116, height: 116))
handle.lineWidth = 26
white.setStroke()
handle.stroke()

// Saucer: a soft rounded bar under the cup.
let saucer = NSBezierPath(roundedRect: NSRect(x: 296, y: 306, width: 432, height: 44),
                          xRadius: 22, yRadius: 22)
white.setFill()
saucer.fill()

// Cup body.
let cup = NSBezierPath(roundedRect: NSRect(x: 352, y: 350, width: 320, height: 310),
                       xRadius: 38, yRadius: 38)
white.setFill()
cup.fill()

// Steam: two wisps above the cup.
steam.setStroke()
for baseX in [468.0, 556.0] {
    let s = NSBezierPath()
    s.lineWidth = 18
    s.lineCapStyle = .round
    s.move(to: NSPoint(x: baseX, y: 690))
    s.curve(to: NSPoint(x: baseX - 14, y: 762),
            controlPoint1: NSPoint(x: baseX - 26, y: 712),
            controlPoint2: NSPoint(x: baseX + 16, y: 730))
    s.stroke()
}

// Padlock on the cup body.
// Shackle: top half circle sitting on the lock body.
let shackle = NSBezierPath()
shackle.lineWidth = 20
shackle.lineCapStyle = .round
goldDark.setStroke()
shackle.appendArc(withCenter: NSPoint(x: 512, y: 560), radius: 42,
                  startAngle: 0, endAngle: 180, clockwise: false)
shackle.stroke()

// Lock body.
let lockBody = NSBezierPath(roundedRect: NSRect(x: 446, y: 458, width: 132, height: 102),
                            xRadius: 22, yRadius: 22)
gold.setFill()
lockBody.fill()

// Keyhole.
keyhole.setFill()
let hole = NSBezierPath()
hole.appendOval(in: NSRect(x: 512 - 17, y: 522 - 17, width: 34, height: 34))
hole.appendRect(NSRect(x: 512 - 7, y: 478, width: 14, height: 30))
hole.fill()

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    print("failed to render PNG")
    exit(1)
}
try! png.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath)")
