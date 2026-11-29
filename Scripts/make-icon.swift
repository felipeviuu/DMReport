// Dibuja el logo de DMReport (1024×1024) y genera AppIcon.icns.
// Uso: swift Scripts/make-icon.swift <carpeta de salida>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Assets")
let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func roundedRect(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// 1. Fondo: cuadrado redondeado estilo macOS (824 px dentro de 1024) con sombra y degradado.
let bg = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.35))
ctx.addPath(roundedRect(bg, 186)); ctx.setFillColor(color(0x1B1E25)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(roundedRect(bg, 186)); ctx.clip()
let grad = CGGradient(colorsSpace: cs, colors: [color(0x343A47), color(0x15171C)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// brillo sutil arriba (degradado, sin borde)
let shine = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.07), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
ctx.restoreGState()

// 2. Tira de película (naranja) detrás del documento, a la izquierda.
let strip = CGRect(x: 214, y: 236, width: 118, height: 552)
ctx.addPath(roundedRect(strip, 22)); ctx.setFillColor(color(0xE8590C)); ctx.fillPath()
for i in 0..<8 {
    let y = strip.minY + 26 + CGFloat(i) * 66
    ctx.addPath(roundedRect(CGRect(x: strip.minX + 20, y: y, width: 30, height: 34), 7))
    ctx.addPath(roundedRect(CGRect(x: strip.maxX - 50, y: y, width: 30, height: 34), 7))
}
ctx.setFillColor(color(0x1B1E25)); ctx.fillPath()

// 3. Documento (reporte) con esquina doblada.
let doc = CGRect(x: 292, y: 206, width: 452, height: 600)
let fold: CGFloat = 104, r: CGFloat = 34
let page = CGMutablePath()
page.move(to: CGPoint(x: doc.minX + r, y: doc.minY))
page.addLine(to: CGPoint(x: doc.maxX - r, y: doc.minY))
page.addArc(tangent1End: CGPoint(x: doc.maxX, y: doc.minY), tangent2End: CGPoint(x: doc.maxX, y: doc.minY + r), radius: r)
page.addLine(to: CGPoint(x: doc.maxX, y: doc.maxY - fold))
page.addLine(to: CGPoint(x: doc.maxX - fold, y: doc.maxY))
page.addLine(to: CGPoint(x: doc.minX + r, y: doc.maxY))
page.addArc(tangent1End: CGPoint(x: doc.minX, y: doc.maxY), tangent2End: CGPoint(x: doc.minX, y: doc.maxY - r), radius: r)
page.addLine(to: CGPoint(x: doc.minX, y: doc.minY + r))
page.addArc(tangent1End: CGPoint(x: doc.minX, y: doc.minY), tangent2End: CGPoint(x: doc.minX + r, y: doc.minY), radius: r)
page.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.45))
ctx.addPath(page); ctx.setFillColor(color(0xF6F3EC)); ctx.fillPath()
ctx.restoreGState()
// pliegue
let f = CGMutablePath()
f.move(to: CGPoint(x: doc.maxX - fold, y: doc.maxY))
f.addLine(to: CGPoint(x: doc.maxX - fold, y: doc.maxY - fold + 18))
f.addArc(tangent1End: CGPoint(x: doc.maxX - fold, y: doc.maxY - fold), tangent2End: CGPoint(x: doc.maxX - fold + 18, y: doc.maxY - fold), radius: 18)
f.addLine(to: CGPoint(x: doc.maxX, y: doc.maxY - fold))
f.closeSubpath()
ctx.addPath(f); ctx.setFillColor(color(0xD6D0C4)); ctx.fillPath()

// 4. Contenido: título y tres filas de clip (miniatura + líneas de texto).
ctx.addPath(roundedRect(CGRect(x: doc.minX + 48, y: doc.maxY - 92, width: 190, height: 30), 15))
ctx.setFillColor(color(0x23262E)); ctx.fillPath()
ctx.addPath(roundedRect(CGRect(x: doc.minX + 48, y: doc.maxY - 132, width: 120, height: 18), 9))
ctx.setFillColor(color(0xE8590C)); ctx.fillPath()
for i in 0..<3 {
    let y = doc.maxY - 238 - CGFloat(i) * 112
    ctx.addPath(roundedRect(CGRect(x: doc.minX + 48, y: y, width: 118, height: 74), 12))
    ctx.setFillColor(color(0x3A4150)); ctx.fillPath()
    ctx.addPath(roundedRect(CGRect(x: doc.minX + 190, y: y + 46, width: 200, height: 20), 10))
    ctx.setFillColor(color(0x9AA0AC)); ctx.fillPath()
    ctx.addPath(roundedRect(CGRect(x: doc.minX + 190, y: y + 12, width: 140, height: 18), 9))
    ctx.setFillColor(color(0xC9CDD4)); ctx.fillPath()
}

// 5. Sello de verificación.
let c = CGPoint(x: 720, y: 268), rad: CGFloat = 112
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x000000, 0.4))
ctx.addEllipse(in: CGRect(x: c.x - rad - 14, y: c.y - rad - 14, width: (rad + 14) * 2, height: (rad + 14) * 2))
ctx.setFillColor(color(0x1B1E25)); ctx.fillPath()
ctx.restoreGState()
ctx.addEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
ctx.setFillColor(color(0x2F9E44)); ctx.fillPath()
ctx.setStrokeColor(color(0xFFFFFF)); ctx.setLineWidth(30); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: c.x - 52, y: c.y + 2))
ctx.addLine(to: CGPoint(x: c.x - 12, y: c.y - 40))
ctx.addLine(to: CGPoint(x: c.x + 56, y: c.y + 44))
ctx.strokePath()

// Exportar PNG maestro y el set de íconos.
let image = ctx.makeImage()!
func png(_ img: CGImage, size: Int, to url: URL) {
    let c2 = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c2.interpolationQuality = .high
    c2.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
    let rep = NSBitmapImageRep(cgImage: c2.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
png(image, size: 1024, to: out.appendingPathComponent("logo.png"))
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    png(image, size: s, to: iconset.appendingPathComponent("icon_\(s)x\(s).png"))
    png(image, size: s * 2, to: iconset.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "OK: \(out.path)/logo.png y AppIcon.icns" : "iconutil falló")
