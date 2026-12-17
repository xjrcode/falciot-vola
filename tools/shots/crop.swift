import AppKit
// crop <in> <out> x y w h [outWidth]: a region in pixels from the top-left, optionally scaled to a width.
let a = CommandLine.arguments
let cg = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: a[1])))!.cgImage!
let r = CGRect(x: Int(a[3])!, y: Int(a[4])!, width: Int(a[5])!, height: Int(a[6])!)
var img = cg.cropping(to: r)!
if a.count > 7, let w = Int(a[7]) {
    let h = Int((Double(img.height) * Double(w) / Double(img.width)).rounded())
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high; ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); img = ctx.makeImage()!
}
try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
