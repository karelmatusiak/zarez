// Vykreslí ikonu aplikace (1024×1024 PNG). Použití: swift Tools/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Squircle podklad (mřížka ikon macOS: 824 px obsah, 100 px okraj)
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSGradient(colors: [NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.20, alpha: 1),
                    NSColor(calibratedRed: 0.93, green: 0.33, blue: 0.13, alpha: 1)])!
    .draw(in: bg, angle: -90)
ctx.restoreGState()

// „Obrazovka“
let screen = CGRect(x: rect.minX + 110, y: rect.minY + 190, width: rect.width - 220, height: rect.height - 330)
let screenPath = NSBezierPath(roundedRect: screen, xRadius: 46, yRadius: 46)
NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.29, alpha: 1),
                    NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.17, alpha: 1)])!.draw(in: screenPath, angle: -90)

// Výřez nahoře uprostřed (černý, se zaoblenými spodními rohy)
let nw: CGFloat = 470, nh: CGFloat = 250
let notch = NSBezierPath()
let top = screen.maxY, cx = screen.midX
let r: CGFloat = 60
notch.move(to: CGPoint(x: cx - nw / 2 - 18, y: top))
notch.curve(to: CGPoint(x: cx - nw / 2, y: top - 18), controlPoint1: CGPoint(x: cx - nw / 2, y: top), controlPoint2: CGPoint(x: cx - nw / 2, y: top))
notch.line(to: CGPoint(x: cx - nw / 2, y: top - nh + r))
notch.curve(to: CGPoint(x: cx - nw / 2 + r, y: top - nh), controlPoint1: CGPoint(x: cx - nw / 2, y: top - nh), controlPoint2: CGPoint(x: cx - nw / 2, y: top - nh))
notch.line(to: CGPoint(x: cx + nw / 2 - r, y: top - nh))
notch.curve(to: CGPoint(x: cx + nw / 2, y: top - nh + r), controlPoint1: CGPoint(x: cx + nw / 2, y: top - nh), controlPoint2: CGPoint(x: cx + nw / 2, y: top - nh))
notch.line(to: CGPoint(x: cx + nw / 2, y: top - 18))
notch.curve(to: CGPoint(x: cx + nw / 2 + 18, y: top), controlPoint1: CGPoint(x: cx + nw / 2, y: top), controlPoint2: CGPoint(x: cx + nw / 2, y: top))
notch.close()
NSColor.black.setFill()
notch.fill()

// Tři „řádky obsahu“ pod výřezem (naznačují rozbalený panel)
let lineColor = NSColor(calibratedRed: 0.93, green: 0.40, blue: 0.15, alpha: 0.9)
for (i, w) in [CGFloat(330), 250, 290].enumerated() {
    let y = top - 92 - CGFloat(i) * 52
    let p = NSBezierPath(roundedRect: CGRect(x: cx - nw / 2 + 60, y: y, width: w * 0.85, height: 26), xRadius: 13, yRadius: 13)
    (i == 0 ? lineColor : NSColor(calibratedWhite: 0.55, alpha: 1)).setFill()
    p.fill()
}
// Kulatá „tečka“ vpravo (živá aktivita)
NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1).setFill()
NSBezierPath(ovalIn: CGRect(x: cx + nw / 2 - 110, y: top - 104, width: 50, height: 50)).fill()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
