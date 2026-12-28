import AppKit

// 生成应用图标：深色圆角底板上 3×3 的彩色方块。输出 iconset 目录，由 iconutil 转成 icns。
let outDir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let body = CGRect(x: s * 0.0977, y: s * 0.0977, width: s * 0.8047, height: s * 0.8047)
    let radius = body.width * 0.2237
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [
        CGColor(srgbRed: 0.27, green: 0.30, blue: 0.36, alpha: 1),
        CGColor(srgbRed: 0.11, green: 0.12, blue: 0.16, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    ctx.restoreGState()

    let colors: [(CGFloat, CGFloat, CGFloat)] = [
        (0.98, 0.33, 0.31), (1.00, 0.62, 0.20), (1.00, 0.82, 0.24),
        (0.36, 0.80, 0.42), (0.25, 0.78, 0.78), (0.25, 0.60, 0.98),
        (0.45, 0.45, 0.95), (0.72, 0.42, 0.93), (0.98, 0.40, 0.66),
    ]
    let pad = body.width * 0.17
    let gap = body.width * 0.075
    let tile = (body.width - pad * 2 - gap * 2) / 3
    for i in 0..<9 {
        let col = CGFloat(i % 3)
        let row = CGFloat(2 - i / 3)
        let rect = CGRect(x: body.minX + pad + col * (tile + gap), y: body.minY + pad + row * (tile + gap), width: tile, height: tile)
        let path = CGPath(roundedRect: rect, cornerWidth: tile * 0.26, cornerHeight: tile * 0.26, transform: nil)
        let c = colors[i]
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let g = CGGradient(colorsSpace: nil, colors: [
            CGColor(srgbRed: min(1, c.0 + 0.10), green: min(1, c.1 + 0.10), blue: min(1, c.2 + 0.10), alpha: 1),
            CGColor(srgbRed: c.0 * 0.86, green: c.1 * 0.86, blue: c.2 * 0.86, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
        ctx.restoreGState()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(outDir)/icon_\(name).png"))
}
