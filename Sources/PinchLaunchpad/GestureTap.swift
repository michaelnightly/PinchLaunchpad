import Cocoa
import ApplicationServices

/// 系统触控板手势事件的旁听与拦截。
///
/// 没有授权时只能旁听（且仅在本应用处于前台时有效）：用来知道系统自己的“张开显示桌面”手势何时结束，
/// 好第一时间把被它推开的窗口推回去。
/// 用户在“系统与App保护覆盖”里授权后可以拦截：启动台显示期间把系统的张开/抓拢手势事件截下，
/// 系统就不会去动下面的窗口，和旧版启动台的分层一致。
final class GestureTap {
    static let shared = GestureTap()

    // —— 以下由锁保护，事件线程和主线程都会用到 ——
    private var lock = os_unfair_lock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var active = false            // 当前装的是可拦截的（否则只旁听）
    private var blockRequested = false    // 启动台此刻盖着屏幕
    private var latched = false           // 当前这一串系统手势事件整体拦下
    private var lastPinchRaw: CFTimeInterval = 0
    private var lastDropAt: CFTimeInterval = 0
    private var droppedCount = 0
    private var pretend = false           // 自测：假装可以拦截

    private var thread: Thread?
    private var tapRunLoop: CFRunLoop?

    // —— 以下只在主线程用 ——
    private(set) var seen = 0
    private var pinchLastAt: CFTimeInterval = 0
    private var pinchPhase: Int64 = 0
    /// 最近一次系统张开/抓拢手势结束的时刻和结束时的进度（张开为负）。
    private(set) var pinchEndedAt: CFTimeInterval = 0
    private(set) var pinchEndProgress: Float = 0
    /// 系统张开/抓拢手势结束时回调一次（主线程），用完即清。
    var onSystemPinchEnded: ((Float) -> Void)?

    private static let failuresKey = "gestureBlockFailures"
    private static let locationKey = "gestureTapLocation"
    private static let promptedKey = "protectionOverridePrompted"

    private func locked<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return body()
    }

    var isInstalled: Bool { locked { port != nil } }
    var isActive: Bool { locked { active } }
    var isTrusted: Bool { AXIsProcessTrusted() }

    /// 启动台显示期间能否把系统手势拦下（已授权、已装上，并且没有被实际观察否定）。
    var canBlock: Bool {
        if locked({ pretend }) { return true }
        return isActive && UserDefaults.standard.integer(forKey: Self.failuresKey) < 2
    }

    /// 拦截装上了，但窗口还是被系统推开：记一次。两次之后不再依赖拦截。
    func noteBlockFailed() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: Self.failuresKey) + 1, forKey: Self.failuresKey)
        GestureLog.add("block failed (count=\(defaults.integer(forKey: Self.failuresKey)))")
    }

    func resetBlockFailures() { UserDefaults.standard.removeObject(forKey: Self.failuresKey) }

    /// 启动台是否盖着屏幕；为真时新开始的系统张开/抓拢手势会被拦下。
    func setBlockRequested(_ value: Bool) {
        locked { blockRequested = value }
    }

    var droppedRecently: Bool { locked { CACurrentMediaTime() - lastDropAt < 0.8 } }

    /// 系统手势还在跟着手指走（没有结束）。
    var systemPinchInProgress: Bool {
        (pinchPhase == 1 || pinchPhase == 2) && CACurrentMediaTime() - pinchLastAt < 0.15
    }

    /// 刚刚看到过系统手势事件。
    var sawSystemPinchRecently: Bool {
        CACurrentMediaTime() - pinchLastAt < 0.7
    }

    /// 从某个时刻起系统有没有在处理张开/抓拢手势（系统的事件可能比本应用的识别早几十毫秒）。
    func sawSystemPinch(since time: CFTimeInterval) -> Bool {
        pinchLastAt >= time - 0.08
    }

    func start() {
        guard thread == nil else { return }
        if !isTrusted, !UserDefaults.standard.bool(forKey: Self.promptedKey) {
            // 让本应用出现在系统设置授权列表的“最近请求”里，方便用户添加。
            UserDefaults.standard.set(true, forKey: Self.promptedKey)
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        // 单独的线程：主线程忙的时候事件也不会积压。
        let thread = Thread { [weak self] in
            guard let self else { return }
            self.tapRunLoop = CFRunLoopGetCurrent()
            // 没有事件源时也让这个线程的循环一直在。
            let keepAlive = Timer(timeInterval: 86_400 * 365, repeats: true) { _ in }
            RunLoop.current.add(keepAlive, forMode: .common)
            self.installOnTapThread()
            CFRunLoopRun()
        }
        thread.name = "gesture-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ensureEnabled()
        }
    }

    /// 重新安装（授权状态或截取位置变了之后）。
    func reinstall() {
        guard let tapRunLoop else { return }
        CFRunLoopPerformBlock(tapRunLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.installOnTapThread()
        }
        CFRunLoopWakeUp(tapRunLoop)
    }

    /// 启动台每次显示时调用：用户刚授权的话，换成可拦截的。
    func refreshTrust() {
        if !isActive, isTrusted { reinstall() }
        ensureEnabled()
    }

    private func installOnTapThread() {
        let old: (CFMachPort?, CFRunLoopSource?, Bool) = locked {
            let triple = (port, source, active)
            port = nil
            source = nil
            active = false
            return triple
        }
        let wasActive = old.2
        if let oldSource = old.1 { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), oldSource, .commonModes) }
        if let oldPort = old.0 {
            CGEvent.tapEnable(tap: oldPort, enable: false)
            CFMachPortInvalidate(oldPort)
        }

        // 只要系统级手势这一类事件（类型 30）；普通的滚动、缩放事件不经过这里，平时不会被唤醒。
        let mask: CGEventMask = 1 << 30
        let hid = UserDefaults.standard.string(forKey: Self.locationKey) == "hid"
        let location: CGEventTapLocation = hid ? .cghidEventTap : .cgSessionEventTap
        var tap: CFMachPort?
        var isActiveTap = false
        if AXIsProcessTrusted() {
            tap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                    eventsOfInterest: mask, callback: gestureTapCallback, userInfo: nil)
            isActiveTap = tap != nil
        }
        if tap == nil {
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                    eventsOfInterest: mask, callback: gestureTapCallback, userInfo: nil)
        }
        guard let tap else {
            DispatchQueue.main.async { GestureLog.add("tap create failed") }
            return
        }
        let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), newSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        locked {
            port = tap
            source = newSource
            active = isActiveTap
            latched = false
        }
        DispatchQueue.main.async {
            // 刚获得拦截能力（新授权或刚启动）：之前记下的失败不再算数。
            if isActiveTap, !wasActive { self.resetBlockFailures() }
            GestureLog.add("tap installed: \(isActiveTap ? "can block" : "listen only") location=\(hid && isActiveTap ? "hid" : "session")")
        }
    }

    /// 旁听若被系统停掉了（没有授权时，本应用不在前台就会被停），重新打开。可在任意线程调用。
    func ensureEnabled() {
        guard let port = locked({ port }), !CGEvent.tapIsEnabled(tap: port) else { return }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// 事件线程：判断这条系统张开/抓拢手势事件要不要拦下。
    fileprivate func shouldDrop(phase: Int64, time: CFTimeInterval) -> Bool {
        locked {
            if phase == 1 {
                // 一串事件按开始那一刻的情况整体处理，中途不改。
                latched = active && blockRequested
            } else if time - lastPinchRaw > 0.3 {
                // 没看到开头的一串（开头系统已经收到了）：整串放行，不能只拦后半截。
                latched = false
            }
            lastPinchRaw = time
            if latched {
                droppedCount += 1
                lastDropAt = time
            }
            return latched
        }
    }

    // 手势发生前后看到的事件特征：平时只留在内存里，识别到四指、五指手势时才写进日志。
    private var recent: [(CFTimeInterval, String)] = []
    private var verboseUntil: CFTimeInterval = 0
    private var verboseCount = 0
    private var lastSignature = ""

    /// 识别到四指、五指手势开始时调用。
    func noteGestureBegan() {
        guard isInstalled else { return }
        let now = CACurrentMediaTime()
        for (time, text) in recent where now - time < 1.0 {
            GestureLog.add(String(format: "tap ev (%.3f) %@", time - now, text))
        }
        recent.removeAll()
        verboseUntil = now + 1.2
        verboseCount = 0
    }

    private func record(_ text: String, at now: CFTimeInterval) {
        if now < verboseUntil {
            verboseCount += 1
            if verboseCount <= 30 { GestureLog.add("tap ev \(text)") }
        } else {
            recent.append((now, text))
            if recent.count > 20 { recent.removeFirst(recent.count - 20) }
        }
    }

    /// 主线程：记录一条系统手势事件。
    fileprivate func process(motion: Int64, phase: Int64, value: Int64, dropped: Bool, time: CFTimeInterval) {
        seen &+= 1
        let progress = Float(bitPattern: UInt32(truncatingIfNeeded: value))
        if motion == 3 {
            pinchLastAt = time
            pinchPhase = phase
            if phase == 4 || phase == 8 {
                pinchEndedAt = time
                pinchEndProgress = progress
                let handler = onSystemPinchEnded
                onSystemPinchEnded = nil
                handler?(progress)
            }
        }
        // 只记阶段变化，不逐帧记。
        let signature = "system gesture motion=\(motion) phase=\(phase)\(dropped ? " DROPPED" : "")"
        if signature != lastSignature || phase == 4 {
            lastSignature = signature
            record(signature + String(format: " progress=%.2f", progress), at: time)
        }
    }

    // MARK: 自测

    /// 假装系统手势刚刚结束，让后续流程走“系统在处理”的分支。
    func simulateSystemPinchEnded() {
        pinchLastAt = CACurrentMediaTime()
        pinchPhase = 4
        pinchEndedAt = pinchLastAt
        pinchEndProgress = -0.5
    }

    /// 假装已经可以拦截，用来走一遍“拦截生效”时的界面流程。
    func setPretendBlocking(_ value: Bool) { locked { pretend = value } }

    func setLocation(_ name: String) {
        UserDefaults.standard.set(name, forKey: Self.locationKey)
        reinstall()
    }

    var statusDescription: String {
        let (installed, enabled, isActiveTap, dropped): (Bool, Bool, Bool, Int) = locked {
            (port != nil, port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false, active, droppedCount)
        }
        return "trusted=\(isTrusted) installed=\(installed) canBlock=\(canBlock) active=\(isActiveTap) enabled=\(enabled) seen=\(seen) dropped=\(dropped) failures=\(UserDefaults.standard.integer(forKey: Self.failuresKey))"
    }
}

private func gestureTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        GestureTap.shared.ensureEnabled()
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 30 else { return Unmanaged.passUnretained(event) }
    func field(_ n: UInt32) -> Int64 {
        guard let f = CGEventField(rawValue: n) else { return 0 }
        return event.getIntegerValueField(f)
    }
    // 子类型 23 是系统级滑动手势；动作 3 是张开/抓拢。
    guard field(110) == 23 else { return Unmanaged.passUnretained(event) }
    let motion = field(123), phase = field(132), value = field(135)
    let time = CACurrentMediaTime()
    let drop = motion == 3 && GestureTap.shared.shouldDrop(phase: phase, time: time)
    DispatchQueue.main.async {
        GestureTap.shared.process(motion: motion, phase: phase, value: value, dropped: drop, time: time)
    }
    return drop ? nil : Unmanaged.passUnretained(event)
}
