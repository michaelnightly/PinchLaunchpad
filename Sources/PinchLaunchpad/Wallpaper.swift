import AppKit
import CoreImage

/// 取当前桌面壁纸并生成启动台用的模糊背景。
enum Wallpaper {
    private static let storeURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    private static let aerialSnapshots = "/Library/Application Support/com.apple.idleassetsd/snapshots"

    private static var cache: (signature: String, image: CGImage)?
    private static let queue = DispatchQueue(label: "wallpaper", qos: .userInitiated)
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// 当前壁纸对应的图片文件。动态（航拍）壁纸取系统自带的静态预览图。
    static func sourceURL(for screen: NSScreen) -> URL? {
        let fm = FileManager.default
        if let root = NSDictionary(contentsOf: storeURL) as? [String: Any] {
            var node: [String: Any]?
            if let displays = root["Displays"] as? [String: Any], let uuid = displayUUID(screen) {
                node = displays[uuid] as? [String: Any]
            }
            node = node ?? (root["AllSpacesAndDisplays"] as? [String: Any]) ?? (root["SystemDefault"] as? [String: Any])
            if let desktop = (node?["Desktop"] ?? node?["Linked"]) as? [String: Any],
               let content = desktop["Content"] as? [String: Any],
               let choice = (content["Choices"] as? [[String: Any]])?.first {
                if let files = choice["Files"] as? [[String: Any]] {
                    for file in files {
                        if let rel = file["relative"] as? String, let url = URL(string: rel), url.isFileURL,
                           fm.fileExists(atPath: url.path) {
                            return url
                        }
                    }
                }
                if let data = choice["Configuration"] as? Data,
                   let conf = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                    if let dict = conf as? [String: Any], let asset = dict["assetID"] as? String {
                        let path = "\(aerialSnapshots)/asset-preview-\(asset).jpg"
                        if fm.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
                    }
                    if let url = firstFileURL(in: conf), fm.fileExists(atPath: url.path) { return url }
                }
            }
        }
        return NSWorkspace.shared.desktopImageURL(for: screen)
    }

    private static func firstFileURL(in value: Any) -> URL? {
        if let s = value as? String, s.hasPrefix("file://"), let url = URL(string: s) { return url }
        if let dict = value as? [String: Any] {
            for v in dict.values { if let url = firstFileURL(in: v) { return url } }
        }
        if let array = value as? [Any] {
            for v in array { if let url = firstFileURL(in: v) { return url } }
        }
        return nil
    }

    private static func displayUUID(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static func signature(for screen: NSScreen, url: URL?) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: storeURL.path)
        let stamp = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return "\(url?.path ?? "-")|\(Int(stamp))|\(Int(screen.frame.width))x\(Int(screen.frame.height))|\(dark)"
    }

    /// 取模糊背景。有缓存时同步返回；否则后台生成后回调（主线程）。
    static func blurred(for screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        let url = sourceURL(for: screen)
        let sig = signature(for: screen, url: url)
        if let cache, cache.signature == sig {
            completion(cache.image)
            return
        }
        let size = screen.frame.size
        queue.async {
            let image = url.flatMap { render(url: $0, screenSize: size) }
            DispatchQueue.main.async {
                if let image { cache = (sig, image) }
                completion(image)
            }
        }
    }

    private static func render(url: URL, screenSize: CGSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        // 按屏幕比例铺满到一张小图上，再做大半径模糊；显示时由图层放大。
        let w = 420
        let h = max(1, Int((CGFloat(w) * screenSize.height / screenSize.width).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let iw = CGFloat(thumb.width)
        let ih = CGFloat(thumb.height)
        let fill = max(CGFloat(w) / iw, CGFloat(h) / ih)
        let dw = iw * fill
        let dh = ih * fill
        ctx.interpolationQuality = .high
        ctx.draw(thumb, in: CGRect(x: (CGFloat(w) - dw) / 2, y: (CGFloat(h) - dh) / 2, width: dw, height: dh))
        guard let small = ctx.makeImage() else { return nil }

        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        var image = CIImage(cgImage: small).clampedToExtent()
        image = image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 17.0])
        image = image.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.25,
            kCIInputBrightnessKey: -0.02,
            kCIInputContrastKey: 1.0,
        ])
        return ciContext.createCGImage(image.cropped(to: extent), from: extent)
    }
}
