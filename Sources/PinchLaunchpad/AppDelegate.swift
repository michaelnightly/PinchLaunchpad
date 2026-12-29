import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let commandNotification = Notification.Name(appBundleID + ".command")

    private let controller = LaunchpadController.shared
    private let catalog = AppCatalog.shared
    private let store = LayoutStore.shared
    private var launchedInBackground = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 登录时自动启动、或带 --background 启动时，只常驻不弹出。
        let event = NSAppleEventManager.shared().currentAppleEvent
        let asLoginItem = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        launchedInBackground = asLoginItem
            || CommandLine.arguments.contains("--background")
            || ProcessInfo.processInfo.systemUptime < 90
            || AppDelegate.sessionJustStarted()
    }

    /// 程序坞或访达刚启动不久，说明用户刚登录，这次启动来自登录项。
    private static func sessionJustStarted() -> Bool {
        for id in ["com.apple.dock", "com.apple.finder"] {
            if let date = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.launchDate,
               Date().timeIntervalSince(date) < 60 {
                return true
            }
        }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        catalog.scanNow()
        store.load(catalog: catalog)
        controller.setUp()

        catalog.onIconLoaded = { [weak self] path in self?.controller.root.iconLoaded(path) }
        catalog.onChange = { [weak self] in self?.controller.root.catalogChanged() }
        catalog.preloadIcons()
        catalog.startWatching()

        let monitor = MultitouchMonitor.shared
        monitor.onEvent = { [weak self] event in self?.controller.handle(event) }
        GestureTap.shared.start()
        monitor.start()

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)),
                                                            name: AppDelegate.commandNotification, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        registerLoginItem()
        if !launchedInBackground { controller.show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        GestureLog.add("reopen -> toggle")
        controller.toggle()
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        controller.appDidResignActive()
    }

    @objc private func didWake() {
        MultitouchMonitor.shared.restart()
    }

    @objc private func spaceChanged() {
        if controller.phase == .shown, !NSApp.isActive { controller.hide(restoreFocus: false, reason: "space changed") }
    }

    /// 装在“应用程序”文件夹里时，首次运行登记为登录项。之后用户在系统设置里关掉就不再自动打开。
    private func registerLoginItem() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundlePath.hasPrefix("/Applications/"), !defaults.bool(forKey: "loginItemConfigured") else { return }
        do {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            defaults.set(true, forKey: "loginItemConfigured")
        } catch {
            log("login item registration failed: \(error.localizedDescription)")
        }
    }

    // MARK: 外部命令（PinchLaunchpad --cmd toggle 等）

    @objc private func command(_ notification: Notification) {
        guard let text = notification.object as? String else { return }
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "toggle": controller.toggle()
        case "show": controller.show()
        case "hide": controller.hide(reason: "command")
        case "status":
            guard parts.count > 1 else { return }
            try? statusText().write(toFile: parts[1], atomically: true, encoding: .utf8)
        case "frames":
            // frames:<目录> —— 自测：之后每次鼠标按下，逐帧截取动画存到该目录。
            guard parts.count > 1 else { return }
            controller.captureFrames(to: parts[1])
        case "snapshot":
            guard parts.count > 1 else { return }
            controller.snapshot(to: parts[1])
        case "tap":
            // tap:fake —— 自测：假装系统手势刚结束。
            // tap:pretend / tap:real —— 自测：假装可以拦截。tap:hid / tap:session —— 截取位置。tap:reset —— 清掉拦截失败计数。
            guard parts.count > 1 else { return }
            switch parts[1] {
            case "fake": GestureTap.shared.simulateSystemPinchEnded()
            case "pretend": GestureTap.shared.setPretendBlocking(true)
            case "real": GestureTap.shared.setPretendBlocking(false)
            case "hid", "session": GestureTap.shared.setLocation(parts[1])
            case "reset": GestureTap.shared.resetBlockFailures()
            case "reinstall": GestureTap.shared.reinstall()
            default: break
            }
        case "login":
            // login:on / login:off —— 登记或取消开机自动启动。
            guard parts.count > 1 else { return }
            do {
                if parts[1] == "off" {
                    try SMAppService.mainApp.unregister()
                } else if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
                UserDefaults.standard.set(true, forKey: "loginItemConfigured")
            } catch {
                log("login item change failed: \(error.localizedDescription)")
            }
        case "dock":
            // dock:hide / dock:show —— 启动台显示时隐藏或保留程序坞。
            guard parts.count > 1 else { return }
            controller.hidesDock = parts[1] != "show"
        case "learned":
            // learned / learned:on / learned:off —— 清掉或直接设定“系统的显示桌面手势是否开着”的判断。
            if parts.count > 1, parts[1] == "on" || parts[1] == "off" {
                UserDefaults.standard.set(parts[1] == "on", forKey: "systemShowDesktopGesture")
            } else {
                UserDefaults.standard.removeObject(forKey: "systemShowDesktopGesture")
            }
        case "pinch":
            // pinch:in / pinch:out / pinch:in,0.5（停在中途） / pinch:end,0|1
            guard parts.count > 1 else { return }
            let args = parts[1].split(separator: ",").map(String.init)
            if args[0] == "end" {
                controller.handle(.ended(args.count > 1 && args[1] == "1"))
                return
            }
            let stop = args.count > 1 ? (Double(args[1]) ?? 1) : 1
            controller.handle(.began(args[0] == "in" ? .pinchIn : .spreadOut))
            let steps = 18
            for i in 1...steps {
                let value = stop * Double(i) / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.012) { [weak self] in
                    self?.controller.handle(.changed(value))
                    if i == steps, args.count == 1 { self?.controller.handle(.ended(true)) }
                }
            }
        case "speed":
            // 放慢界面动画，便于逐帧检查（仅供自测）。
            if parts.count > 1, let value = Float(parts[1]) { controller.root.contentLayer.speed = value }
        case "quit": NSApp.terminate(nil)
        case "testmode":
            controller.hide(animated: false)
            controller.testMode = parts.count > 1 && parts[1] == "on"
        case "run":
            guard parts.count > 1 else { return }
            controller.runScript(parts[1])
        case "key":
            guard parts.count > 1 else { return }
            controller.root.debugKey(parts[1])
        default: break
        }
    }

    private func statusText() -> String {
        let monitor = MultitouchMonitor.shared
        var lines: [String] = []
        lines.append("bundlePath=\(Bundle.main.bundlePath)")
        lines.append("touch: devices=\(monitor.deviceCount) frames=\(monitor.frames) gestures=\(monitor.gestures) error=\(monitor.lastError ?? "none")")
        lines.append("window: \(controller.statusDescription()) level=\(controller.windowLevel) hidesDock=\(controller.hidesDock)")
        lines.append("apps=\(catalog.apps.count) pages=\(store.pages.map { $0.count }) folders=\(store.folders.mapValues { $0.apps.count })")
        lines.append("import: \(store.importSummary ?? (store.importedLegacy ? "done earlier" : "none"))")
        lines.append("gesture: \(DesktopGesture.statusDescription)")
        lines.append("tap: \(GestureTap.shared.statusDescription)")
        lines.append("loginItem=\(SMAppService.mainApp.status.rawValue)")
        lines.append("view: \(controller.root.debugState())")
        return lines.joined(separator: "\n") + "\n"
    }
}
