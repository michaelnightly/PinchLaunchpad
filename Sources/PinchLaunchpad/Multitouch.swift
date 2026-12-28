import Foundation
import IOKit

enum PinchDirection {
    case pinchIn
    case spreadOut
}

enum PinchEvent {
    case began(PinchDirection)
    case changed(Double)   // 0...1 的进度
    case ended(Bool)       // true 表示手势成立
}

struct TouchPoint {
    var id: Int32
    var x: Double   // 毫米
    var y: Double
}

/// 四指/五指抓拢与张开的识别。
///
/// 逐帧只比较前后两帧都在的手指，累计缩放量、半径变化和整体平移；
/// 抬手时按缩放量判定，并用“平移远大于半径变化”排除四指滑动。
/// 阈值来自实机录制的轨迹。
final class PinchRecognizer {
    static let commitIn = 0.87
    static let commitOut = 1.15
    static let fullIn = 0.66
    static let fullOut = 1.50
    static let moveRatio = 2.5
    static let beginRadial = 2.0   // 毫米

    var handler: ((PinchEvent) -> Void)?
    private(set) var isTracking = false

    private var prev: [TouchPoint] = []
    private var logScale = 0.0
    private var radial = 0.0
    private var moveX = 0.0
    private var moveY = 0.0
    private var peak = 0
    private var active: PinchDirection?

    init() {
        prev.reserveCapacity(12)
    }

    func reset() {
        isTracking = false
        active = nil
        prev.removeAll(keepingCapacity: true)
    }

    func feed(_ cur: [TouchPoint]) {
        let k = cur.count
        if k < 3 {
            if isTracking { finish() }
            if !prev.isEmpty { prev.removeAll(keepingCapacity: true) }
            return
        }
        if !isTracking {
            isTracking = true
            logScale = 0
            radial = 0
            moveX = 0
            moveY = 0
            peak = 0
            active = nil
        }
        if k > peak { peak = k }

        // 前后两帧共同手指的质心与平均半径。
        var n = 0.0
        var ax = 0.0, ay = 0.0, bx = 0.0, by = 0.0
        for c in cur {
            for p in prev where p.id == c.id {
                ax += p.x; ay += p.y
                bx += c.x; by += c.y
                n += 1
            }
        }
        if n >= 3 {
            ax /= n; ay /= n; bx /= n; by /= n
            var ra = 0.0, rb = 0.0
            for c in cur {
                for p in prev where p.id == c.id {
                    ra += hypot(p.x - ax, p.y - ay)
                    rb += hypot(c.x - bx, c.y - by)
                }
            }
            ra /= n; rb /= n
            if ra > 1, rb > 1 { logScale += log(rb / ra) }
            radial += rb - ra
            moveX += bx - ax
            moveY += by - ay
        }
        prev.removeAll(keepingCapacity: true)
        prev.append(contentsOf: cur)

        if active == nil, peak >= 4, abs(radial) >= PinchRecognizer.beginRadial,
           hypot(moveX, moveY) <= PinchRecognizer.moveRatio * abs(radial) {
            let dir: PinchDirection = radial < 0 ? .pinchIn : .spreadOut
            active = dir
            handler?(.began(dir))
        }
        if let dir = active {
            handler?(.changed(progress(dir)))
        }
    }

    private func progress(_ dir: PinchDirection) -> Double {
        let full = dir == .pinchIn ? log(PinchRecognizer.fullIn) : log(PinchRecognizer.fullOut)
        return min(1, max(0, logScale / full))
    }

    private func verdict() -> PinchDirection? {
        guard peak >= 4, hypot(moveX, moveY) <= PinchRecognizer.moveRatio * abs(radial) else { return nil }
        let scale = exp(logScale)
        if scale <= PinchRecognizer.commitIn { return .pinchIn }
        if scale >= PinchRecognizer.commitOut { return .spreadOut }
        return nil
    }

    private func finish() {
        isTracking = false
        let result = verdict()
        if let dir = active {
            handler?(.ended(result == dir))
        } else if let result {
            handler?(.began(result))
            handler?(.ended(true))
        }
        active = nil
    }
}

// MARK: - MultitouchSupport 绑定

private typealias MTDeviceRef = UnsafeMutableRawPointer
private typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

private let mtContactCallback: MTContactCallback = { device, touches, count, _, _ in
    MultitouchMonitor.shared.handle(device: device, touches: touches, count: Int(count))
    return 0
}

private let mtDeviceArrived: IOServiceMatchingCallback = { _, iterator in
    var found = false
    while case let service = IOIteratorNext(iterator), service != 0 {
        IOObjectRelease(service)
        found = true
    }
    if found { MultitouchMonitor.shared.deviceListChanged() }
}

/// 读取触控板原始触点（系统自带的 MultitouchSupport），并把手势事件送到主线程。
final class MultitouchMonitor {
    static let shared = MultitouchMonitor()

    /// 主线程回调。
    var onEvent: ((PinchEvent) -> Void)?

    private(set) var frames: UInt64 = 0
    private(set) var gestures: UInt64 = 0
    private(set) var deviceCount = 0
    private(set) var lastError: String?

    private struct Device {
        let ref: MTDeviceRef
        let width: Double
        let height: Double
    }

    private let recognizer = PinchRecognizer()
    private var lock = os_unfair_lock()
    private var devices: [Device] = []
    private var deviceList: CFArray?
    private var buffer: [TouchPoint] = []
    private var sessionDevice: MTDeviceRef?
    private var lib: UnsafeMutableRawPointer?
    private var notifyPort: IONotificationPortRef?
    private var arrivalIterator: io_iterator_t = 0
    private var armed = false
    private var restartPending = false

    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
    private typealias StartFn = @convention(c) (MTDeviceRef, Int32) -> Int32
    private typealias StopFn = @convention(c) (MTDeviceRef) -> Int32
    private typealias DimsFn = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private var createList: CreateListFn?
    private var register: RegisterFn?
    private var unregister: RegisterFn?
    private var startDevice: StartFn?
    private var stopDevice: StopFn?
    private var getDims: DimsFn?

    private init() {
        buffer.reserveCapacity(12)
        recognizer.handler = { [weak self] event in
            guard let self else { return }
            if case .ended(true) = event { self.gestures &+= 1 }
            DispatchQueue.main.async { self.onEvent?(event) }
        }
    }

    private func sym<T>(_ name: String, as type: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    @discardableResult
    func start() -> Bool {
        if lib == nil {
            lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
            createList = sym("MTDeviceCreateList", as: CreateListFn.self)
            register = sym("MTRegisterContactFrameCallback", as: RegisterFn.self)
            unregister = sym("MTUnregisterContactFrameCallback", as: RegisterFn.self)
            startDevice = sym("MTDeviceStart", as: StartFn.self)
            stopDevice = sym("MTDeviceStop", as: StopFn.self)
            getDims = sym("MTDeviceGetSensorSurfaceDimensions", as: DimsFn.self)
        }
        guard let createList, let register, let startDevice else {
            lastError = "MultitouchSupport unavailable"
            return false
        }
        stop()
        guard let list = createList()?.takeRetainedValue() else {
            lastError = "no device list"
            return false
        }
        var found: [Device] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let ref = UnsafeMutableRawPointer(mutating: raw)
            var w: Int32 = 0
            var h: Int32 = 0
            _ = getDims?(ref, &w, &h)
            let width = w > 0 ? Double(w) / 100 : 124.8
            let height = h > 0 ? Double(h) / 100 : 76.8
            found.append(Device(ref: ref, width: width, height: height))
        }
        os_unfair_lock_lock(&lock)
        deviceList = list
        devices = found
        recognizer.reset()
        sessionDevice = nil
        os_unfair_lock_unlock(&lock)
        for d in found {
            register(d.ref, mtContactCallback)
            _ = startDevice(d.ref, 0)
        }
        deviceCount = found.count
        lastError = found.isEmpty ? "no multitouch device" : nil
        watchDeviceArrival()
        return !found.isEmpty
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        let old = devices
        devices = []
        os_unfair_lock_unlock(&lock)
        for d in old {
            unregister?(d.ref, mtContactCallback)
            _ = stopDevice?(d.ref)
        }
        deviceList = nil
        deviceCount = 0
    }

    /// 睡眠唤醒或设备增减后重新接管。
    func restart(after delay: TimeInterval = 1.0) {
        guard !restartPending else { return }
        restartPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.restartPending = false
            self.start()
        }
    }

    fileprivate func deviceListChanged() {
        guard armed else { return }
        restart(after: 1.5)
    }

    private func watchDeviceArrival() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let matching = IOServiceMatching("AppleMultitouchDevice")
        if IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching, mtDeviceArrived, nil, &arrivalIterator) == KERN_SUCCESS {
            // 取空首批已存在的设备，之后才把到达事件当作变化。
            while case let service = IOIteratorNext(arrivalIterator), service != 0 {
                IOObjectRelease(service)
            }
        }
        armed = true
    }

    fileprivate func handle(device: MTDeviceRef?, touches: UnsafeMutableRawPointer?, count: Int) {
        frames &+= 1
        // 少于三指且不在手势中：直接返回，日常移动光标时几乎没有开销。
        if count < 3 && !recognizer.isTracking { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if recognizer.isTracking, let sessionDevice, sessionDevice != device { return }
        var width = 124.8
        var height = 76.8
        for d in devices where d.ref == device {
            width = d.width
            height = d.height
        }
        buffer.removeAll(keepingCapacity: true)
        if let touches, count > 0 {
            for i in 0..<min(count, 16) {
                let base = i * 96
                let state = touches.load(fromByteOffset: base + 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }
                let path = touches.load(fromByteOffset: base + 16, as: Int32.self)
                let nx = touches.load(fromByteOffset: base + 32, as: Float.self)
                let ny = touches.load(fromByteOffset: base + 36, as: Float.self)
                buffer.append(TouchPoint(id: path, x: Double(nx) * width, y: Double(ny) * height))
            }
        }
        let wasTracking = recognizer.isTracking
        recognizer.feed(buffer)
        if !wasTracking, recognizer.isTracking { GestureTap.shared.ensureEnabled() }
        sessionDevice = recognizer.isTracking ? device : nil
    }
}
