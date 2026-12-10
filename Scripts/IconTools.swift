// Helpers for Scripts/make-icon.sh. Compiled by that script; not part of the app.
//
//   IconTools matte <on-black.png> <on-white.png> <out.png>
//       Recovers colour and alpha from two opaque renderings of the same artwork, one over black
//       and one over white (Quick Look renders SVG faithfully but always on an opaque background).
//   IconTools iconset <master.png> <out.iconset> <edge-hex>
//       Writes every size an .icns needs. Each size is drawn at its own resolution: the tile is
//       Apple's continuous-corner rounded rectangle on the macOS grid (824/1024, 22.5 % corner
//       radius) rasterised at that size, filled with <edge-hex> and overlaid with the master
//       clipped to it. macOS 26+ shows an .icns tile at full size only when its outline matches
//       this shape; otherwise it shrinks the art onto a gray plate.
//   IconTools measure <png>
//       Prints the opaque tile's bounding box, to check the grid.
import AppKit
import SwiftUI

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadRGBA(_ path: String) -> (size: Int, pixels: [UInt8]) {
    guard let data = FileManager.default.contents(atPath: path), let rep = NSBitmapImageRep(data: data),
          let image = rep.cgImage else { fail("cannot read \(path)") }
    let size = image.width
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    let ctx = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return (size, pixels)
}

func writePNG(_ image: CGImage, _ path: String) {
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fail("cannot encode \(path)") }
    do { try png.write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path): \(error)") }
}

func matte(_ blackPath: String, _ whitePath: String, _ outPath: String) {
    let (size, black) = loadRGBA(blackPath)
    let (whiteSize, white) = loadRGBA(whitePath)
    guard size == whiteSize else { fail("renderings differ in size") }
    var out = [UInt8](repeating: 0, count: black.count)
    for i in stride(from: 0, to: out.count, by: 4) {
        var difference = 0.0
        for c in 0..<3 { difference += Double(Int(white[i + c]) - Int(black[i + c])) }
        let alpha = min(max(1 - difference / 3 / 255, 0), 1)
        // Premultiplied: the colour over black already is colour × alpha.
        for c in 0..<3 { out[i + c] = UInt8(min(Double(black[i + c]), alpha * 255).rounded()) }
        out[i + 3] = UInt8((alpha * 255).rounded())
    }
    let ctx = CGContext(data: &out, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    writePNG(ctx.makeImage()!, outPath)
}

func color(hex: String) -> CGColor {
    guard let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { fail("bad colour \(hex)") }
    return CGColor(srgbRed: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                   blue: Double(value & 0xFF) / 255, alpha: 1)
}

func iconset(_ masterPath: String, _ outDir: String, _ edgeHex: String) {
    guard let data = FileManager.default.contents(atPath: masterPath), let master = NSBitmapImageRep(data: data)?.cgImage
    else { fail("cannot read \(masterPath)") }
    do { try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true) } catch { fail("\(error)") }
    let edge = color(hex: edgeHex)
    for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let px = points * scale
        let side = Double(px) * 824 / 1024, origin = (Double(px) - side) / 2
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        let tile = RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
            .path(in: CGRect(x: origin, y: origin, width: side, height: side)).cgPath
        ctx.addPath(tile)
        ctx.setFillColor(edge)
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.draw(master, in: CGRect(x: 0, y: 0, width: px, height: px))
        ctx.restoreGState()
        writePNG(ctx.makeImage()!, "\(outDir)/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png")
    }
}

func measure(_ path: String) {
    let (size, pixels) = loadRGBA(path)
    var minX = size, minY = size, maxX = -1, maxY = -1
    for y in 0..<size { for x in 0..<size where pixels[(y * size + x) * 4 + 3] > 127 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    } }
    print("\(path): \(size)×\(size), tile x \(minX)…\(maxX), y \(minY)…\(maxY) (\(maxX - minX + 1)×\(maxY - minY + 1))")
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "matte" where args.count == 4: matte(args[1], args[2], args[3])
case "iconset" where args.count == 4: iconset(args[1], args[2], args[3])
case "measure" where args.count == 2: measure(args[1])
default: fail("usage: IconTools matte <black.png> <white.png> <out.png> | iconset <master.png> <out.iconset> <edge-hex> | measure <png>")
}
