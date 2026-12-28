import AppKit
import QuartzCore

/// 分页网格：负责条目排布、翻页和命中测试。主界面、文件夹和搜索结果各用一个。
final class GridLayer: CALayer {
    private(set) var m: Metrics!
    private(set) var cellOrigin: CGPoint = .zero
    private(set) var pages: [[String]] = [[]]
    private(set) var page = 0
    private(set) var scroller: CALayer!
    private(set) var dots: DotsLayer?
    /// 拖拽中的条目：仍占着格子，但图层不由网格摆放。
    var hiddenKey: String?
    var layerProvider: ((String) -> ItemLayer?)?
    /// 让位动画的起点格：离它越远的条目起步越晚一点，看起来是依次让开。
    var reflowPivot: (page: Int, index: Int)?
    private var attached: [String: ItemLayer] = [:]

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    init(metrics: Metrics, frame: CGRect, cellOrigin: CGPoint, dotsCenterY: CGFloat?) {
        super.init()
        m = metrics
        self.cellOrigin = cellOrigin
        self.frame = frame
        scroller = CALayer()
        scroller.anchorPoint = .zero
        scroller.bounds = CGRect(origin: .zero, size: frame.size)
        scroller.position = .zero
        addSublayer(scroller)
        if let y = dotsCenterY {
            let d = DotsLayer(center: CGPoint(x: frame.width / 2, y: y))
            addSublayer(d)
            dots = d
        }
    }

    var pageWidth: CGFloat { bounds.width }
    var pageCount: Int { pages.count }
    var currentKeys: [String] { page < pages.count ? pages[page] : [] }

    // MARK: 排布

    func setPages(_ new: [[String]], animated: Bool) {
        pages = new.isEmpty ? [[]] : new
        if page >= pages.count {
            page = pages.count - 1
            snapToPage()
        }
        sync(animated: animated)
    }

    /// 条目中心在滚动层坐标里的位置。
    func center(page p: Int, index: Int) -> CGPoint {
        let col = index % Metrics.columns
        let row = index / Metrics.columns
        return CGPoint(x: CGFloat(p) * pageWidth + cellOrigin.x + (CGFloat(col) + 0.5) * m.cellW,
                       y: cellOrigin.y + CGFloat(row) * m.cellH + m.cellH / 2)
    }

    func location(of key: String) -> (page: Int, index: Int)? {
        for (p, keys) in pages.enumerated() {
            if let i = keys.firstIndex(of: key) { return (p, i) }
        }
        return nil
    }

    func sync(animated: Bool) {
        var wanted = Set<String>()
        for (p, keys) in pages.enumerated() {
            for (i, key) in keys.enumerated() {
                wanted.insert(key)
                guard key != hiddenKey, let layer = layerProvider?(key) else { continue }
                let pos = center(page: p, index: i)
                if layer.superlayer !== scroller {
                    withoutActions {
                        layer.removeFromSuperlayer()
                        scroller.addSublayer(layer)
                        layer.removeAnimation(forKey: "position")
                        layer.position = pos
                    }
                } else {
                    let visible = abs(p - page) <= 1
                    var delay: CFTimeInterval = 0
                    if let pivot = reflowPivot, pivot.page == p {
                        delay = Double(min(5, abs(i - pivot.index))) * 0.014
                    }
                    layer.setPosition(pos, animated: animated && visible, delay: delay)
                }
                attached[key] = layer
            }
        }
        for (key, layer) in attached where !wanted.contains(key) {
            if layer.superlayer === scroller { layer.removeFromSuperlayer() }
            attached[key] = nil
        }
        dots?.update(count: pages.count, current: page)
    }

    // MARK: 翻页

    var offset: CGFloat { -scroller.position.x }
    var presentationOffset: CGFloat { -((scroller.presentation() ?? scroller).position.x) }
    var maxOffset: CGFloat { CGFloat(max(0, pages.count - 1)) * pageWidth }

    func setOffset(_ x: CGFloat) {
        withoutActions {
            scroller.removeAnimation(forKey: "position")
            scroller.position = CGPoint(x: -x, y: 0)
        }
    }

    private func snapToPage() {
        setOffset(CGFloat(page) * pageWidth)
    }

    func setPage(_ p: Int, animated: Bool) {
        page = max(0, min(pages.count - 1, p))
        let target = CGPoint(x: -CGFloat(page) * pageWidth, y: 0)
        if animated {
            let from = (scroller.presentation() ?? scroller).position
            let spring = CASpringAnimation(keyPath: "position")
            spring.fromValue = NSValue(point: from)
            spring.toValue = NSValue(point: target)
            spring.mass = 1
            spring.stiffness = 240
            spring.damping = 28
            spring.duration = spring.settlingDuration
            withoutActions {
                scroller.position = target
                scroller.add(spring, forKey: "position")
            }
        } else {
            snapToPage()
        }
        dots?.update(count: pages.count, current: page)
    }

    // MARK: 命中测试（参数为本图层坐标，针对当前页）

    func slot(at point: CGPoint) -> (index: Int, center: CGPoint)? {
        let col = Int(floor((point.x - cellOrigin.x) / m.cellW))
        let row = Int(floor((point.y - cellOrigin.y) / m.cellH))
        guard (0..<Metrics.columns).contains(col), (0..<Metrics.rows).contains(row) else { return nil }
        let center = CGPoint(x: cellOrigin.x + (CGFloat(col) + 0.5) * m.cellW,
                             y: cellOrigin.y + CGFloat(row) * m.cellH + m.cellH / 2)
        return (row * Metrics.columns + col, center)
    }

    /// 最接近该点的格子序号（点在网格外时取最近的行列）。
    /// 当前页第 index 格的中心（网格自身坐标）。
    func slotCenter(_ index: Int) -> CGPoint {
        let col = index % Metrics.columns
        let row = index / Metrics.columns
        return CGPoint(x: cellOrigin.x + (CGFloat(col) + 0.5) * m.cellW,
                       y: cellOrigin.y + CGFloat(row) * m.cellH + m.cellH / 2)
    }

    func nearestSlot(to point: CGPoint) -> (index: Int, center: CGPoint) {
        let col = max(0, min(Metrics.columns - 1, Int(floor((point.x - cellOrigin.x) / m.cellW))))
        let row = max(0, min(Metrics.rows - 1, Int(floor((point.y - cellOrigin.y) / m.cellH))))
        let center = CGPoint(x: cellOrigin.x + (CGFloat(col) + 0.5) * m.cellW,
                             y: cellOrigin.y + CGFloat(row) * m.cellH + m.cellH / 2)
        return (row * Metrics.columns + col, center)
    }

    func key(at point: CGPoint) -> String? {
        guard let s = slot(at: point), s.index < currentKeys.count else { return nil }
        let key = currentKeys[s.index]
        guard key != hiddenKey else { return nil }
        let dx = abs(point.x - s.center.x)
        let dy = abs(point.y - s.center.y)
        guard dx <= m.iconSize / 2 + 12, dy <= m.itemHeight / 2 + 6 else { return nil }
        return key
    }

    /// 当前页某格条目中心在本图层坐标里的位置。
    func centerOnCurrentPage(index: Int) -> CGPoint {
        let c = center(page: 0, index: index)
        return c
    }

    func itemLayer(_ key: String) -> ItemLayer? { attached[key] }
}
