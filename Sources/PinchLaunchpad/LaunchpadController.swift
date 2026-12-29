import AppKit
import QuartzCore

final class LaunchpadWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// 自测用：鼠标按下时通知一声（见 captureFrames）。
    var onMouseDown: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            onMouseDown?()
            // 记下这次点击落在了哪个视图上，排查“点了没反应/点了就退出”时用。
            let hit = contentView?.hitTest(event.locationInWindow)
            GestureLog.add("mouseDown hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") active=\(NSApp.isActive) key=\(isKeyWindow)")
        }
        super.sendEvent(event)
    }
}

/// 管理启动台窗口的显示、隐藏和开合动画，并对接触控板手势。
final class LaunchpadController: NSObject {
    static let shared = LaunchpadController()

    enum Phase: String {
        case hidden, interactive, animating, shown
    }

    private(set) var phase: Phase = .hidden {
        didSet { syncGestureBlock() }
    }
    /// 0 为完全隐藏，1 为完全显示。
    private(set) var progress: CGFloat = 0
    /// 有模态提示框时不因失去焦点而收起。
    var modalDepth = 0

    private var window: LaunchpadWindow!
    private var container: NSView!
    private var backgroundView: NSView!
    private let backgroundImage = CALayer()
    private let backgroundDim = CALayer()
    private(set) var root: RootView!
    private var searchBox: SearchBox!
    /// 文件夹面板的玻璃材质（系统支持时才有），垫在图标图层之下。
    private var folderGlass: NSView?
    private var folderGlassShown = false
    private var searchHidden = false
    private var previousApp: NSRunningApplication?
    private var interactiveOpening: Bool?

    private var animTo: CGFloat = 0
    private var animToken = 0

    var isVisible: Bool { phase != .hidden }

    /// 告诉手势模块启动台此刻是否盖着屏幕：盖着时新开始的系统张开手势应被拦下（已授权时）。
    private func syncGestureBlock() {
        let covering: Bool
        switch phase {
        case .shown: covering = true
        case .interactive: covering = interactiveOpening == false
        case .animating: covering = animTo > 0.5
        case .hidden: covering = false
        }
        GestureTap.shared.setBlockRequested(covering && !testMode)
    }

    /// 张开关闭开始时启动台显示到的程度（开场动画没放完就张开时 < 1）。
    private var closeFrom: CGFloat = 1

    /// 自测模式：窗口放到桌面壁纸之下、不抢焦点，既不打扰正在用电脑的人，也不受其操作影响。
    var testMode = false {
        didSet { applyWindowLevel() }
    }

    /// 启动台显示时是否隐藏程序坞（默认隐藏）。隐藏的做法是把窗口放到程序坞上面盖住它，不改任何系统设置；
    /// 不隐藏时窗口在程序坞下面，版面给程序坞让出位置。
    var hidesDock: Bool {
        get { UserDefaults.standard.object(forKey: "hideDock") as? Bool ?? true }
        set {
            guard newValue != hidesDock else { return }
            UserDefaults.standard.set(newValue, forKey: "hideDock")
            applyWindowLevel()
            if phase != .hidden { updateLayout(for: window.screen ?? NSScreen.main ?? NSScreen.screens[0]) }
        }
    }

    var windowLevel: Int { window.level.rawValue }

    private func applyWindowLevel() {
        let level: Int
        if testMode {
            level = Int(CGWindowLevelForKey(.desktopWindow)) - 1
        } else {
            level = Int(CGWindowLevelForKey(.dockWindow)) + (hidesDock ? 1 : -1)
        }
        window.level = NSWindow.Level(rawValue: level)
    }

    private func updateLayout(for screen: NSScreen) {
        let metrics = Metrics(screen: screen, reserveDock: !hidesDock)
        guard metrics != root.m else { return }
        AppCatalog.shared.setIconPixels(Int((metrics.iconSize * metrics.scale).rounded(.up)))
        layoutViews(metrics: metrics)
        root.rebuild(metrics: metrics)
    }

    /// 启动台此刻是否盖着整个屏幕（显示中，或正在跟着手指开合）。
    var isCoveringScreen: Bool {
        phase == .shown || (phase == .interactive && interactiveOpening == false)
    }

    // MARK: 搭建

    func setUp() {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let metrics = Metrics(screen: screen, reserveDock: !hidesDock)
        AppCatalog.shared.setIconPixels(Int((metrics.iconSize * metrics.scale).rounded(.up)))

        window = LaunchpadWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        applyWindowLevel()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.acceptsMouseMovedEvents = false

        container = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        window.contentView = container

        backgroundView = NSView(frame: container.bounds)
        let host = CALayer()
        backgroundView.layer = host
        backgroundView.wantsLayer = true
        backgroundImage.contentsGravity = .resizeAspectFill
        backgroundImage.magnificationFilter = .linear
        backgroundImage.backgroundColor = CGColor(gray: 0.16, alpha: 0.92)
        backgroundImage.masksToBounds = true
        backgroundDim.backgroundColor = CGColor(gray: 0, alpha: 0.14)
        host.addSublayer(backgroundImage)
        host.addSublayer(backgroundDim)
        host.opacity = 0
        container.addSubview(backgroundView)

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = .clear
            glass.cornerRadius = 40
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.alphaValue = 0
            container.addSubview(glass)
            folderGlass = glass
        }

        root = RootView(controller: self, metrics: metrics)
        container.addSubview(root)

        searchBox = SearchBox(frame: .zero)
        searchBox.onChange = { [weak self] text in self?.root.setQuery(text) }
        searchBox.onCommand = { [weak self] selector in self?.root.handleSearchCommand(selector) ?? false }
        container.addSubview(searchBox)
        root.searchBox = searchBox

        layoutViews(metrics: metrics)
        apply(0)
        root.reloadFromStore(animated: false)
        Wallpaper.blurred(for: screen) { [weak self] image in self?.setBackground(image) }
    }

    private func layoutViews(metrics: Metrics) {
        let bounds = CGRect(origin: .zero, size: metrics.size)
        container.frame = bounds
        backgroundView.frame = bounds
        withoutActions {
            backgroundImage.frame = bounds
            backgroundDim.frame = bounds
        }
        root.frame = bounds
        folderGlass?.frame = flipped(metrics.folderPanel, in: bounds)
        // 内容视图以左下角为原点。
        let r = metrics.searchRect
        searchBox.frame = CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    private func flipped(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    var hasFolderGlass: Bool { folderGlass != nil }

    /// 文件夹展开/收起时，玻璃面板跟着从文件夹图标处放大或缩回。tile 为主视图坐标（左上角原点）。
    func setFolderGlass(open: Bool, tile: CGRect?, animated: Bool) {
        guard let glass = folderGlass, let layer = glass.layer else { return }
        folderGlassShown = open
        let current = layer.presentation()?.transform ?? CATransform3DIdentity
        layer.removeAnimation(forKey: "folder.transform")
        layer.removeAnimation(forKey: "folder.opacity")
        let shownAlpha = Float(layer.presentation()?.opacity ?? layer.opacity)
        glass.alphaValue = open ? progress : 0
        guard animated else { return }
        let panel = glass.frame
        // 找不到图标位置时，和图标一样从面板中央的一小块放大。
        let small = tile.map { flipped($0, in: container.bounds) } ?? panel.insetBy(dx: panel.width * 0.38, dy: panel.height * 0.38)
        let anchor = layer.position
        let sx = small.width / panel.width
        let sy = small.height / panel.height
        let tx = small.midX - anchor.x - sx * (panel.midX - anchor.x)
        let ty = small.midY - anchor.y - sy * (panel.midY - anchor.y)
        let shrunk = CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1), CATransform3DMakeTranslation(tx, ty, 0))
        // 和面板里的图标用同一组弹簧参数，同一时刻开始，所以两边同步。
        let spring = open ? FolderSpring.open : FolderSpring.close
        let move = CASpringAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: open ? shrunk : current)
        move.toValue = NSValue(caTransform3D: open ? CATransform3DIdentity : shrunk)
        move.mass = 1
        move.stiffness = spring.stiffness
        move.damping = spring.damping
        move.duration = move.settlingDuration
        move.fillMode = .backwards
        layer.add(move, forKey: "folder.transform")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = open ? 0 : shownAlpha
        fade.toValue = open ? Float(progress) : 0
        // 展开时起步放缓：最初几帧面板还很小、圆角被压扁，这时让文件夹图标自己的底板留着。
        fade.duration = open ? 0.18 : 0.17
        fade.timingFunction = .standard
        fade.fillMode = .backwards
        if !open {
            // 先缩回去一段再淡出，和主网格里的文件夹图标交接。
            fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.1
        }
        layer.add(fade, forKey: "folder.opacity")
    }

    private func setBackground(_ image: CGImage?) {
        withoutActions {
            backgroundImage.contents = image
        }
    }

    // MARK: 进度与动画

    private func apply(_ p: CGFloat) {
        progress = max(0, min(1, p))
        let scale = 1.0 + 0.20 * (1 - progress)
        withoutActions {
            backgroundView.layer?.opacity = holdBackground ? 1 : Float(progress)
            root.contentLayer.opacity = Float(progress)
            root.contentLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        }
        searchBox.alphaValue = searchHidden ? 0 : progress
        folderGlass?.alphaValue = folderGlassShown ? progress : 0
    }

    /// 屏幕上此刻实际显示到的进度（动画进行中时取渲染值）。
    private var visibleProgress: CGFloat {
        if root.contentLayer.animation(forKey: "lp.opacity") != nil, let shown = root.contentLayer.presentation() {
            return CGFloat(shown.opacity)
        }
        return progress
    }

    /// 开合动画交给渲染服务逐帧插值，不占主线程，打开瞬间主线程再忙也不掉帧。
    private func animate(to target: CGFloat, duration: CFTimeInterval, completion: @escaping () -> Void) {
        let from = visibleProgress
        stopAnimation()
        animTo = target
        syncGestureBlock()
        let token = animToken
        let opening = target > from
        let timing = opening
            ? CAMediaTimingFunction(controlPoints: 0.17, 0.84, 0.26, 1.0)
            : CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.72, 1.0)
        let length = max(0.05, duration)
        func add(_ layer: CALayer?, _ keyPath: String, from a: CGFloat, to b: CGFloat, length: CFTimeInterval) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = a
            animation.toValue = b
            animation.duration = length
            animation.timingFunction = timing
            layer?.add(animation, forKey: "lp." + keyPath)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.animToken == token else { return }
            completion()
        }
        apply(target)
        if !holdBackground {
            add(backgroundView.layer, "opacity", from: from, to: target, length: opening ? length * 0.8 : length)
        }
        add(root.contentLayer, "opacity", from: from, to: target, length: opening ? length * 0.7 : length)
        add(root.contentLayer, "transform.scale", from: 1.0 + 0.20 * (1 - from), to: 1.0 + 0.20 * (1 - target), length: length)
        if !searchHidden { add(searchBox.layer, "opacity", from: from, to: target, length: opening ? length * 0.7 : length) }
        if folderGlassShown { add(folderGlass?.layer, "opacity", from: from, to: target, length: opening ? length * 0.7 : length) }
        CATransaction.commit()
    }

    private func stopAnimation() {
        animToken += 1
        for layer in [backgroundView.layer, root.contentLayer, searchBox.layer, folderGlass?.layer] {
            layer?.removeAnimation(forKey: "lp.opacity")
            layer?.removeAnimation(forKey: "lp.transform.scale")
        }
    }

    func setSearchBoxHidden(_ hidden: Bool, animated: Bool) {
        searchHidden = hidden
        let target: CGFloat = hidden ? 0 : progress
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                searchBox.animator().alphaValue = target
            }
        } else {
            searchBox.alphaValue = target
        }
    }

    // MARK: 显示与隐藏

    private func prepare() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        if window.frame != screen.frame { window.setFrame(screen.frame, display: false) }
        updateLayout(for: screen)
        searchHidden = false
        root.prepareForShow()
        Wallpaper.blurred(for: screen) { [weak self] image in self?.setBackground(image) }
    }

    private func takeFocus() {
        GestureTap.shared.refreshTrust()
        DesktopGesture.captureRest()
        if testMode {
            window.orderFrontRegardless()
            window.makeFirstResponder(root)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(root)
        NSApp.presentationOptions = [.autoHideMenuBar]
    }

    func show() {
        guard phase == .hidden else { return }
        GestureLog.add("show")
        prepare()
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        takeFocus()
        phase = .animating
        animate(to: 1, duration: 0.42) { [weak self] in self?.phase = .shown }
    }

    func hide(animated: Bool = true, restoreFocus: Bool = true, reason: String = "unspecified") {
        guard phase != .hidden else { return }
        GestureLog.add("hide reason=\(reason) phase=\(phase.rawValue) active=\(NSApp.isActive)")
        interactiveOpening = nil
        holdBackground = false
        hideStartedAt = CACurrentMediaTime()
        phase = .animating
        window.ignoresMouseEvents = true
        let duration = animated ? 0.07 + 0.21 * Double(visibleProgress) : 0.01
        animate(to: 0, duration: duration) { [weak self] in self?.finishHide(restoreFocus: restoreFocus) }
    }

    /// 张开手势关闭：图标先退场，背景等窗口被推回原位后再淡出，然后才把焦点还给之前的应用。
    private func hideAfterUndoingSystemPush() {
        hideStartedAt = CACurrentMediaTime()
        phase = .animating
        window.ignoresMouseEvents = true
        animate(to: 0, duration: 0.07 + 0.21 * Double(visibleProgress)) {}
        let started = hideStartedAt
        // 兜底：无论如何 2.2 秒后收尾，背景不会一直留在屏幕上。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self, self.holdBackground, self.hideStartedAt == started else { return }
            GestureLog.add("hold watchdog fired")
            self.holdBackground = false
            if self.phase == .animating, self.animTo == 0 { self.finishHide(restoreFocus: true) }
        }
        DesktopGesture.undoSystemPush { [weak self] in
            guard let self, self.holdBackground, self.hideStartedAt == started else { return }
            self.holdBackground = false
            guard self.phase == .animating, self.animTo == 0, let layer = self.backgroundView.layer else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0
            fade.toValue = 0.0
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.7, 1.0)
            GestureLog.add("background fade starts")
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.phase == .animating, self.animTo == 0 else { return }
                self.finishHide(restoreFocus: true)
            }
            withoutActions { layer.opacity = 0 }
            layer.add(fade, forKey: "lp.hold")
            CATransaction.commit()
        }
    }

    private func finishHide(restoreFocus: Bool) {
        window.orderOut(nil)
        phase = .hidden
        apply(0)
        let wasActive = NSApp.isActive
        NSApp.presentationOptions = []
        if restoreFocus, wasActive, let app = previousApp, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        previousApp = nil
        root.cancelDrag()
        root.setJiggling(false)
    }

    func toggle() {
        switch phase {
        case .hidden: show()
        case .shown, .interactive: hide(reason: "toggle")
        case .animating: animTo > 0.5 ? hide(reason: "toggle") : ()
        }
    }

    /// 应用失去前台（切到别的应用、点了程序坞等）时收起。
    func appDidResignActive() {
        guard !testMode, modalDepth == 0, phase == .shown || (phase == .animating && animTo > 0.5) else { return }
        hide(restoreFocus: false, reason: "resign active")
    }

    // MARK: 触控板手势

    private var desktopAction: PinchDirection?
    private var desktopFired = false
    private var hideStartedAt: CFTimeInterval = 0
    private var closeOnlySpread = false
    /// 张开关闭启动台的过程中先留着模糊背景：系统会同时推开窗口，等推回去之后再露出来。
    private var holdBackground = false
    private var gestureBeganAt: CFTimeInterval = 0

    /// 能看到系统手势事件时：这次手势系统有没有在处理。看不到时返回 nil。
    private var systemActiveForThisGesture: Bool? {
        GestureTap.shared.isActive ? GestureTap.shared.sawSystemPinch(since: gestureBeganAt) : nil
    }

    func handle(_ event: PinchEvent) {
        // 正在等窗口归位：这段时间里的手势一律不理，避免打断。
        if holdBackground, phase == .animating { return }
        switch event {
        case .began(let direction):
            GestureLog.add("began \(direction) phase=\(phase.rawValue)")
            GestureTap.shared.ensureEnabled()
            GestureTap.shared.noteGestureBegan()
            gestureBeganAt = CACurrentMediaTime()
            // 上一次手势留下的核对到此为止，这次手势的结果不归它管。
            DesktopGesture.cancelPending()
            // 窗口原位只在启动台没盖着屏幕时记：盖着的时候系统可能已经开始推窗口了。
            if phase == .hidden { DesktopGesture.captureRest() }
            interactiveOpening = nil
            desktopAction = nil
            desktopFired = false
            closeOnlySpread = false
            if direction == .spreadOut, phase != .shown, !testMode, CACurrentMediaTime() - hideStartedAt < 0.25 {
                // 启动台刚因这次张开而收起（同一次张开被拆成了两段）：这一段不再显示桌面。
                closeOnlySpread = true
                return
            }
            if phase == .hidden, !testMode {
                // 启动台没开：张开是显示桌面；桌面显示时抓拢是恢复窗口，不打开启动台。
                if direction == .spreadOut { desktopAction = .spreadOut; return }
                if DesktopGesture.isDesktopShown() { desktopAction = .pinchIn; return }
            }
            if direction == .pinchIn, phase == .hidden {
                prepare()
                window.ignoresMouseEvents = true
                window.orderFrontRegardless()
                phase = .interactive
                interactiveOpening = true
                apply(0)
            } else if direction == .spreadOut, modalDepth == 0,
                      phase == .shown || (phase == .animating && animTo > 0.5) {
                // 开场动画还没放完就张开，也照常跟手关闭。
                closeFrom = phase == .shown ? 1 : max(0.3, visibleProgress)
                stopAnimation()
                // 系统手势被拦下时下面的窗口不会动，直接关。否则系统会同时推开窗口：先留着背景，推回后再露出来。
                holdBackground = !testMode && DesktopGesture.systemHandles && !GestureTap.shared.canBlock
                interactiveOpening = false
                phase = .interactive
                apply(closeFrom)
            }
        case .changed(let p):
            if let action = desktopAction {
                // 由本应用负责时，手指张开到位就动，不等抬手。
                // 系统在不在处理：看得到系统手势事件时按这次手势的实际情况，看不到时按以往的观察结果。
                let systemDriving = systemActiveForThisGesture ?? DesktopGesture.systemHandles
                if !desktopFired, p >= 0.5, !systemDriving {
                    desktopFired = true
                    DesktopGesture.settle(wantShown: action == .spreadOut, systemHelps: true, systemActive: systemActiveForThisGesture)
                }
                return
            }
            guard phase == .interactive, let opening = interactiveOpening else { return }
            stopAnimation()
            apply(opening ? CGFloat(p) : closeFrom * (1 - CGFloat(p)))
        case .ended(let committed):
            GestureLog.add("ended committed=\(committed) phase=\(phase.rawValue) hold=\(holdBackground)")
            if closeOnlySpread {
                closeOnlySpread = false
                if committed { DesktopGesture.settle(wantShown: false, systemHelps: false) }
                return
            }
            if let action = desktopAction {
                desktopAction = nil
                if desktopFired {
                    // 已经提前动过；手指又收回去的话还原。
                    if !committed {
                        DesktopGesture.settle(wantShown: action != .spreadOut, systemHelps: true, systemActive: systemActiveForThisGesture)
                    }
                } else if committed {
                    DesktopGesture.settle(wantShown: action == .spreadOut, systemHelps: true, systemActive: systemActiveForThisGesture)
                }
                return
            }
            guard phase == .interactive, let opening = interactiveOpening else { return }
            interactiveOpening = nil
            if opening == committed {
                // 结果是“显示”：张开动作未成立，或抓拢动作成立。
                window.ignoresMouseEvents = false
                if opening { takeFocus() }
                phase = .animating
                animate(to: 1, duration: 0.12 + 0.30 * Double(1 - progress)) { [weak self] in self?.phase = .shown }
                holdBackground = false
                // 张开没成立但系统那边可能已经推开了窗口：推回去。
                if !opening, !testMode { DesktopGesture.settle(wantShown: false, systemHelps: false) }
            } else if !opening, holdBackground {
                hideAfterUndoingSystemPush()
            } else {
                hide(restoreFocus: !opening, reason: "gesture")
                // 张开只关闭启动台。核对系统有没有同时把窗口推开，推开了就推回去。
                if !opening, !testMode {
                    if GestureTap.shared.canBlock {
                        DesktopGesture.verifyBlocked { GestureTap.shared.noteBlockFailed() }
                    } else {
                        DesktopGesture.settle(wantShown: false, systemHelps: false)
                    }
                }
            }
        }
    }

    // MARK: 调试

    func statusDescription() -> String {
        "phase=\(phase.rawValue) progress=\(String(format: "%.2f", progress)) active=\(NSApp.isActive) key=\(window.isKeyWindow) frame=\(window.frame)"
    }

    /// 把当前窗口内容存成 PNG（仅供自测）。
    /// 自测用：之后每次鼠标按下，连续截取本窗口 0.8 秒内实际显示的画面存到 dir，用来逐帧检查动画。
    /// 文件名是 r<第几次按下>-<按下后的毫秒数>.jpg。配合自测模式用，窗口在壁纸下面也能截到。
    func captureFrames(to dir: String) {
        var round = 0
        window.onMouseDown = { [weak self] in
            guard let self, round < 20 else { return }
            round += 1
            let round = round
            let number = UInt32(self.window.windowNumber)
            let start = CACurrentMediaTime()
            DispatchQueue.global(qos: .userInteractive).async {
                typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
                let capture = unsafeBitCast(p, to: CaptureFn.self)
                var frames: [(Int, CGImage)] = []
                while CACurrentMediaTime() - start < 0.8, frames.count < 62 {
                    let ms = Int((CACurrentMediaTime() - start) * 1000)
                    if let image = capture(.null, 1 << 3, number, (1 << 0) | (1 << 4))?.takeRetainedValue() { frames.append((ms, image)) }
                    usleep(8000)
                }
                for (ms, image) in frames {
                    let rep = NSBitmapImageRep(cgImage: image)
                    let name = String(format: "%@/r%d-%04d.jpg", dir, round, ms)
                    try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: URL(fileURLWithPath: name))
                }
                GestureLog.add("capture round \(round): \(frames.count) frames")
            }
        }
    }

    func snapshot(to path: String) {
        typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        var image: CGImage?
        if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let capture = unsafeBitCast(p, to: CaptureFn.self)
            image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
        }
        guard let image else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

// MARK: - 自测脚本

extension LaunchpadController {
    /// 依次执行一串合成输入，走真实的事件分发路径。坐标为左上角原点的窗口坐标。
    /// 例：d:300,200;w:200;m:500,220;u:500,220  或  k:wei;k:return  或  s:-40,0,12
    func runScript(_ script: String) {
        let steps = script.split(separator: ";").map(String.init)
        var delay: TimeInterval = 0
        for step in steps {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let op = parts[0]
            let arg = parts[1]
            if op == "w" {
                delay += (Double(arg) ?? 0) / 1000
                continue
            }
            delay += 0.03
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.perform(op, arg)
            }
        }
    }

    private func perform(_ op: String, _ arg: String) {
        let numbers = arg.split(separator: ",").compactMap { Double($0) }
        func point() -> CGPoint? {
            numbers.count >= 2 ? CGPoint(x: numbers[0], y: window.frame.height - numbers[1]) : nil
        }
        func mouse(_ type: NSEvent.EventType) {
            guard let p = point(), let event = NSEvent.mouseEvent(
                with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            window.sendEvent(event)
        }
        switch op {
        case "d": mouse(.leftMouseDown)
        case "m": mouse(.leftMouseDragged)
        case "u": mouse(.leftMouseUp)
        case "k":
            let special: [String: (UInt16, String)] = [
                "esc": (53, "\u{1B}"), "return": (36, "\r"), "tab": (48, "\t"), "delete": (51, "\u{7F}"),
                "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
            ]
            let keys: [(UInt16, String)] = special[arg].map { [$0] } ?? arg.map { (UInt16(0), String($0)) }
            for (code, chars) in keys {
                guard let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
                window.sendEvent(event)
            }
        case "s":
            // s:每步dx,每步dy,步数 —— 模拟触控板双指滚动（带起止阶段）。
            guard numbers.count >= 3 else { return }
            let count = Int(numbers[2])
            for i in 0...(count + 1) {
                let phase: Int64 = i == 0 ? 1 : (i == count + 1 ? 4 : 2)
                let moving = i > 0 && i <= count
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: moving ? Int32(numbers[1]) : 0,
                                       wheel2: moving ? Int32(numbers[0]) : 0, wheel3: 0) else { continue }
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                if let event = NSEvent(cgEvent: cg) { root.scrollWheel(with: event) }
            }
        default: break
        }
    }
}
