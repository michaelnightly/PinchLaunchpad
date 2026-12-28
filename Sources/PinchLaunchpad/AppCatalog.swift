import AppKit
import CoreServices

struct AppInfo {
    let path: String
    let bundleID: String?
    let name: String
    let category: String?
    let isAppStore: Bool
    /// 小写的检索键：显示名、文件名、拼音全拼、拼音首字母。
    let searchKeys: [String]
}

private let fsEventsCallback: FSEventStreamCallback = { _, _, _, _, _, _ in
    DispatchQueue.main.async { AppCatalog.shared.directoriesChanged() }
}

/// 已安装应用的清单与图标缓存。目录变化由 FSEvents 通知，平时不轮询。
final class AppCatalog {
    static let shared = AppCatalog()

    private(set) var apps: [String: AppInfo] = [:]
    /// 清单有变化时回调（主线程）。
    var onChange: (() -> Void)?
    /// 某个图标加载完成时回调（主线程）。
    var onIconLoaded: ((String) -> Void)?

    private var icons: [String: CGImage] = [:]
    private var iconRequests: Set<String> = []
    private var iconPixels = 256
    private let iconQueue = DispatchQueue(label: "icons", qos: .utility)
    private let scanQueue = DispatchQueue(label: "scan", qos: .utility)
    private var stream: FSEventStreamRef?
    private var rescanScheduled = false

    private var roots: [String] {
        [
            "/Applications",
            "/System/Applications",
            NSHomeDirectory() + "/Applications",
            "/System/Cryptexes/App/System/Applications",
        ]
    }

    // MARK: 扫描

    private static func scan(roots: [String]) -> [String: AppInfo] {
        let fm = FileManager.default
        let ownPath = Bundle.main.bundlePath
        var result: [String: AppInfo] = [:]
        var seenCryptexIDs: [String: String] = [:]

        func visit(_ dir: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names where !name.hasPrefix(".") {
                let path = dir + "/" + name
                if name.hasSuffix(".app") {
                    if path == ownPath { continue }
                    guard let info = makeInfo(path: path) else { continue }
                    if info.bundleID == appBundleID { continue }
                    if path.hasPrefix("/System/Cryptexes/"), let id = info.bundleID { seenCryptexIDs[id] = path }
                    result[path] = info
                } else if depth < 2 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, !name.contains(".") {
                        visit(path, depth: depth + 1)
                    }
                }
            }
        }
        for root in roots { visit(root, depth: 0) }

        // Safari 等同时出现在 /Applications 和 Cryptex 里时，只保留前者。
        for (id, cryptexPath) in seenCryptexIDs {
            if result.values.contains(where: { $0.bundleID == id && $0.path != cryptexPath }) {
                result[cryptexPath] = nil
            }
        }
        return result
    }

    private static func makeInfo(path: String) -> AppInfo? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        var name = fm.displayName(atPath: path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let fileName = String((path as NSString).lastPathComponent.dropLast(4))
        let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        let bundleID = plist?["CFBundleIdentifier"] as? String
        let category = plist?["LSApplicationCategoryType"] as? String
        let isAppStore = fm.fileExists(atPath: path + "/Contents/_MASReceipt/receipt")

        var keys = [name.lowercased()]
        if fileName.lowercased() != keys[0] { keys.append(fileName.lowercased()) }
        if let (full, initials) = latinForms(name) {
            keys.append(full)
            keys.append(initials)
        }
        return AppInfo(path: path, bundleID: bundleID, name: name, category: category,
                       isAppStore: isAppStore, searchKeys: keys)
    }

    /// 中文名转拼音全拼和首字母，便于用拼音搜索。
    private static func latinForms(_ text: String) -> (String, String)? {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) else { return nil }
        let buffer = NSMutableString(string: text)
        CFStringTransform(buffer, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(buffer, nil, kCFStringTransformStripDiacritics, false)
        let words = (buffer as String).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return nil }
        return (words.joined(), String(words.compactMap { $0.first }))
    }

    /// 同步扫描（启动时用一次）。
    func scanNow() {
        apps = AppCatalog.scan(roots: roots)
    }

    fileprivate func directoriesChanged() {
        guard !rescanScheduled else { return }
        rescanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            self.rescanScheduled = false
            let roots = self.roots
            self.scanQueue.async {
                let fresh = AppCatalog.scan(roots: roots)
                DispatchQueue.main.async {
                    let before = Set(self.apps.keys)
                    let after = Set(fresh.keys)
                    let renamed = fresh.contains { self.apps[$0.key]?.name != $0.value.name }
                    guard before != after || renamed else { return }
                    for gone in before.subtracting(after) { self.icons[gone] = nil }
                    self.apps = fresh
                    self.onChange?()
                }
            }
        }
    }

    /// 应用被删除后立即从清单里去掉，不等目录通知。
    func remove(_ path: String) {
        guard apps[path] != nil else { return }
        apps[path] = nil
        icons[path] = nil
        onChange?()
    }

    func startWatching() {
        guard stream == nil else { return }
        let paths = roots.filter { FileManager.default.fileExists(atPath: $0) } as CFArray
        var context = FSEventStreamContext()
        guard let s = FSEventStreamCreate(nil, fsEventsCallback, &context, paths,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.global(qos: .utility))
        FSEventStreamStart(s)
        stream = s
    }

    // MARK: 图标

    func setIconPixels(_ px: Int) {
        guard px != iconPixels else { return }
        iconPixels = px
        icons.removeAll()
    }

    /// 已缓存则直接返回；否则后台加载，完成后经 onIconLoaded 通知。
    func icon(for path: String) -> CGImage? {
        if let image = icons[path] { return image }
        guard !iconRequests.contains(path) else { return nil }
        iconRequests.insert(path)
        let px = iconPixels
        iconQueue.async { [weak self] in
            let image = AppCatalog.renderIcon(path: path, pixels: px)
            DispatchQueue.main.async {
                guard let self else { return }
                self.iconRequests.remove(path)
                if let image, px == self.iconPixels {
                    self.icons[path] = image
                    self.onIconLoaded?(path)
                }
            }
        }
        return nil
    }

    func preloadIcons() {
        for path in apps.keys { _ = icon(for: path) }
    }

    private static func renderIcon(path: String, pixels: Int) -> CGImage? {
        // 符号链接（如 /Applications/Safari.app）按真实位置取图标，避免带上替身箭头。
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let image = NSWorkspace.shared.icon(forFile: resolved)
        guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        var proposed = rect
        if let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
            ctx.draw(cg, in: rect)
        } else {
            let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = gc
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        return ctx.makeImage()
    }
}
