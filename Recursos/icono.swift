import AppKit

// Dibuja el ícono de Plumero: un plumero color paja sobre fondo oscuro (el reverso de Escoba).
let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let straw = NSColor(srgbRed: 0.93, green: 0.72, blue: 0.30, alpha: 1)
let strawDeep = NSColor(srgbRed: 0.80, green: 0.56, blue: 0.14, alpha: 1)
let ink = NSColor(srgbRed: 0.16, green: 0.11, blue: 0.02, alpha: 1)
let inkSoft = NSColor(srgbRed: 0.24, green: 0.17, blue: 0.05, alpha: 1)
let cream = NSColor(srgbRed: 0.99, green: 0.95, blue: 0.84, alpha: 1)

let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
ink.setFill()
tile.fill()
ctx.restoreGState()

ctx.saveGState()
tile.addClip()
inkSoft.setFill()
NSRect(x: 100, y: 100, width: 824, height: 210).fill()

ctx.translateBy(x: 512, y: 512)
ctx.rotate(by: .pi / 5.2)

// Mango, hacia abajo
cream.setFill()
NSBezierPath(roundedRect: NSRect(x: -22, y: -380, width: 44, height: 360), xRadius: 22, yRadius: 22).fill()

// Plumas: un abanico de pétalos, las de atrás más oscuras
func feather(angle: CGFloat, length: CGFloat, width: CGFloat, color: NSColor) {
    ctx.saveGState()
    ctx.rotate(by: angle)
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 0, y: -10))
    path.curve(to: NSPoint(x: 0, y: length), controlPoint1: NSPoint(x: -width, y: length * 0.35), controlPoint2: NSPoint(x: -width * 0.7, y: length * 0.95))
    path.curve(to: NSPoint(x: 0, y: -10), controlPoint1: NSPoint(x: width * 0.7, y: length * 0.95), controlPoint2: NSPoint(x: width, y: length * 0.35))
    color.setFill()
    path.fill()
    ctx.restoreGState()
}
for a in [-0.95, -0.48, 0.0, 0.48, 0.95] { feather(angle: a, length: 330, width: 120, color: strawDeep) }
for a in [-0.70, -0.24, 0.24, 0.70] { feather(angle: a, length: 290, width: 100, color: straw) }

// Faja que une mango y plumas
cream.setFill()
NSBezierPath(roundedRect: NSRect(x: -58, y: -52, width: 116, height: 64), xRadius: 22, yRadius: 22).fill()
ctx.restoreGState()
image.unlockFocus()

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icono.png"
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
