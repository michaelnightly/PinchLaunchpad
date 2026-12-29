import AppKit
import QuartzCore

let appBundleID = "io.github.michaelnightly.PinchLaunchpad"

/// 界面文案，按系统首选语言在简体中文和英文之间切换。
enum L {
    static let zh: Bool = (Locale.preferredLanguages.first ?? "").hasPrefix("zh")

    static var search: String { zh ? "搜索" : "Search" }
    static var untitledFolder: String { zh ? "未命名文件夹" : "Untitled Folder" }
    static var other: String { zh ? "其他" : "Other" }
    static var delete: String { zh ? "删除" : "Delete" }
    static var cancel: String { zh ? "取消" : "Cancel" }
    static var ok: String { zh ? "好" : "OK" }
    static var showInFinder: String { zh ? "在访达中显示" : "Show in Finder" }
    static var hideDock: String { zh ? "隐藏程序坞" : "Hide Dock" }

    static func deleteTitle(_ name: String) -> String {
        zh ? "你确定要删除应用程序“\(name)”吗？" : "Are you sure you want to delete the application “\(name)”?"
    }
    static var deleteInfo: String {
        zh ? "该应用程序将被移到废纸篓。" : "The application will be moved to the Trash."
    }
    static func deleteFailed(_ name: String) -> String {
        zh ? "无法删除“\(name)”" : "“\(name)” can’t be deleted"
    }
    static var deleteFailedInfo: String {
        zh ? "移到废纸篓需要管理员权限，请在访达中删除。" : "Moving it to the Trash requires administrator privileges. Delete it in Finder instead."
    }

    private static let categories: [String: (String, String)] = [
        "business": ("商务", "Business"),
        "developer-tools": ("开发者工具", "Developer Tools"),
        "education": ("教育", "Education"),
        "entertainment": ("娱乐", "Entertainment"),
        "finance": ("财务", "Finance"),
        "games": ("游戏", "Games"),
        "graphics-design": ("图形和设计", "Graphics & Design"),
        "healthcare-fitness": ("健康健美", "Health & Fitness"),
        "lifestyle": ("生活", "Lifestyle"),
        "medical": ("医疗", "Medical"),
        "music": ("音乐", "Music"),
        "news": ("新闻", "News"),
        "photography": ("摄影与录像", "Photography"),
        "productivity": ("效率", "Productivity"),
        "reference": ("参考", "Reference"),
        "social-networking": ("社交", "Social Networking"),
        "sports": ("体育", "Sports"),
        "travel": ("旅游", "Travel"),
        "utilities": ("工具", "Utilities"),
        "video": ("视频", "Video"),
        "weather": ("天气", "Weather"),
    ]

    /// 由 App 分类（如 public.app-category.productivity）得到文件夹默认名。
    static func category(_ uti: String?) -> String? {
        guard let uti, let last = uti.split(separator: ".").last else { return nil }
        var key = String(last)
        if uti.contains("-games") || key.hasSuffix("games") { key = "games" }
        guard let pair = categories[key] else { return nil }
        return zh ? pair.0 : pair.1
    }
}

extension CAMediaTimingFunction {
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1.0)
    static let standard = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
}

/// 文件夹展开、收起用的弹簧参数。展开慢一些，从静止起步逐渐放大，末尾略过冲再停稳；收起快一些，基本不回弹。
enum FolderSpring {
    static let open: (stiffness: CGFloat, damping: CGFloat) = (170, 22)
    static let close: (stiffness: CGFloat, damping: CGFloat) = (260, 30)
}

func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

extension CALayer {
    /// 设置最终值，并从当前显示值过渡过去。
    func animate(_ keyPath: String, from start: Any? = nil, to value: Any, duration: CFTimeInterval = 0.3,
                 delay: CFTimeInterval = 0, timing: CAMediaTimingFunction = .easeOut, completion: (() -> Void)? = nil) {
        let from = start ?? (presentation() ?? self).value(forKeyPath: keyPath)
        let anim = CABasicAnimation(keyPath: keyPath)
        anim.fromValue = from
        anim.toValue = value
        anim.duration = duration
        anim.timingFunction = timing
        // 开始时刻之前一律保持起始值。否则改动提交后、动画起效前如果画了一帧，画出来的是目标值，会闪一下。
        anim.fillMode = .backwards
        if delay > 0 {
            anim.beginTime = convertTime(CACurrentMediaTime(), from: nil) + delay
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion { CATransaction.setCompletionBlock(completion) }
        setValue(value, forKeyPath: keyPath)
        add(anim, forKey: keyPath)
        CATransaction.commit()
    }

    /// 弹簧过渡：从当前显示值出发，略带回弹地停到目标值。delay 期间保持原样。
    func spring(_ keyPath: String, from start: Any? = nil, to value: Any, stiffness: CGFloat = 300, damping: CGFloat = 27,
                delay: CFTimeInterval = 0, completion: (() -> Void)? = nil) {
        let from = start ?? (presentation() ?? self).value(forKeyPath: keyPath)
        let anim = CASpringAnimation(keyPath: keyPath)
        anim.fromValue = from
        anim.toValue = value
        anim.mass = 1
        anim.stiffness = stiffness
        anim.damping = damping
        anim.duration = anim.settlingDuration
        anim.fillMode = .backwards
        if delay > 0 {
            anim.beginTime = convertTime(CACurrentMediaTime(), from: nil) + delay
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion { CATransaction.setCompletionBlock(completion) }
        setValue(value, forKeyPath: keyPath)
        add(anim, forKey: keyPath)
        CATransaction.commit()
    }

    func setPosition(_ point: CGPoint, animated: Bool, delay: CFTimeInterval = 0) {
        if position == point, animation(forKey: "position") == nil { return }
        if animated, superlayer != nil {
            spring("position", to: NSValue(point: point), stiffness: 290, damping: 27, delay: delay)
        } else {
            withoutActions {
                removeAnimation(forKey: "position")
                position = point
            }
        }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return [] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

func isFolderKey(_ key: String) -> Bool { key.hasPrefix("folder:") }

func log(_ message: @autoclosure () -> String) {
    #if DEBUG
    NSLog("%@", message())
    #else
    if UserDefaults.standard.bool(forKey: "verboseLogging") { NSLog("%@", message()) }
    #endif
}

/// 手势排查日志：只在四指、五指手势发生时写，保留最近几百行。
enum GestureLog {
    private static var lines: [String] = []
    private static let start = CACurrentMediaTime()
    private static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        return dir.appendingPathComponent("PinchLaunchpad-gesture.log")
    }()
    private static var pending: DispatchWorkItem?

    static func add(_ text: String) {
        let stamp = String(format: "%9.3f", CACurrentMediaTime() - start)
        lines.append("\(stamp)  \(text)")
        if lines.count > 400 { lines.removeFirst(lines.count - 300) }
        pending?.cancel()
        let work = DispatchWorkItem {
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}
