// Dibuja el icono: fondo negro y auricular naranja. swift herramientas/icono.swift <salida.png>
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
let n = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
let conf = NSImage.SymbolConfiguration(pointSize: 300, weight: .semibold)
var hecho = false
if let s = NSImage(systemSymbolName: "phone.fill", accessibilityDescription: nil)?.withSymbolConfiguration(conf) {
    var r = CGRect(origin: .zero, size: s.size)
    if let cg = s.cgImage(forProposedRect: &r, context: nil, hints: nil) {
        let esc = 560.0 / Double(max(cg.width, cg.height))
        let w = Double(cg.width) * esc, h = Double(cg.height) * esc
        let dest = CGRect(x: (Double(n) - w) / 2, y: (Double(n) - h) / 2, width: w, height: h)
        ctx.saveGState()
        ctx.clip(to: dest, mask: cg)
        ctx.setFillColor(CGColor(red: 1.0, green: 0.42, blue: 0.0, alpha: 1))
        ctx.fill(dest)
        ctx.restoreGState()
        hecho = true
    }
}
print(hecho ? "simbolo dibujado" : "SIN SIMBOLO")
let img = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
let d = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, img, nil)
print(CGImageDestinationFinalize(d))
