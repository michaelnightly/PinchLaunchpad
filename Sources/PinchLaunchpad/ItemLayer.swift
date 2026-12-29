import AppKit
import QuartzCore

/// 网格里的一个条目：应用图标或文件夹图标，加下方的名称。
final class ItemLayer: CALayer {
    private(set) var key = ""
    private(set) var iconLayer: CALayer!
    private(set) var label: CATextLayer!
    private var dim: CALayer!
    private var tile: CALayer?
    private var minis: [CALayer] = []
    private var badge: CALayer?
    private var iconSide: CGFloat = 0
    private var pixelScale: CGFloat = 2

    /// 文件夹底板相对图标边长的比例（与应用图标主体的占比一致）。
    static let tileRatio: CGFloat = 0.80

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    init(key: String, title: String, metrics m: Metrics) {
        super.init()
        self.key = key
        iconSide = m.iconSize
        pixelScale = m.scale
        bounds = CGRect(x: 0, y: 0, width: m.itemWidth, height: m.itemHeight)
        anchorPoint = CGPoint(x: 0.5, y: 0.5)

        iconLayer = CALayer()
        iconLayer.frame = iconRect
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = m.scale
        iconLayer.minificationFilter = .trilinear
        addSublayer(iconLayer)

        if isFolderKey(key) { buildTile() }

        dim = CALayer()
        dim.backgroundColor = CGColor(gray: 0, alpha: 0.38)
        dim.isHidden = true
        if isFolderKey(key) {
            dim.frame = tileRect
            dim.cornerRadius = tileRect.width * 0.225
            dim.cornerCurve = .continuous
        } else {
            dim.frame = iconRect
            let mask = CALayer()
            mask.frame = dim.bounds
            mask.contentsGravity = .resizeAspect
            dim.mask = mask
        }
        addSublayer(dim)

        label = CATextLayer()
        label.frame = CGRect(x: 0, y: m.iconSize + m.labelGap, width: m.itemWidth, height: m.labelHeight)
        label.font = NSFont.systemFont(ofSize: m.labelFontSize, weight: .medium)
        label.fontSize = m.labelFontSize
        label.alignmentMode = .center
        label.truncationMode = .end
        label.isWrapped = false
        label.contentsScale = m.scale
        label.foregroundColor = CGColor(gray: 1, alpha: 1)
        label.shadowColor = CGColor(gray: 0, alpha: 1)
        label.shadowOpacity = 0.55
        label.shadowRadius = 2.5
        label.shadowOffset = CGSize(width: 0, height: 1)
        // 文字连同阴影缓存成位图，整屏缩放、翻页时不用每帧重算阴影。
        label.shouldRasterize = true
        label.rasterizationScale = m.scale
        label.string = title
        addSublayer(label)
    }

    var iconRect: CGRect {
        CGRect(x: (bounds.width - iconSide) / 2, y: 0, width: iconSide, height: iconSide)
    }

    /// 文件夹底板在本图层坐标里的位置。
    var tileRect: CGRect {
        let side = (iconSide * ItemLayer.tileRatio).rounded()
        return CGRect(x: (bounds.width - side) / 2, y: (iconSide - side) / 2, width: side, height: side)
    }

    var title: String {
        get { label.string as? String ?? "" }
        set { withoutActions { label.string = newValue } }
    }

    func setIcon(_ image: CGImage?) {
        withoutActions {
            iconLayer.contents = image
            dim.mask?.contents = image
        }
    }

    // MARK: 文件夹图标

    private func buildTile() {
        let t = CALayer()
        t.frame = tileRect
        t.cornerRadius = tileRect.width * 0.225
        t.cornerCurve = .continuous
        t.backgroundColor = CGColor(gray: 1, alpha: 0.20)
        t.borderColor = CGColor(gray: 1, alpha: 0.30)
        t.borderWidth = 0.5
        // 上亮下暗的一层高光，加一圈很淡的投影，让底板有玻璃的厚度感。
        let sheen = CAGradientLayer()
        sheen.frame = CGRect(origin: .zero, size: tileRect.size)
        sheen.colors = [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0.05), CGColor(gray: 1, alpha: 0)]
        sheen.locations = [0, 0.5, 1]
        sheen.startPoint = CGPoint(x: 0.5, y: 0)
        sheen.endPoint = CGPoint(x: 0.5, y: 1)
        sheen.cornerRadius = t.cornerRadius
        sheen.cornerCurve = .continuous
        t.addSublayer(sheen)
        t.shadowColor = CGColor(gray: 0, alpha: 1)
        t.shadowOpacity = 0.16
        t.shadowRadius = 6
        t.shadowOffset = CGSize(width: 0, height: 2)
        t.shadowPath = CGPath(roundedRect: sheen.frame, cornerWidth: t.cornerRadius, cornerHeight: t.cornerRadius, transform: nil)
        let side = tileRect.width
        let pad = side * 0.125
        let gap = side * 0.055
        let mini = (side - pad * 2 - gap * 2) / 3
        for i in 0..<9 {
            let layer = CALayer()
            layer.frame = CGRect(x: pad + CGFloat(i % 3) * (mini + gap), y: pad + CGFloat(i / 3) * (mini + gap),
                                 width: mini, height: mini)
            layer.contentsGravity = .resizeAspect
            layer.minificationFilter = .trilinear
            layer.contentsScale = pixelScale
            t.addSublayer(layer)
            minis.append(layer)
        }
        iconLayer.addSublayer(t)
        t.frame = iconLayer.convert(tileRect, from: self)
        tile = t
    }

    func setFolderIcons(_ images: [CGImage?]) {
        withoutActions {
            for (i, layer) in minis.enumerated() {
                layer.contents = i < images.count ? images[i] : nil
            }
        }
    }

    /// 拖拽悬停在上方、准备放入时的强调效果。
    func setDropTarget(_ on: Bool) {
        iconLayer.spring("transform.scale", to: on ? 1.18 : 1.0, stiffness: 340, damping: on ? 21 : 26)
        if !isFolderKey(key) {
            // 应用上方悬停时，在图标背后显出一块文件夹底板。
            if on, tile == nil, iconLayer.sublayers?.contains(where: { $0.name == "hoverTile" }) != true {
                let t = CALayer()
                t.frame = iconLayer.bounds.insetBy(dx: -iconSide * 0.02, dy: -iconSide * 0.02)
                t.cornerRadius = t.bounds.width * 0.225
                t.cornerCurve = .continuous
                t.backgroundColor = CGColor(gray: 1, alpha: 0.26)
                t.zPosition = -1
                t.name = "hoverTile"
                withoutActions {
                    t.opacity = 0
                    iconLayer.addSublayer(t)
                }
                t.animate("opacity", to: 1.0, duration: 0.16)
            } else if !on {
                iconLayer.sublayers?.filter { $0.name == "hoverTile" }.forEach { hover in
                    hover.name = nil
                    hover.animate("opacity", to: 0.0, duration: 0.14) { hover.removeFromSuperlayer() }
                }
            }
        }
    }

    // MARK: 拖拽时的挤压与放入

    private var nudge: CGFloat = 0

    /// 被拖着的图标挤过来时，顺着方向让开一点。跟手时直接设值，松开时弹回。
    func setNudge(_ x: CGFloat, animated: Bool) {
        guard abs(x - nudge) > 0.2 else { return }
        nudge = x
        if animated {
            spring("transform.translation.x", to: x, stiffness: 360, damping: 24)
        } else {
            withoutActions {
                removeAnimation(forKey: "transform.translation.x")
                setValue(x, forKeyPath: "transform.translation.x")
            }
        }
    }

    /// 文件夹底板里第 slot 个小图标的位置（本图层坐标）；超出九格时返回底板中央的一格。
    func miniRect(_ slot: Int) -> CGRect? {
        guard let tile, !minis.isEmpty else { return nil }
        let mini = minis[min(slot, minis.count - 1)]
        if slot < minis.count { return convert(mini.frame, from: tile) }
        let side = mini.bounds.width
        let center = convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), from: tile)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    /// 九宫格里第 slot 个小图标显示的图片；这一格空着时为 nil。
    func miniContents(_ slot: Int) -> Any? {
        slot < minis.count ? minis[slot].contents : nil
    }

    /// 图标（不含名称）中心相对本图层锚点的偏移。
    var iconOffset: CGPoint {
        CGPoint(x: iconRect.midX - bounds.width * anchorPoint.x, y: iconRect.midY - bounds.height * anchorPoint.y)
    }

    /// 文件夹底板连同里面的小图标整体显示或隐藏。展开时由长大的底板和飞出去的应用图标顶替；收起时再接回来。
    func fadeTile(from start: Float? = nil, to opacity: Float, duration: CFTimeInterval = 0, delay: CFTimeInterval = 0) {
        guard let tile else { return }
        if duration > 0 {
            tile.animate("opacity", from: start, to: opacity, duration: duration, delay: delay, timing: .standard)
        } else {
            withoutActions {
                tile.removeAnimation(forKey: "opacity")
                tile.opacity = opacity
            }
        }
    }

    func setMiniHidden(_ slot: Int, _ hidden: Bool) {
        guard slot < minis.count else { return }
        withoutActions { minis[slot].opacity = hidden ? 0 : 1 }
    }

    /// 新建的文件夹：底板从悬停时的大小收到位，名称淡入。
    func animateFolderAppear() {
        guard let tile else { return }
        withoutActions {
            tile.opacity = 0
            tile.setValue(1.5, forKeyPath: "transform.scale")
            label.opacity = 0
        }
        tile.animate("opacity", to: 1.0, duration: 0.16)
        tile.spring("transform.scale", to: 1.0, stiffness: 300, damping: 24)
        label.animate("opacity", to: 1.0, duration: 0.3)
    }

    /// 有图标落进来时，底板轻轻鼓一下。
    func pulseTile() {
        guard let tile else { return }
        withoutActions { tile.setValue(1.07, forKeyPath: "transform.scale") }
        tile.spring("transform.scale", to: 1.0, stiffness: 320, damping: 16)
    }

    // MARK: 状态

    func setPressed(_ on: Bool) {
        // 文件夹按下时不变暗：松手那一刻要直接从图标本身展开，中间不能有别的变化。
        guard tile == nil else { return }
        withoutActions { dim.isHidden = !on }
    }

    func setJiggling(_ on: Bool) {
        if on {
            guard animation(forKey: "jiggle") == nil else { return }
            let anim = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let amp = 0.032
            anim.values = [-amp, amp, -amp]
            anim.duration = 0.25 + Double.random(in: 0...0.06)
            anim.repeatCount = .infinity
            anim.timeOffset = Double.random(in: 0...0.25)
            add(anim, forKey: "jiggle")
        } else {
            removeAnimation(forKey: "jiggle")
        }
    }

    func setDeleteBadge(_ on: Bool) {
        if on {
            guard badge == nil else { return }
            let size: CGFloat = 22
            let b = CALayer()
            b.frame = CGRect(x: iconRect.minX - 2, y: -2, width: size, height: size)
            b.cornerRadius = size / 2
            b.backgroundColor = CGColor(gray: 0.86, alpha: 0.96)
            b.borderColor = CGColor(gray: 0.45, alpha: 0.5)
            b.borderWidth = 0.5
            b.shadowOpacity = 0.25
            b.shadowRadius = 2
            b.shadowOffset = CGSize(width: 0, height: 1)
            let cross = CAShapeLayer()
            let path = CGMutablePath()
            let inset: CGFloat = 7
            path.move(to: CGPoint(x: inset, y: inset))
            path.addLine(to: CGPoint(x: size - inset, y: size - inset))
            path.move(to: CGPoint(x: size - inset, y: inset))
            path.addLine(to: CGPoint(x: inset, y: size - inset))
            cross.path = path
            cross.strokeColor = CGColor(gray: 0.25, alpha: 1)
            cross.lineWidth = 1.6
            cross.lineCap = .round
            cross.frame = b.bounds
            b.addSublayer(cross)
            addSublayer(b)
            badge = b
        } else {
            badge?.removeFromSuperlayer()
            badge = nil
        }
    }

    /// 删除按钮在本图层坐标里的点击范围。
    var badgeHitRect: CGRect? {
        badge.map { $0.frame.insetBy(dx: -5, dy: -5) }
    }
}

/// 页码圆点。
final class DotsLayer: CALayer {
    static let dotSize: CGFloat = 7
    static let spacing: CGFloat = 17
    private var dots: [CALayer] = []
    private var centerPoint: CGPoint = .zero

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    init(center: CGPoint) {
        super.init()
        centerPoint = center
    }

    func update(count: Int, current: Int) {
        withoutActions {
            if dots.count != count {
                dots.forEach { $0.removeFromSuperlayer() }
                dots = (0..<count).map { i in
                    let d = CALayer()
                    d.bounds = CGRect(x: 0, y: 0, width: DotsLayer.dotSize, height: DotsLayer.dotSize)
                    d.cornerRadius = DotsLayer.dotSize / 2
                    d.position = CGPoint(x: (CGFloat(i) + 0.5) * DotsLayer.spacing, y: 10)
                    addSublayer(d)
                    return d
                }
                let width = CGFloat(count) * DotsLayer.spacing
                frame = CGRect(x: centerPoint.x - width / 2, y: centerPoint.y - 10, width: width, height: 20)
            }
            isHidden = count <= 1
            for (i, d) in dots.enumerated() {
                d.backgroundColor = CGColor(gray: 1, alpha: i == current ? 0.95 : 0.35)
            }
        }
    }

    /// 点（父图层坐标）落在哪个圆点上。
    func index(at point: CGPoint) -> Int? {
        guard !isHidden, frame.insetBy(dx: -4, dy: -6).contains(point) else { return nil }
        let i = Int((point.x - frame.minX) / DotsLayer.spacing)
        return (0..<dots.count).contains(i) ? i : nil
    }
}
