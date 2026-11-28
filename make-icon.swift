import AppKit

// Renders the 1024px app icon: frosted-glass squircle with a green leaf, macOS icon grid.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// soft drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 40, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.withAlphaComponent(0.2).setFill()
shape.fill()
ctx.restoreGState()

// glass body: translucent graphite with a faint green cast
shape.addClip()
NSGradient(colors: [NSColor(calibratedRed: 0.22, green: 0.26, blue: 0.24, alpha: 0.82),
                    NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.09, alpha: 0.90)])!
    .draw(in: rect, angle: -90)

// inner green glow behind the leaf
NSGradient(colors: [NSColor(calibratedRed: 0.35, green: 0.95, blue: 0.45, alpha: 0.38), .clear])!
    .draw(fromCenter: NSPoint(x: size / 2, y: size / 2 - 10), radius: 0,
          toCenter: NSPoint(x: size / 2, y: size / 2 - 10), radius: 360, options: [])

// top specular highlight
let hl = NSBezierPath(ovalIn: CGRect(x: rect.minX - 80, y: rect.midY + 60, width: rect.width + 160, height: rect.height))
NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0.0)])!
    .draw(in: hl, angle: -90)

// leaf symbol
let cfg = NSImage.SymbolConfiguration(pointSize: 360, weight: .medium)
if let leaf = NSImage(systemSymbolName: "iphone.radiowaves.left.and.right", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let tinted = NSImage(size: leaf.size)
    tinted.lockFocus()
    leaf.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    NSGradient(colors: [NSColor(calibratedRed: 0.78, green: 1.0, blue: 0.80, alpha: 1),
                        NSColor(calibratedRed: 0.20, green: 0.85, blue: 0.40, alpha: 1)])!
        .draw(in: NSRect(origin: .zero, size: leaf.size), angle: -90)
    // keep gradient only where the leaf is
    leaf.draw(at: .zero, from: .zero, operation: .destinationIn, fraction: 1)
    tinted.unlockFocus()
    let r = NSRect(x: (size - leaf.size.width) / 2, y: (size - leaf.size.height) / 2,
                   width: leaf.size.width, height: leaf.size.height)
    ctx.setShadow(offset: .zero, blur: 50, color: NSColor(calibratedRed: 0.3, green: 1, blue: 0.4, alpha: 0.6).cgColor)
    tinted.draw(in: r)
}

// thin glass rim
ctx.setShadow(offset: .zero, blur: 0, color: nil)
NSColor.white.withAlphaComponent(0.22).setStroke()
shape.lineWidth = 6
shape.stroke()
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
