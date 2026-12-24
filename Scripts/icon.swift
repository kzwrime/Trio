import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) }

    context.saveGState()
    context.addPath(rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186))
    context.clip()
    let gradient = CGGradient(colorsSpace: nil, colors: [color(0.36, 0.67, 1), color(0.1, 0.36, 0.95)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.restoreGState()

    for (index, alpha) in [CGFloat(0.35), 0.6, 1].enumerated() {
        let offset = CGFloat(index) * 82
        let rect = CGRect(x: 238 + offset, y: 432 - offset, width: 384, height: 296)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 28, color: color(0, 0.1, 0.4, 0.28))
        context.setFillColor(color(1, 1, 1, alpha))
        context.addPath(rounded(rect, 56))
        context.fillPath()
        context.restoreGState()
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: output.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: output.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
