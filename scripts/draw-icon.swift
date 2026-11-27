import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 3 else {
    fatalError("Kullanım: swift draw-icon.swift KuyrukTail.png KuyrukTail.icns")
}
let artwork = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
guard let source = CGImageSourceCreateWithURL(artwork as CFURL, nil),
      let tail = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fatalError("Kuyruk simgesinin kaynak resmi okunamadı.")
}
let rgb = CGColorSpaceCreateDeviceRGB()
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: a)
}
func draw(_ size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let tile = CGPath(roundedRect: CGRect(x: 82, y: 82, width: 860, height: 860), cornerWidth: 191, cornerHeight: 191, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .init(width: 0, height: -12), blur: 25, color: color(0.03, 0.13, 0.12, 0.31))
    ctx.addPath(tile); ctx.setFillColor(color(0.085, 0.19, 0.20)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile); ctx.clip()
    let gradient = CGGradient(colorsSpace: rgb, colors: [color(0.19, 0.37, 0.34), color(0.065, 0.14, 0.16)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 140, y: 970), end: CGPoint(x: 810, y: 105), options: [])
    ctx.interpolationQuality = .high
    ctx.draw(tail, in: CGRect(x: 78, y: 78, width: 868, height: 868))
    let bytes = NSMutableData()
    let target = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(target))
    return bytes as Data
}
func chunk(_ type: String, _ payload: Data) -> Data {
    var size = UInt32(payload.count + 8).bigEndian
    var entry = Data(type.utf8)
    withUnsafeBytes(of: &size) { entry.append(contentsOf: $0) }
    entry.append(payload)
    return entry
}
var representations = Data()
for (type, size) in [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)] {
    representations.append(chunk(type, draw(size)))
}
try chunk("icns", representations).write(to: destination, options: .atomic)
