import AppKit
import QuartzCore

/// 启动台主视图：承载全部图层，处理键盘、搜索和文件夹的展开收起。
/// 鼠标、滚动和拖拽在 RootView+Interaction.swift。
final class RootView: NSView, NSTextFieldDelegate {
    unowned let controller: LaunchpadController
    let catalog = AppCatalog.shared
    let store = LayoutStore.shared
    private(set) var m: Metrics

    let contentLayer = CALayer()
    private(set) var mainGrid: GridLayer!
    private(set) var resultGrid: GridLayer!
    private(set) var folderGrid: GridLayer!
    let folderContainer = CALayer()
    let folderPanel = CALayer()
    /// 开合过程中的底板：样子和文件夹图标的底板一样，从图标处长到面板大小，再交给面板。
    let folderMorph = CAGradientLayer()
    let folderPreview = CALayer()
    /// 已经提前建好图标的文件夹（见 prepareFolder）。
    var preparedFolderKey: String?
    let folderTitle = CATextLayer()
    let selectionLayer = CALayer()
    let dragLayer = CALayer()
    weak var searchBox: SearchBox?
    /// 最近一次鼠标按下是否落在本视图上。
    var downReceived = false

    var mainLayers: [String: ItemLayer] = [:]
    var folderLayers: [String: ItemLayer] = [:]
    var resultLayers: [String: ItemLayer] = [:]

    var openFolderKey: String?
    var query = ""
    var results: [String] = []
    var selection: Int?
    var jiggling = false
    var jiggleByOption = false
    var renameField: NSTextField?

    // 鼠标与滚动状态（由交互扩展使用）
    var downPoint: CGPoint = .zero
    var downKey: String?
    var downGrid: GridLayer?
    var downConsumed = false
    var backgroundDragBase: CGFloat?
    var backgroundDragGrid: GridLayer?
    var longPress: DispatchWorkItem?
    var drag: DragState?
    var scrollBase: CGFloat = 0
    var scrollAccum: CGFloat = 0
    var scrollLast: CGFloat = 0
    var scrollGrid: GridLayer?
    var wheelAccum: CGFloat = 0
    var lastWheelFlip: TimeInterval = 0

    init(controller: LaunchpadController, metrics: Metrics) {
        self.controller = controller
        self.m = metrics
        super.init(frame: CGRect(origin: .zero, size: metrics.size))
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 搭建

    private func build() {
        guard let root = layer else { return }
        let bounds = CGRect(origin: .zero, size: m.size)
        withoutActions {
            root.sublayers = nil
            contentLayer.sublayers = nil
            folderContainer.sublayers = nil
            dragLayer.sublayers = nil

            contentLayer.bounds = bounds
            contentLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            contentLayer.position = bounds.center
            root.addSublayer(contentLayer)

            mainGrid = GridLayer(metrics: m, frame: bounds, cellOrigin: m.gridRect.origin, dotsCenterY: m.dotsY)
            mainGrid.layerProvider = { [unowned self] key in self.itemLayer(for: key, in: &self.mainLayers) }
            contentLayer.addSublayer(mainGrid)

            resultGrid = GridLayer(metrics: m, frame: bounds, cellOrigin: m.gridRect.origin, dotsCenterY: nil)
            resultGrid.layerProvider = { [unowned self] key in self.itemLayer(for: key, in: &self.resultLayers) }
            resultGrid.opacity = 0
            contentLayer.addSublayer(resultGrid)

            folderContainer.bounds = bounds
            folderContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            folderContainer.position = bounds.center
            folderContainer.isHidden = true
            contentLayer.addSublayer(folderContainer)

            folderPanel.frame = m.folderPanel
            folderPanel.cornerRadius = 40
            folderPanel.cornerCurve = .continuous
            if controller.hasFolderGlass {
                // 面板由玻璃材质视图绘制，这里只保留位置。
                folderPanel.backgroundColor = nil
                folderPanel.borderWidth = 0
            } else {
                folderPanel.backgroundColor = CGColor(gray: 1, alpha: 0.20)
                folderPanel.borderColor = CGColor(gray: 1, alpha: 0.16)
                folderPanel.borderWidth = 0.5
            }
            folderMorph.frame = m.folderPanel
            folderMorph.cornerRadius = 40
            folderMorph.cornerCurve = .continuous
            folderMorph.masksToBounds = true
            folderMorph.backgroundColor = CGColor(gray: 1, alpha: 0.20)
            folderMorph.borderColor = CGColor(gray: 1, alpha: 0.30)
            folderMorph.borderWidth = 0.5
            folderMorph.colors = [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0.05), CGColor(gray: 1, alpha: 0)]
            folderMorph.locations = [0, 0.5, 1]
            folderMorph.startPoint = CGPoint(x: 0.5, y: 0)
            folderMorph.endPoint = CGPoint(x: 0.5, y: 1)
            folderMorph.opacity = 0
            folderContainer.addSublayer(folderMorph)
            folderPreview.sublayers = nil
            folderPreview.frame = bounds
            folderContainer.addSublayer(folderPreview)
            folderContainer.addSublayer(folderPanel)

            preparedFolderKey = nil
            folderGrid = GridLayer(metrics: m, frame: m.folderPanel, cellOrigin: m.folderCellOrigin,
                                   dotsCenterY: m.folderPanel.height - 18)
            folderGrid.masksToBounds = true
            folderGrid.cornerRadius = 40
            folderGrid.cornerCurve = .continuous
            folderGrid.layerProvider = { [unowned self] key in self.itemLayer(for: key, in: &self.folderLayers) }
            folderContainer.addSublayer(folderGrid)

            folderTitle.frame = folderTitleRect
            folderTitle.font = NSFont.systemFont(ofSize: 28, weight: .regular)
            folderTitle.fontSize = 28
            folderTitle.alignmentMode = .center
            folderTitle.truncationMode = .end
            folderTitle.contentsScale = m.scale
            folderTitle.foregroundColor = CGColor(gray: 1, alpha: 1)
            folderTitle.shadowOpacity = 0.35
            folderTitle.shadowRadius = 3
            folderTitle.shadowOffset = CGSize(width: 0, height: 1)
            folderContainer.addSublayer(folderTitle)

            selectionLayer.cornerRadius = 14
            selectionLayer.cornerCurve = .continuous
            selectionLayer.backgroundColor = CGColor(gray: 1, alpha: 0.17)
            selectionLayer.isHidden = true

            dragLayer.frame = bounds
            contentLayer.addSublayer(dragLayer)
        }
    }

    var folderTitleRect: CGRect {
        CGRect(x: m.size.width / 2 - 260, y: m.folderTitleCenterY - 19, width: 520, height: 38)
    }

    func rebuild(metrics: Metrics) {
        cancelDrag()
        m = metrics
        frame = CGRect(origin: .zero, size: metrics.size)
        mainLayers.removeAll()
        folderLayers.removeAll()
        resultLayers.removeAll()
        openFolderKey = nil
        selection = nil
        build()
        reloadFromStore(animated: false)
    }

    // MARK: 条目图层

    private func itemLayer(for key: String, in cache: inout [String: ItemLayer]) -> ItemLayer? {
        if let existing = cache[key] { return existing }
        let item: ItemLayer
        if isFolderKey(key) {
            guard let folder = store.folders[key] else { return nil }
            item = ItemLayer(key: key, title: folder.name, metrics: m)
            item.setFolderIcons(folderIcons(folder))
        } else {
            let name = catalog.apps[key]?.name ?? ((key as NSString).lastPathComponent as NSString).deletingPathExtension
            item = ItemLayer(key: key, title: name, metrics: m)
            item.setIcon(catalog.icon(for: key))
        }
        if jiggling { applyJiggle(to: item) }
        cache[key] = item
        return item
    }

    private func folderIcons(_ folder: FolderData) -> [CGImage?] {
        folder.apps.prefix(9).map { catalog.icon(for: $0) }
    }

    func refreshFolderItem(_ key: String) {
        guard let folder = store.folders[key], let item = mainLayers[key] else { return }
        item.title = folder.name
        item.setFolderIcons(folderIcons(folder))
    }

    func iconLoaded(_ path: String) {
        guard let image = catalog.icon(for: path) else { return }
        mainLayers[path]?.setIcon(image)
        folderLayers[path]?.setIcon(image)
        resultLayers[path]?.setIcon(image)
        if let folderKey = store.folderContaining(path) { refreshFolderItem(folderKey) }
    }

    func reloadFromStore(animated: Bool) {
        let top = Set(store.pages.joined())
        for (key, item) in mainLayers where !top.contains(key) && key != drag?.key {
            item.removeFromSuperlayer()
            mainLayers[key] = nil
        }
        mainGrid.setPages(store.pages, animated: animated)
        for key in top where isFolderKey(key) { refreshFolderItem(key) }

        if let folderKey = openFolderKey {
            if let folder = store.folders[folderKey] {
                let inside = Set(folder.apps)
                for (key, item) in folderLayers where !inside.contains(key) && key != drag?.key {
                    item.removeFromSuperlayer()
                    folderLayers[key] = nil
                }
                folderGrid.setPages(folder.apps.chunked(Metrics.perPage), animated: animated)
            } else {
                closeFolder(animated: false)
            }
        }
        if !query.isEmpty { runSearch() }
        updateSelection()
    }

    /// 已安装应用有变化时调用。
    func catalogChanged() {
        if store.reconcile(catalog: catalog) { store.save() }
        guard drag == nil else { return }
        for (key, item) in mainLayers where !isFolderKey(key) {
            if let name = catalog.apps[key]?.name, item.title != name { item.title = name }
        }
        reloadFromStore(animated: controller.isVisible)
    }

    // MARK: 显示前后的状态复位

    func prepareForShow() {
        cancelDrag()
        endRename(commit: false)
        searchBox?.deactivate(animated: false)
        query = ""
        results = []
        selection = nil
        if openFolderKey != nil { closeFolder(animated: false) }
        setJiggling(false)
        withoutActions {
            mainGrid.removeAllAnimations()
            mainGrid.opacity = 1
            resultGrid.opacity = 0
            selectionLayer.isHidden = true
        }
        reloadFromStore(animated: false)
    }

    var activeGrid: GridLayer {
        if openFolderKey != nil { return folderGrid }
        return query.isEmpty ? mainGrid : resultGrid
    }

    func pointInGrid(_ point: CGPoint, _ grid: GridLayer) -> CGPoint {
        CGPoint(x: point.x - grid.frame.minX, y: point.y - grid.frame.minY)
    }

    // MARK: 启动

    func activate(_ key: String) {
        if isFolderKey(key) {
            openFolder(key)
        } else {
            launch(key)
        }
    }

    func launch(_ path: String) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, error in
            if let error { log("launch failed: \(error.localizedDescription)") }
        }
        controller.hide(restoreFocus: false, reason: "launch")
    }

    // MARK: 文件夹

    /// 文件夹图标底板在主视图坐标里的位置。
    private func folderTileRect(for key: String) -> CGRect? {
        guard let item = mainLayers[key], item.superlayer != nil else { return nil }
        return item.convert(item.tileRect, to: contentLayer)
    }

    /// 文件夹开合的几何关系。面板从图标底板长到面板大小；里面的图标从底板九宫格里各自对应的小图标出发，
    /// 所以动画第一帧和文件夹图标完全重合。第十个起的图标在九宫格里没有位置，从底板中央那一格出来。
    private struct FolderMotion {
        /// 文件夹图标的底板、展开后的面板（主视图坐标）。
        let tile: CGRect
        let panel: CGRect
        /// 九宫格各格在主视图坐标里的位置。
        let slots: [CGRect]
        let iconSide: CGFloat

        var panelTransform: CATransform3D {
            let move = CATransform3DMakeTranslation(tile.midX - panel.midX, tile.midY - panel.midY, 0)
            return CATransform3DScale(move, tile.width / panel.width, tile.height / panel.height, 1)
        }

        /// 展开到 o 时底板所在的位置：0 是图标底板，1 是面板。
        func rect(_ o: CGFloat) -> CGRect {
            CGRect(x: tile.minX + (panel.minX - tile.minX) * o, y: tile.minY + (panel.minY - tile.minY) * o,
                   width: tile.width + (panel.width - tile.width) * o, height: tile.height + (panel.height - tile.height) * o)
        }

        /// 展开到 o 时面板里图标的变换。position 为它展开后在主视图坐标里的位置。
        /// 位置按它在面板里的相对位置算，所以始终跟着底板一起放大缩小。
        func itemTransform(for item: ItemLayer, position: CGPoint, openness o: CGFloat) -> CATransform3D {
            let rect = rect(o)
            let offset = item.iconOffset
            let u = (position.x + offset.x - panel.minX) / panel.width
            let v = (position.y + offset.y - panel.minY) / panel.height
            let scale = rect.height / panel.height
            let dx = rect.minX + u * rect.width - position.x - scale * offset.x
            let dy = rect.minY + v * rect.height - position.y - scale * offset.y
            return CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1)
        }

        /// 展开到 o 时九宫格小图标（原本在 slot 处）的变换：保持九宫格的排法，跟着底板一起放大。
        func previewTransform(slot: CGRect, openness o: CGFloat) -> CATransform3D {
            let rect = rect(o)
            let u = (slot.midX - tile.minX) / tile.width
            let v = (slot.midY - tile.minY) / tile.height
            let scale = rect.height / tile.height
            let dx = rect.minX + u * rect.width - slot.midX
            let dy = rect.minY + v * rect.height - slot.midY
            return CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1)
        }
    }

    private func folderMotion(for key: String) -> FolderMotion {
        let panel = m.folderPanel
        var tile = panel.insetBy(dx: panel.width * 0.38, dy: panel.height * 0.38)
        var slots: [CGRect] = []
        if let item = mainLayers[key], item.superlayer != nil {
            tile = item.convert(item.tileRect, to: contentLayer)
            slots = (0..<9).compactMap { item.miniRect($0) }.map { item.convert($0, to: contentLayer) }
        }
        return FolderMotion(tile: tile, panel: panel, slots: slots, iconSide: m.iconSize)
    }

    /// 让图标按弹簧的节奏从展开程度 from 走到 to。位置和大小逐帧算好，和底板用的是同一条弹簧曲线。
    private func animateFolderItem(_ item: CALayer, from: CGFloat, to: CGFloat,
                                   spring: (stiffness: CGFloat, damping: CGFloat), transform: (CGFloat) -> CATransform3D) {
        let probe = CASpringAnimation()
        probe.mass = 1
        probe.stiffness = spring.stiffness
        probe.damping = spring.damping
        let duration = probe.settlingDuration
        let w0 = Double(spring.stiffness).squareRoot()
        let zeta = min(0.999, Double(spring.damping) / (2 * w0))
        let wd = w0 * (1 - zeta * zeta).squareRoot()
        let count = max(2, Int(duration * 120))
        let values: [NSValue] = (0...count).map { i in
            let t = duration * Double(i) / Double(count)
            let s = i == count ? 1 : 1 - exp(-zeta * w0 * t) * (cos(wd * t) + zeta * w0 / wd * sin(wd * t))
            return NSValue(caTransform3D: transform(from + (to - from) * CGFloat(s)))
        }
        let anim = CAKeyframeAnimation(keyPath: "transform")
        anim.values = values
        anim.duration = duration
        anim.calculationMode = .linear
        anim.fillMode = .backwards
        withoutActions { item.transform = transform(to) }
        item.add(anim, forKey: "transform")
    }

    /// 九宫格小图标的替身，放在开合用的底板上。开合时它们保持九宫格的排法跟着底板放大或缩小，
    /// 同时和面板里真正的图标交接：两边都只是放大缩小，没有图标各自换位。
    private func makeFolderPreview(for key: String, motion: FolderMotion) -> [(layer: CALayer, slot: CGRect)] {
        var result: [(layer: CALayer, slot: CGRect)] = []
        withoutActions {
            folderPreview.sublayers?.forEach { $0.removeFromSuperlayer() }
            guard let item = mainLayers[key] else { return }
            for (i, slot) in motion.slots.enumerated() {
                guard let image = item.miniContents(i) else { continue }
                let layer = CALayer()
                layer.bounds = CGRect(origin: .zero, size: slot.size)
                layer.position = slot.center
                layer.contents = image
                layer.contentsGravity = .resizeAspect
                layer.minificationFilter = .trilinear
                folderPreview.addSublayer(layer)
                result.append((layer, slot))
            }
        }
        return result
    }

    /// 文件夹当前展开到什么程度（收起时从这里往回走）。
    private func folderOpenness(_ motion: FolderMotion) -> CGFloat {
        let width = (folderMorph.presentation() ?? folderMorph).bounds.width
        let span = motion.panel.width - motion.tile.width
        return span > 1 ? max(0, min(1.1, (width - motion.tile.width) / span)) : 1
    }

    /// 文件夹当前页上的图标：在文件夹里的序号，以及在主视图坐标里的位置。
    private func visibleFolderItems() -> [(item: ItemLayer, index: Int, position: CGPoint)] {
        let base = folderGrid.page * Metrics.perPage
        return folderGrid.currentKeys.enumerated().compactMap { i, key in
            guard let item = folderLayers[key], let parent = item.superlayer else { return nil }
            return (item, base + i, parent.convert(item.position, to: contentLayer))
        }
    }

    private func resetFolderLayers(hidden: Bool) {
        withoutActions {
            for layer in [folderContainer, folderPanel, folderMorph, folderTitle] as [CALayer] { layer.removeAllAnimations() }
            folderMorph.frame = m.folderPanel
            folderMorph.cornerRadius = 40
            folderMorph.opacity = 0
            folderPreview.sublayers = nil
            folderGrid.dots?.removeAnimation(forKey: "opacity")
            folderGrid.dots?.opacity = 1
            for item in folderLayers.values {
                item.removeAnimation(forKey: "transform")
                item.removeAnimation(forKey: "opacity")
                item.label.removeAnimation(forKey: "opacity")
                item.transform = CATransform3DIdentity
                item.opacity = 1
                item.label.opacity = 1
            }
            folderContainer.isHidden = hidden
            folderContainer.opacity = 1
            folderPanel.transform = CATransform3DIdentity
            folderPanel.opacity = 1
            folderTitle.opacity = 1
            folderTitle.transform = CATransform3DIdentity
        }
    }

    /// 把文件夹里的图标建好并提交，但先不显示。鼠标在文件夹图标上按下时就做，松手展开时不用再等。
    func prepareFolder(_ key: String) {
        guard openFolderKey == nil || openFolderKey == key, let folder = store.folders[key] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in folderLayers.values { item.removeFromSuperlayer() }
        folderLayers.removeAll()
        folderGrid.setPages(folder.apps.chunked(Metrics.perPage), animated: false)
        folderGrid.setPage(0, animated: false)
        CATransaction.commit()
        CATransaction.flush()
        preparedFolderKey = key
    }

    func openFolder(_ key: String, animated: Bool = true) {
        guard let folder = store.folders[key], openFolderKey == nil else { return }
        if !query.isEmpty { searchBox?.deactivate(animated: false) }
        openFolderKey = key
        selection = nil
        updateSelection()
        // 第一步：文件夹里的图标要先建好、单独提交一次（通常在鼠标按下时已经做完）。
        // 提交几十个图标要十几到几十毫秒。如果和动画放在同一次提交里，动画的开头会被这段时间吃掉，
        // 屏幕上看到的第一帧已经是展开到一半的样子。
        if preparedFolderKey != key { prepareFolder(key) }
        preparedFolderKey = nil
        // 第二步：其余的改动和所有动画一次提交，中间状态不会被画到屏幕上。
        CATransaction.begin()
        defer { CATransaction.commit() }
        // 图标位置要在主网格后退之前取。
        let tile = folderTileRect(for: key)
        let motion = folderMotion(for: key)
        resetFolderLayers(hidden: false)
        withoutActions { folderTitle.string = folder.name }
        if animated {
            let spring = FolderSpring.open
            let identity = NSValue(caTransform3D: CATransform3DIdentity)
            folderPanel.spring("transform", from: NSValue(caTransform3D: motion.panelTransform), to: identity,
                               stiffness: spring.stiffness, damping: spring.damping)
            folderPanel.animate("opacity", from: 0.0, to: 1.0, duration: 0.18, timing: .standard)
            // 文件夹图标自己的底板从第一帧起就开始长大：用一块同样样子的底板顶替它，长到一定大小后交给面板。
            let tileBounds = CGRect(origin: .zero, size: motion.tile.size)
            let panelBounds = CGRect(origin: .zero, size: motion.panel.size)
            folderMorph.spring("bounds", from: NSValue(rect: tileBounds), to: NSValue(rect: panelBounds),
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.spring("position", from: NSValue(point: motion.tile.center), to: NSValue(point: motion.panel.center),
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.spring("cornerRadius", from: motion.tile.width * 0.225, to: 40.0,
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.animate("opacity", from: 1.0, to: 0.0, duration: 0.2, delay: 0.07, timing: .standard)
            // 九宫格小图标保持原来的排法跟着底板放大，所以第一帧和文件夹图标完全重合；
            // 长大到一定程度后淡出，面板里真正的图标同时淡入。名称等展开一些再出现。
            for (layer, slot) in makeFolderPreview(for: key, motion: motion) {
                animateFolderItem(layer, from: 0, to: 1, spring: spring) { motion.previewTransform(slot: slot, openness: $0) }
                layer.animate("opacity", from: 1.0, to: 0.0, duration: 0.08, delay: 0.045, timing: .standard)
            }
            for (item, _, position) in visibleFolderItems() {
                animateFolderItem(item, from: 0, to: 1, spring: spring) {
                    motion.itemTransform(for: item, position: position, openness: $0)
                }
                item.animate("opacity", from: 0.0, to: 1.0, duration: 0.08, delay: 0.035, timing: .standard)
                item.label.animate("opacity", from: 0.0, to: 1.0, duration: 0.2, delay: 0.12)
            }
            // 图标自己的底板和小图标，由长大的底板和飞出去的应用图标顶替。
            mainLayers[key]?.fadeTile(to: 0)
            folderTitle.animate("opacity", from: 0.0, to: 1.0, duration: 0.24, delay: 0.14)
            folderTitle.spring("transform.scale", from: 0.9, to: 1.0, stiffness: spring.stiffness, damping: spring.damping)
            folderGrid.dots?.animate("opacity", from: 0.0, to: 1.0, duration: 0.2, delay: 0.2)
            // 主网格略微后退并淡出。起步放缓，让文件夹图标的底板多留一会儿，和长大的面板交接。
            mainGrid.animate("opacity", to: 0.0, duration: 0.22, timing: .standard)
            mainGrid.spring("transform.scale", to: 0.94, stiffness: spring.stiffness, damping: spring.damping)
        } else {
            withoutActions {
                mainGrid.removeAnimation(forKey: "transform.scale")
                mainGrid.setValue(0.94, forKeyPath: "transform.scale")
                mainGrid.opacity = 0
            }
        }
        controller.setFolderGlass(open: true, tile: tile, animated: animated)
        controller.setSearchBoxHidden(true, animated: animated)
    }

    func closeFolder(animated: Bool) {
        guard let key = openFolderKey else { return }
        // 和展开一样，所有改动一次提交。
        CATransaction.begin()
        defer { CATransaction.commit() }
        endRename(commit: true)
        openFolderKey = nil
        selection = nil
        updateSelection()
        let spring = FolderSpring.close
        if animated {
            // 先让主网格回到原大小（模型值立即生效），这样取到的图标位置是它最终所在的位置。
            mainGrid.spring("transform.scale", to: 1.0, stiffness: spring.stiffness, damping: spring.damping)
            let tile = folderTileRect(for: key)
            let motion = folderMotion(for: key)
            controller.setFolderGlass(open: false, tile: tile, animated: true)
            let openness = folderOpenness(motion)
            folderPanel.spring("transform", to: NSValue(caTransform3D: motion.panelTransform),
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.spring("bounds", to: NSValue(rect: CGRect(origin: .zero, size: motion.tile.size)),
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.spring("position", to: NSValue(point: motion.tile.center),
                               stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.spring("cornerRadius", to: motion.tile.width * 0.225, stiffness: spring.stiffness, damping: spring.damping)
            folderMorph.animate("opacity", to: 1.0, duration: 0.1, timing: .standard)
            // 缩到一半左右时，面板里的图标淡出，九宫格小图标淡入，然后一起缩回图标处。
            for (layer, slot) in makeFolderPreview(for: key, motion: motion) {
                animateFolderItem(layer, from: openness, to: 0, spring: spring) { motion.previewTransform(slot: slot, openness: $0) }
                layer.animate("opacity", from: 0.0, to: 1.0, duration: 0.1, delay: 0.07, timing: .standard)
            }
            for (item, _, position) in visibleFolderItems() {
                animateFolderItem(item, from: openness, to: 0, spring: spring) {
                    motion.itemTransform(for: item, position: position, openness: $0)
                }
                item.label.animate("opacity", to: 0.0, duration: 0.1, timing: .standard)
                item.animate("opacity", to: 0.0, duration: 0.1, delay: 0.08, timing: .standard)
            }
            folderTitle.animate("opacity", to: 0.0, duration: 0.12, timing: .standard)
            folderGrid.dots?.animate("opacity", to: 0.0, duration: 0.1, timing: .standard)
            // 图标和底板缩回原位后淡出，文件夹图标自己的底板和小图标同时淡入，两边交接。
            mainLayers[key]?.fadeTile(from: 0, to: 1, duration: 0.12, delay: 0.22)
            folderContainer.animate("opacity", to: 0.0, duration: 0.12, delay: 0.22, timing: .standard) { [weak self] in
                guard let self, self.openFolderKey == nil else { return }
                self.resetFolderLayers(hidden: true)
            }
            mainGrid.animate("opacity", to: 1.0, duration: 0.24, delay: 0.05)
        } else {
            controller.setFolderGlass(open: false, tile: nil, animated: false)
            resetFolderLayers(hidden: true)
            mainLayers[key]?.fadeTile(to: 1)
            withoutActions {
                mainGrid.removeAnimation(forKey: "transform.scale")
                mainGrid.setValue(1.0, forKeyPath: "transform.scale")
                mainGrid.opacity = query.isEmpty ? 1 : 0
            }
        }
        controller.setSearchBoxHidden(false, animated: animated)
    }

    // MARK: 文件夹改名

    func beginRename() {
        guard let key = openFolderKey, let folder = store.folders[key], renameField == nil, let host = superview else { return }
        let field = NSTextField(string: folder.name)
        field.font = .systemFont(ofSize: 28, weight: .regular)
        field.alignment = .center
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor(white: 1, alpha: 0.14)
        field.focusRingType = .none
        field.appearance = NSAppearance(named: .darkAqua)
        field.wantsLayer = true
        field.layer?.cornerRadius = 8
        field.delegate = self
        // RootView 用左上角原点，窗口内容视图用左下角原点。
        let rect = folderTitleRect
        field.frame = CGRect(x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        host.addSubview(field)
        renameField = field
        withoutActions { folderTitle.isHidden = true }
        window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = .white
    }

    func endRename(commit: Bool) {
        guard let field = renameField else { return }
        renameField = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.delegate = nil
        field.removeFromSuperview()
        withoutActions { folderTitle.isHidden = false }
        if commit, !name.isEmpty, let key = openFolderKey, store.folders[key]?.name != name {
            store.folders[key]?.name = name
            withoutActions { folderTitle.string = name }
            refreshFolderItem(key)
            store.save()
        }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === renameField else { return }
        endRename(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === renameField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endRename(commit: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endRename(commit: true)
            return true
        }
        return false
    }

    // MARK: 搜索

    func setQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed != query else { return }
        let wasEmpty = query.isEmpty
        query = trimmed
        if query.isEmpty {
            results = []
            selection = nil
            updateSelection()
            resultGrid.animate("opacity", to: 0.0, duration: 0.15)
            if openFolderKey == nil { mainGrid.animate("opacity", to: 1.0, duration: 0.2) }
            return
        }
        if openFolderKey != nil { closeFolder(animated: false) }
        runSearch()
        if wasEmpty {
            mainGrid.animate("opacity", to: 0.0, duration: 0.15)
            resultGrid.animate("opacity", to: 1.0, duration: 0.2)
        }
    }

    private func runSearch() {
        let needle = query.lowercased()
        var scored: [(score: Int, name: String, path: String)] = []
        for app in catalog.apps.values {
            var best = Int.max
            let keys = app.searchKeys
            for (i, key) in keys.enumerated() {
                let isName = i == 0
                let isInitials = keys.count >= 3 && i == keys.count - 1
                if key.hasPrefix(needle) {
                    best = min(best, isName ? 0 : 1)
                } else if !isInitials, key.contains(" " + needle) {
                    best = min(best, isName ? 2 : 3)
                } else if !isInitials, key.contains(needle) {
                    best = min(best, isName ? 4 : 5)
                }
            }
            if best < Int.max { scored.append((best, app.name, app.path)) }
        }
        scored.sort {
            $0.score != $1.score ? $0.score < $1.score : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        results = scored.prefix(Metrics.perPage).map { $0.path }
        let wanted = Set(results)
        for (key, item) in resultLayers where !wanted.contains(key) {
            item.removeFromSuperlayer()
            resultLayers[key] = nil
        }
        resultGrid.setPages([results], animated: false)
        selection = results.isEmpty ? nil : 0
        updateSelection()
    }

    /// 搜索框里的编辑命令（方向键、回车、Esc）。
    func handleSearchCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            handleEscape()
        case #selector(NSResponder.insertNewline(_:)):
            activateSelection()
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(dx: 0, dy: -1)
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(dx: 0, dy: 1)
        case #selector(NSResponder.moveLeft(_:)):
            guard !query.isEmpty else { return false }
            moveSelection(dx: -1, dy: 0)
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.insertTab(_:)):
            guard !query.isEmpty else { return false }
            moveSelection(dx: 1, dy: 0)
        case #selector(NSResponder.insertBacktab(_:)):
            moveSelection(dx: -1, dy: 0)
        default:
            return false
        }
        return true
    }

    // MARK: 键盘

    func updateSelection() {
        let grid = activeGrid
        withoutActions {
            guard let index = selection, index < grid.currentKeys.count else {
                selectionLayer.isHidden = true
                return
            }
            if selectionLayer.superlayer !== grid.scroller {
                selectionLayer.removeFromSuperlayer()
                grid.scroller.insertSublayer(selectionLayer, at: 0)
            }
            selectionLayer.bounds = CGRect(x: 0, y: 0, width: m.iconSize + 26, height: m.itemHeight + 14)
            selectionLayer.position = grid.center(page: grid.page, index: index)
            selectionLayer.isHidden = false
        }
    }

    func moveSelection(dx: Int, dy: Int) {
        let grid = activeGrid
        let count = grid.currentKeys.count
        guard count > 0 || grid.pageCount > 1 else { return }
        guard let current = selection, current < count else {
            selection = count > 0 ? 0 : nil
            updateSelection()
            return
        }
        var next = current + dx + dy * Metrics.columns
        if dy != 0 {
            if next < 0 || next >= count { next = current }
        } else if next < 0 {
            if grid.page > 0 {
                grid.setPage(grid.page - 1, animated: true)
                next = max(0, grid.currentKeys.count - 1)
            } else {
                next = 0
            }
        } else if next >= count {
            if grid.page < grid.pageCount - 1 {
                grid.setPage(grid.page + 1, animated: true)
                next = 0
            } else {
                next = count - 1
            }
        }
        selection = next
        updateSelection()
    }

    func activateSelection() {
        let keys = activeGrid.currentKeys
        guard let index = selection, index < keys.count else { return }
        activate(keys[index])
    }

    func flipPage(_ delta: Int) {
        let grid = activeGrid
        guard grid !== resultGrid else { return }
        selection = nil
        updateSelection()
        grid.setPage(grid.page + delta, animated: true)
    }

    func handleEscape() {
        if drag != nil {
            cancelDrag()
        } else if renameField != nil {
            endRename(commit: false)
        } else if let box = searchBox, box.isActive || !query.isEmpty {
            box.deactivate()
            setQuery("")
            window?.makeFirstResponder(self)
        } else if openFolderKey != nil {
            closeFolder(animated: true)
        } else if jiggling {
            setJiggling(false)
        } else {
            controller.hide(reason: "esc")
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        switch event.keyCode {
        case 53:
            handleEscape()
        case 123:
            if command { flipPage(-1) } else { moveSelection(dx: -1, dy: 0) }
        case 124:
            if command { flipPage(1) } else { moveSelection(dx: 1, dy: 0) }
        case 125:
            moveSelection(dx: 0, dy: 1)
        case 126:
            moveSelection(dx: 0, dy: -1)
        case 36, 76:
            activateSelection()
        case 48:
            moveSelection(dx: flags.contains(.shift) ? -1 : 1, dy: 0)
        default:
            guard !command, !flags.contains(.control), drag == nil, renameField == nil,
                  let scalar = event.characters?.unicodeScalars.first,
                  scalar.value >= 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else { return }
            beginSearch(with: event)
        }
    }

    private func beginSearch(with event: NSEvent) {
        guard let box = searchBox else { return }
        if openFolderKey != nil { closeFolder(animated: false) }
        setJiggling(false)
        box.activate()
        box.field.currentEditor()?.keyDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let option = event.modifierFlags.contains(.option)
        if option, !jiggling, query.isEmpty {
            jiggleByOption = true
            setJiggling(true)
        } else if !option, jiggling, jiggleByOption, drag == nil {
            setJiggling(false)
        }
    }

    // MARK: 抖动（编辑）模式

    func applyJiggle(to item: ItemLayer) {
        item.setJiggling(jiggling)
        let deletable = jiggling && !isFolderKey(item.key) && (catalog.apps[item.key]?.isAppStore ?? false)
        item.setDeleteBadge(deletable)
    }

    func setJiggling(_ on: Bool) {
        guard on != jiggling else { return }
        jiggling = on
        if !on { jiggleByOption = false }
        for item in mainLayers.values where item.key != drag?.key { applyJiggle(to: item) }
        for item in folderLayers.values where item.key != drag?.key { applyJiggle(to: item) }
    }

    // MARK: 自测辅助

    func debugState() -> String {
        "page=\(mainGrid.page)/\(mainGrid.pageCount) folder=\(openFolderKey.flatMap { store.folders[$0]?.name } ?? "-") query=\"\(query)\" results=\(results.count) selection=\(selection.map(String.init) ?? "-") jiggling=\(jiggling) responder=\(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-")"
    }

    /// 由外部命令触发的按键与操作，便于不动手验证各功能。
    func debugKey(_ name: String) {
        switch name {
        case "left": moveSelection(dx: -1, dy: 0)
        case "right": moveSelection(dx: 1, dy: 0)
        case "up": moveSelection(dx: 0, dy: -1)
        case "down": moveSelection(dx: 0, dy: 1)
        case "next": flipPage(1)
        case "prev": flipPage(-1)
        case "esc": handleEscape()
        case "jiggle": setJiggling(!jiggling)
        case "folder":
            if let key = store.pages.joined().first(where: isFolderKey) { openFolder(key) }
        case "rename": beginRename()
        default:
            if name.hasPrefix("type=") {
                searchBox?.activate()
                searchBox?.field.stringValue = String(name.dropFirst(5))
                searchBox?.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            }
        }
    }
}
