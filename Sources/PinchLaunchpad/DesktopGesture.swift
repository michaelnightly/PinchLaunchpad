import Cocoa

/// 张开手势在启动台未打开时的去向：显示桌面；桌面显示时抓拢则恢复窗口。
/// 系统自带的“显示桌面”手势开着时由系统完成，关着时由本应用补上。
/// 判断依据是手势之后窗口的实际状态，不依赖系统设置项。
enum DesktopGesture {
    private typealias SendFn = @convention(c) (CFString, Int32) -> Void

    private static let send: SendFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let symbol = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(symbol, to: SendFn.self)
    }()

    private static let learnedKey = "systemShowDesktopGesture"
    private static var generation = 0

    /// 上一次手势的结果表明系统手势是否在起作用。
    private(set) static var systemHandles: Bool {
        get { UserDefaults.standard.object(forKey: learnedKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: learnedKey) }
    }

    // MARK: 窗口状态

    /// 普通窗口此刻的状态。
    private struct Reading {
        /// 是否处于“显示桌面”：窗口都被推到屏幕边缘，只露出一条边。
        let pushed: Bool
        /// 各窗口留在屏幕内的面积比例的平均值。
        let visible: Double
        /// 所有窗口位置的签名，位置有任何变化都会变。
        let signature: Int
        /// 各窗口的位置。
        let positions: [Int: CGPoint]

        /// 相对给定原位，偏离最远的那个窗口偏了多少。
        func maxOffset(from rest: [Int: CGPoint]) -> Double {
            var worst = 0.0
            for (id, p) in positions {
                if let r = rest[id] { worst = max(worst, Double(hypot(p.x - r.x, p.y - r.y))) }
            }
            return worst
        }
    }

    /// 读一次窗口状态。没有可判断的窗口时返回 nil。可在任意线程调用。
    private static func measure() -> Reading? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &count)
        var screens = CGRect.null
        for i in 0..<Int(count) { screens = screens.union(CGDisplayBounds(ids[i])) }
        if screens.isNull { screens = CGDisplayBounds(CGMainDisplayID()) }
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        var total = 0
        var pushedAway = 0
        var sum = 0.0
        var hasher = Hasher()
        var positions: [Int: CGPoint] = [:]
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int) != ownPID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width >= 200, bounds.height >= 120 else { continue }
            total += 1
            let visible = bounds.intersection(screens)
            let fraction = visible.isNull ? 0 : (visible.width * visible.height) / (bounds.width * bounds.height)
            sum += Double(fraction)
            hasher.combine(Int(bounds.minX))
            hasher.combine(Int(bounds.minY))
            if let id = info[kCGWindowNumber as String] as? Int { positions[id] = bounds.origin }
            if fraction < 0.12 { pushedAway += 1 }
        }
        guard total > 0 else { return nil }
        return Reading(pushed: pushedAway * 5 >= total * 4, visible: sum / Double(total), signature: hasher.finalize(), positions: positions)
    }

    // 读窗口状态放在后台线程，不占主线程，动画不受影响。
    private static let queue = DispatchQueue(label: "desktop-gesture.measure", qos: .userInitiated)

    private static func sample(_ body: @escaping (Reading?) -> Void) {
        queue.async {
            let reading = measure()
            DispatchQueue.main.async { body(reading) }
        }
    }

    /// 同步读一次（只在手势刚开始、必须立刻知道结果时用）。
    static func desktopState() -> Bool? { measure()?.pushed }

    static func isDesktopShown() -> Bool { desktopState() ?? false }

    // 系统还没动手时窗口的状态（启动台打开时、或桌面上的手势刚开始时记下）：
    // 各窗口的原位用来判断“已经回到原位”，位置签名用来判断“系统有没有在动窗口”。
    private static var rest: Reading?
    private static var restAt: CFTimeInterval = 0

    /// 记下窗口原位。短时间内重复调用只记第一次。
    static func captureRest() {
        let now = CACurrentMediaTime()
        guard now - restAt > 0.25 else { return }
        restAt = now
        sample { reading in rest = reading }
    }

    private static var restSignature: Int? { rest?.signature }
    private static var hasFreshBaseline: Bool { CACurrentMediaTime() - restAt < 8 }

    /// 新的手势开始了：上一次手势留下的核对和保险全部作废，免得把这次手势的结果当成异常去纠正。
    static func cancelPending() {
        generation += 1
    }

    private static func toggle() {
        GestureLog.add("desktop toggle sent")
        send?("com.apple.showdesktop.awake" as CFString, 0)
    }

    /// 每隔一小段时间看一次是否处于“显示桌面”，条件成立或超时后回调。
    private static func poll(for token: Int, timeout: TimeInterval, every interval: TimeInterval = 0.07,
                             until condition: @escaping (Bool?) -> Bool, done: @escaping (Bool) -> Void) {
        let deadline = CACurrentMediaTime() + timeout
        func step() {
            guard token == generation else { return }
            sample { reading in
                guard token == generation else { return }
                if condition(reading?.pushed) { done(true); return }
                if CACurrentMediaTime() >= deadline { done(false); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: step)
            }
        }
        step()
    }

    // MARK: 启动台因张开而关闭

    private static var noPushStreak = 0

    /// 启动台因张开手势关闭、而系统手势没有被拦下时调用：系统会同时把窗口推开，
    /// 这里把它们推回去，窗口归位（或确认系统没动手）后回调。
    static func undoSystemPush(completion: @escaping () -> Void) {
        guard send != nil else { completion(); return }
        generation += 1
        let token = generation
        let sawEvents = GestureTap.shared.sawSystemPinchRecently
        GestureLog.add("undoSystemPush begin systemEvents=\(sawEvents)")
        if let rest, !rest.pushed {
            fastUndo(token: token, rest: rest, sawEvents: sawEvents, completion: completion)
            return
        }
        // 没有可依据的窗口原位（例如当时没有窗口）：按窗口最终状态处理。
        poll(for: token, timeout: 0.5, every: 0.03, until: { $0 == true }) { pushed in
            guard pushed else { completion(); return }
            GestureLog.add("push seen")
            systemHandles = true
            toggle()
            poll(for: token, timeout: 0.9, every: 0.03, until: { $0 == false }) { back in
                if !back { toggle() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: completion)
            }
        }
    }

    /// 系统手势一结束就让被推走的窗口掉头，等它们回到离原位只差几个像素时回调。
    /// 这样露出桌面时窗口已经停住，不会看到它们还在动。
    private static func fastUndo(token: Int, rest: Reading, sawEvents: Bool, completion: @escaping () -> Void) {
        enum Stage { case waitEnd, judge, returning }
        let base = rest.visible
        var stage = Stage.waitEnd
        let started = CACurrentMediaTime()
        var stageAt = started
        var previous = base
        var previousOffset = 0.0
        var farthest = 0.0
        var lastSignature = 0
        var still = 0
        var toggled = false
        var retried = false
        var done = false
        var trace = ""

        func finish(_ note: String) {
            guard !done else { return }
            done = true
            GestureTap.shared.onSystemPinchEnded = nil
            GestureLog.add(String(format: "fast undo %@ after %.3fs trace(px)=%@", note, CACurrentMediaTime() - started, trace))
            completion()
            // 保险：之后一小段时间里如果窗口又被推开，再推回一次。
            DispatchQueue.main.asyncAfter(deadline: .now() + (toggled ? 0.4 : 0.08)) {
                poll(for: token, timeout: 1.4, until: { $0 == true }) { again in
                    guard again else { return }
                    GestureLog.add("pushed after fast undo, undo again")
                    toggle()
                }
            }
        }

        func turnBack(_ mark: String) {
            guard !toggled else { return }
            toggle()
            noPushStreak = 0
            systemHandles = true
            toggled = true
            stage = .returning
            stageAt = CACurrentMediaTime()
            trace += mark + " "
        }

        // 系统手势结束的那一刻就掉头，不等下一次采样。张开幅度很小的那种（系统多半会自己放回去）留给采样判断。
        func systemEnded(_ progress: Float) {
            guard token == generation, !done, !toggled else { return }
            if progress <= -0.15 { turnBack(String(format: "T(end %.2f)", progress)) }
        }
        let tap = GestureTap.shared
        if tap.systemPinchInProgress {
            tap.onSystemPinchEnded = { systemEnded($0) }
        } else if sawEvents, started - tap.pinchEndedAt < 0.25 {
            systemEnded(tap.pinchEndProgress)
        }

        func step() {
            guard token == generation else { completion(); return }
            sample { reading in
                guard token == generation, !done else { if !done { completion() }; return }
                guard let m = reading else { finish("no windows"); return }
                let now = CACurrentMediaTime()
                let f = m.visible
                let offset = m.maxOffset(from: rest.positions)
                if trace.count < 220 { trace += String(format: "%.0f ", offset) }
                farthest = max(farthest, offset)
                still = m.signature == lastSignature ? still + 1 : 0
                lastSignature = m.signature
                // 回到原位：最远的窗口离原位不到 6 个像素；或者窗口已经完全不动了（原位记录对不上时的兜底）。
                let home = !m.pushed && (offset <= 6 || still >= 4)
                switch stage {
                case .waitEnd:
                    if !tap.systemPinchInProgress || now - stageAt > 0.45 {
                        stage = .judge
                        stageAt = now
                        trace += "| "
                    }
                case .judge:
                    if f < previous - 0.005 || f < base * 0.4 || m.pushed {
                        // 手势结束后窗口还在往外走：系统判定这次是显示桌面。
                        turnBack("T")
                    } else if home, now - stageAt > 0.06 {
                        // 窗口在原位：系统没有推，或者推了一点又自己放回来了。
                        if farthest < 12, !sawEvents {
                            // 既没有系统手势事件，窗口也纹丝不动：系统的显示桌面手势是关着的。
                            noPushStreak += 1
                            if noPushStreak >= 2 { systemHandles = false }
                        }
                        finish(farthest >= 12 ? "returned by itself" : "no push"); return
                    } else if now - stageAt > 0.6 {
                        if offset > 40 { turnBack("T(late)") } else { finish("undecided"); return }
                    }
                case .returning:
                    // 掉头指令发出后的头几十毫秒窗口还没反应，这段时间的“不动”不算数。
                    if home, now - stageAt > 0.1 { finish("windows back"); return }
                    // 掉头指令没起作用（窗口还在往外走，或已经被推到底）：补发一次。
                    let ignored = now - stageAt > 0.15 && (m.pushed || offset > previousOffset + 2)
                    if ignored || now - stageAt > 0.6 {
                        guard !retried else {
                            if now - stageAt > 0.6 { finish("timeout"); return }
                            break
                        }
                        retried = true
                        stageAt = now
                        toggle()
                        trace += "T2 "
                    }
                }
                previous = f
                previousOffset = offset
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.014, execute: step)
            }
        }
        step()
    }

    /// 系统手势已被拦下时的核对：启动台因张开关闭后的一小段时间里，如果仍然看到窗口被推开，推回并报告。
    static func verifyBlocked(onPush: @escaping () -> Void) {
        guard send != nil else { return }
        generation += 1
        let token = generation
        let base = rest.flatMap { $0.pushed ? nil : $0.visible }
        let deadline = CACurrentMediaTime() + 0.7
        func step() {
            guard token == generation else { return }
            sample { reading in
                guard token == generation, let m = reading else { return }
                if m.pushed || (base.map { m.visible < $0 - 0.05 } ?? false) {
                    GestureLog.add(String(format: "verify: windows pushed although blocked (visible=%.2f)", m.visible))
                    toggle()
                    onPush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        poll(for: token, timeout: 1.0, until: { $0 == true }) { again in
                            if again { toggle() }
                        }
                    }
                    return
                }
                if CACurrentMediaTime() >= deadline {
                    GestureLog.add("verify: no push (blocked=\(GestureTap.shared.droppedRecently))")
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: step)
            }
        }
        step()
    }

    // MARK: 启动台没开时的张开与抓拢

    /// 手势结束后让桌面达到期望状态。
    /// systemHelps：系统手势开着时，它自己就会把桌面带到期望状态（张开显示桌面、抓拢恢复窗口）；
    /// 为 false 表示这次手势本来只该关闭启动台，系统手势开着时反而会多推开一次窗口，需要推回去。
    /// systemActive：能看到系统手势事件时，这次手势系统有没有在处理（true/false）；看不到时为 nil，按以往的观察结果判断。
    static func settle(wantShown: Bool, systemHelps: Bool, systemActive: Bool? = nil) {
        guard send != nil else { return }
        generation += 1
        let token = generation
        GestureLog.add("settle want=\(wantShown) systemHelps=\(systemHelps) learned=\(systemHandles) systemActive=\(String(describing: systemActive))")
        if systemHelps, let systemActive {
            if systemActive {
                // 系统在处理这次手势：等它完成，没到位再补上。
                poll(for: token, timeout: 1.1, until: { $0 == wantShown }) { reached in
                    guard !reached else { return }
                    GestureLog.add("system handled the gesture but did not finish; finishing here")
                    toggle()
                }
            } else {
                // 系统没有识别到这次手势：由本应用来做。
                sample { reading in
                    guard token == generation, let state = reading?.pushed, state != wantShown else { return }
                    toggle()
                }
            }
            return
        }
        if !systemHelps {
            // 系统的动画有延迟，持续看一会儿；一旦发现窗口被推开就推回去。
            poll(for: token, timeout: 1.6, until: { $0 == true }) { pushed in
                guard pushed else { return }
                toggle()
                systemHandles = true
            }
            return
        }
        if !systemHandles {
            // 已知系统手势关着：立刻自己做，稍后核对。
            sample { reading in
                guard token == generation else { return }
                if let state = reading?.pushed, state != wantShown { toggle() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    guard token == generation else { return }
                    sample { later in
                        guard token == generation, let state = later?.pushed, state != wantShown else { return }
                        systemHandles = true
                        toggle()
                    }
                }
            }
            return
        }
        // 记录里系统手势是开着的：它会跟着手指动窗口。抬手后窗口纹丝不动，说明它其实关着，由本应用来做。
        guard let restSignature, hasFreshBaseline else {
            poll(for: token, timeout: 1.1, until: { $0 == wantShown }) { reached in
                guard !reached else { return }
                toggle()
                systemHandles = false
            }
            return
        }
        var checks = 0
        func watch() {
            guard token == generation else { return }
            sample { reading in
                guard token == generation, let m = reading else { return }
                if m.pushed == wantShown { return }
                if m.signature != restSignature {
                    // 窗口在动：系统在处理，稍后核对结果，没到位就补上。
                    poll(for: token, timeout: 1.1, until: { $0 == wantShown }) { reached in
                        guard !reached else { return }
                        GestureLog.add("system started but did not finish; finishing here")
                        toggle()
                    }
                    return
                }
                checks += 1
                if checks >= 6 {
                    GestureLog.add("system did not act; doing it here")
                    systemHandles = false
                    toggle()
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: watch)
            }
        }
        watch()
    }

    static var statusDescription: String {
        "systemHandlesShowDesktop=\(systemHandles) bridge=\(send != nil) desktopShown=\(String(describing: desktopState()))"
    }
}
