import AppKit

let arguments = CommandLine.arguments

// 给已在运行的实例发命令：PinchLaunchpad --cmd toggle|show|hide
if let index = arguments.firstIndex(of: "--cmd"), index + 1 < arguments.count {
    DistributedNotificationCenter.default().postNotificationName(
        AppDelegate.commandNotification, object: arguments[index + 1], userInfo: nil, deliverImmediately: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    exit(0)
}

// 只保留一个实例；重复启动时让已有实例弹出。
let others = NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
if !others.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        AppDelegate.commandNotification, object: "show", userInfo: nil, deliverImmediately: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
