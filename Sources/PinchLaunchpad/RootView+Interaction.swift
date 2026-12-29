import AppKit
import QuartzCore

/// 一次拖拽的状态。被拖的条目在网格里仍占一格（占位），图层挂在最上层跟随光标。
final class DragState {
    let key: String
    let layer: ItemLayer
    var grid: GridLayer
    var fromFolder: String?
    let grabOffset: CGPoint
    var lastIconCenter: CGPoint = .zero
    /// 最近一次移动的速度（点/秒）和时间，用来区分“路过”和“停下”。
    var velocity: CGVector = .zero
    var lastMoveTime: TimeInterval = 0

    var dropTarget: String?
    var pendingTarget: String?
    var targetTimer: DispatchWorkItem?
    var pendingSlot: Int?
    var slotOrigin: CGPoint = .zero
    var hoverTimer: DispatchWorkItem?
    var nudgedKey: String?
    var slotTimer: DispatchWorkItem?
    var edgeDirection = 0
    var edgeTimer: DispatchWorkItem?
    var exitTimer: DispatchWorkItem?

    init(key: String, layer: ItemLayer, grid: GridLayer, fromFolder: String?, grabOffset: CGPoint) {
        self.key = key
        self.layer = layer
        self.grid = grid
        self.fromFolder = fromFolder
        self.grabOffset = grabOffset
    }

    func cancelTimers() {
        targetTimer?.cancel()
        slotTimer?.cancel()
        edgeTimer?.cancel()
        exitTimer?.cancel()
        hoverTimer?.cancel()
        hoverTimer = nil
        targetTimer = nil
        slotTimer = nil
        edgeTimer = nil
        exitTimer = nil
        pendingTarget = nil
        pendingSlot = nil
        edgeDirection = 0
    }
}

extension RootView {
    private func schedule(_ delay: TimeInterval, _ body: @escaping () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: body)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return item
    }

    private func rubberBand(_ x: CGFloat, in grid: GridLayer) -> CGFloat {
        if x < 0 { return x * 0.35 }
        if x > grid.maxOffset { return grid.maxOffset + (x - grid.maxOffset) * 0.35 }
        return x
    }

    // MARK: 鼠标

    /// 在空白处点右键：弹出选项菜单（目前只有“隐藏程序坞”）。
    override func rightMouseDown(with event: NSEvent) {
        guard drag == nil, renameField == nil, openFolderKey == nil, !jiggling else { return }
        let p = convert(event.locationInWindow, from: nil)
        let grid = activeGrid
        guard grid.key(at: pointInGrid(p, grid)) == nil else { return }
        let menu = NSMenu()
        let item = NSMenuItem(title: L.hideDock, action: #selector(toggleHideDock), keyEquivalent: "")
        item.target = self
        item.state = controller.hidesDock ? .on : .off
        menu.addItem(item)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func toggleHideDock() {
        controller.hidesDock.toggle()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        downReceived = true
        downPoint = p
        downKey = nil
        downGrid = nil
        downConsumed = false
        backgroundDragBase = nil
        backgroundDragGrid = nil
        if renameField != nil {
            endRename(commit: true)
            downConsumed = true
            return
        }
        if let box = searchBox, box.isActive, query.isEmpty {
            box.deactivate()
            window?.makeFirstResponder(self)
        }
        let grid = activeGrid
        if openFolderKey != nil, !m.folderPanel.contains(p) { return }
        let local = pointInGrid(p, grid)

        if jiggling, let path = deleteBadgeHit(at: local, in: grid) {
            downConsumed = true
            confirmDelete(path)
            return
        }
        if let index = grid.dots?.index(at: local) {
            downConsumed = true
            selection = nil
            updateSelection()
            grid.setPage(index, animated: true)
            return
        }
        guard let key = grid.key(at: local) else { return }
        downKey = key
        downGrid = grid
        grid.itemLayer(key)?.setPressed(true)
        // 上一个文件夹还在收起的过程中就不提前准备，免得把正在缩回去的图标换掉。
        if grid === mainGrid, openFolderKey == nil, folderContainer.isHidden, store.folders[key] != nil { prepareFolder(key) }
        if grid !== resultGrid {
            longPress?.cancel()
            longPress = schedule(0.55) { [weak self] in
                guard let self, self.downKey == key, self.drag == nil else { return }
                self.setJiggling(true)
                self.beginDrag(key: key, grid: grid, at: self.downPoint)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if drag != nil {
            dragMoved(to: p)
            return
        }
        guard !downConsumed else { return }
        let dx = p.x - downPoint.x
        let distance = hypot(dx, p.y - downPoint.y)
        if let key = downKey, let grid = downGrid {
            if distance > 5, grid !== resultGrid {
                longPress?.cancel()
                beginDrag(key: key, grid: grid, at: downPoint)
                dragMoved(to: p)
            }
            return
        }
        // 在空白处按住横向拖动：跟手翻页。
        let grid = activeGrid
        guard grid !== resultGrid else { return }
        if openFolderKey != nil, !m.folderPanel.contains(downPoint) { return }
        if backgroundDragBase == nil, abs(dx) > 5 {
            backgroundDragBase = grid.presentationOffset
            backgroundDragGrid = grid
            grid.setOffset(grid.presentationOffset)
        }
        if let base = backgroundDragBase {
            grid.setOffset(rubberBand(base - dx, in: grid))
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        longPress?.cancel()
        longPress = nil
        // 只认按下也落在本视图上的点击：按下落在搜索框等其他视图上时，抬起不算“点了空白处”。
        let pressedHere = downReceived
        downReceived = false
        if drag != nil {
            downKey = nil
            endDrag()
            return
        }
        if downConsumed {
            downConsumed = false
            return
        }
        if let key = downKey, let grid = downGrid {
            downKey = nil
            grid.itemLayer(key)?.setPressed(false)
            activate(key)
            return
        }
        if let base = backgroundDragBase, let grid = backgroundDragGrid {
            backgroundDragBase = nil
            let moved = downPoint.x - p.x
            var target = Int((base / grid.pageWidth).rounded())
            if moved > grid.pageWidth * 0.12 { target += 1 } else if moved < -grid.pageWidth * 0.12 { target -= 1 }
            selection = nil
            updateSelection()
            grid.setPage(target, animated: true)
            return
        }
        // 空白处单击
        if openFolderKey != nil {
            if folderTitleRect.insetBy(dx: 0, dy: -4).contains(p) {
                beginRename()
            } else if !m.folderPanel.contains(p) {
                closeFolder(animated: true)
            }
            return
        }
        if jiggling {
            setJiggling(false)
            return
        }
        guard pressedHere else {
            GestureLog.add("mouseUp without mouseDown on grid, ignored")
            return
        }
        if let box = searchBox, box.frame.insetBy(dx: -6, dy: -6).contains(superview?.convert(p, from: self) ?? .zero) { return }
        controller.hide(reason: "blank click")
    }

    private func deleteBadgeHit(at local: CGPoint, in grid: GridLayer) -> String? {
        for key in grid.currentKeys where !isFolderKey(key) {
            guard let item = grid.itemLayer(key), let rect = item.badgeHitRect else { continue }
            let inItem = item.convert(local, from: grid)
            if rect.contains(inItem) { return key }
        }
        return nil
    }

    // MARK: 滚动翻页

    override func scrollWheel(with event: NSEvent) {
        guard drag == nil, renameField == nil else { return }
        if !event.momentumPhase.isEmpty { return }
        let grid = activeGrid
        guard grid !== resultGrid else { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy

        if event.phase.isEmpty {
            // 普通滚轮：每拨动一下翻一页。
            wheelAccum += delta
            let now = event.timestamp
            if abs(wheelAccum) >= (event.hasPreciseScrollingDeltas ? 30 : 1), now - lastWheelFlip > 0.3 {
                lastWheelFlip = now
                flipPage(wheelAccum < 0 ? 1 : -1)
                wheelAccum = 0
            }
            return
        }
        if event.phase.contains(.began) {
            scrollGrid = grid
            scrollBase = grid.presentationOffset
            scrollAccum = 0
            scrollLast = 0
            grid.setOffset(scrollBase)
            selection = nil
            updateSelection()
        }
        guard let tracked = scrollGrid, tracked === grid else { return }
        if event.phase.contains(.began) || event.phase.contains(.changed) {
            scrollAccum += delta
            if delta != 0 { scrollLast = delta }
            grid.setOffset(rubberBand(scrollBase - scrollAccum, in: grid))
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            scrollGrid = nil
            let basePage = Int((scrollBase / grid.pageWidth).rounded())
            let moved = -scrollAccum
            var target = basePage
            if abs(moved) > grid.pageWidth * 0.16 {
                target += moved > 0 ? 1 : -1
            } else if abs(scrollLast) > 5, abs(moved) > 12 {
                target += scrollLast < 0 ? 1 : -1
            }
            grid.setPage(target, animated: true)
        }
    }

    // MARK: 拖拽

    func beginDrag(key: String, grid: GridLayer, at point: CGPoint) {
        guard drag == nil, let item = grid.itemLayer(key) else { return }
        selection = nil
        updateSelection()
        let pos = grid.scroller.convert(item.position, to: dragLayer)
        withoutActions {
            item.removeFromSuperlayer()
            dragLayer.addSublayer(item)
            item.position = pos
        }
        item.setPressed(false)
        item.setJiggling(false)
        item.setDeleteBadge(false)
        item.spring("transform.scale", to: 1.14, stiffness: 360, damping: 22)
        grid.hiddenKey = key
        drag = DragState(key: key, layer: item, grid: grid,
                         fromFolder: grid === folderGrid ? openFolderKey : nil,
                         grabOffset: CGPoint(x: pos.x - point.x, y: pos.y - point.y))
    }

    private func dragMoved(to point: CGPoint) {
        guard let d = drag else { return }
        let center = CGPoint(x: point.x + d.grabOffset.x, y: point.y + d.grabOffset.y)
        withoutActions { d.layer.position = center }
        let iconCenter = CGPoint(x: center.x, y: center.y - (m.itemHeight - m.iconSize) / 2)
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - d.lastMoveTime
        if d.lastMoveTime > 0, dt > 0.001, dt < 0.12 {
            let vx = (iconCenter.x - d.lastIconCenter.x) / dt
            let vy = (iconCenter.y - d.lastIconCenter.y) / dt
            d.velocity = CGVector(dx: d.velocity.dx * 0.5 + vx * 0.5, dy: d.velocity.dy * 0.5 + vy * 0.5)
        } else {
            d.velocity = .zero
        }
        d.lastMoveTime = now
        d.lastIconCenter = iconCenter
        evaluateDrag()
    }

    /// 让某个条目顺着被挤的方向偏开一点；key 为 nil 时全部归位。
    private func applyNudge(_ key: String?, _ amount: CGFloat) {
        guard let d = drag else { return }
        if let old = d.nudgedKey, old != key {
            (mainLayers[old] ?? folderLayers[old])?.setNudge(0, animated: true)
            d.nudgedKey = nil
        }
        guard let key, let item = d.grid.itemLayer(key) else { return }
        if abs(amount) < 0.3 {
            if d.nudgedKey == key { item.setNudge(0, animated: true); d.nudgedKey = nil }
            return
        }
        d.nudgedKey = key
        item.setNudge(amount, animated: false)
    }

    private func evaluateDrag() {
        guard let d = drag else { return }
        let c = d.lastIconCenter
        let grid = d.grid
        var nudgeKey: String?
        var nudgeAmount: CGFloat = 0
        defer { applyNudge(nudgeKey, nudgeAmount) }

        // 拖出文件夹面板：稍停后收起文件夹，继续在主界面上拖。
        if grid === folderGrid {
            if !m.folderPanel.insetBy(dx: -10, dy: -10).contains(c) {
                clearTarget()
                clearSlot()
                clearEdge()
                if d.exitTimer == nil {
                    d.exitTimer = schedule(0.3) { [weak self] in self?.moveDragToTopLevel() }
                }
                return
            }
            d.exitTimer?.cancel()
            d.exitTimer = nil
        }

        // 贴近左右边缘：停留后翻页。
        let zone = grid.frame
        let margin: CGFloat = grid === mainGrid ? 56 : 44
        if c.x < zone.minX + margin {
            clearTarget()
            clearSlot()
            armEdge(-1)
            return
        } else if c.x > zone.maxX - margin {
            clearTarget()
            clearSlot()
            armEdge(1)
            return
        }
        clearEdge()

        let local = pointInGrid(c, grid)
        let keys = grid.currentKeys
        let canMerge = grid === mainGrid && !isFolderKey(d.key)
        let iconDrop = (m.itemHeight - m.iconSize) / 2

        // 已经对准的合并目标带一圈余量：手稍微晃动不会丢。
        if canMerge, let held = d.dropTarget ?? d.pendingTarget, let index = keys.firstIndex(of: held) {
            let center = grid.slotCenter(index)
            if abs(local.x - center.x) < m.iconSize * 0.74, abs(local.y - (center.y - iconDrop)) < m.iconSize * 0.74 {
                clearSlot()
                return
            }
        }

        let slot = grid.nearestSlot(to: local)
        if slot.index >= keys.count {
            clearTarget()
            proposeSlot(keys.filter { $0 != d.key }.count, from: local)
            return
        }
        let targetKey = keys[slot.index]
        if targetKey == d.key {
            clearTarget()
            clearSlot()
            return
        }
        let iconCenter = CGPoint(x: slot.center.x, y: slot.center.y - iconDrop)
        let dx = local.x - iconCenter.x
        let dy = local.y - iconCenter.y
        // 图标中心落在目标图标范围内：合并。落在两侧的空隙里：挪位置。
        if canMerge, abs(dx) < m.iconSize * 0.52, abs(dy) < m.iconSize * 0.56 {
            clearSlot()
            proposeTarget(targetKey)
            return
        }
        clearTarget()
        // 挤进目标两侧的空隙时，目标先顺势让开一点，越深让得越多。
        if abs(dy) < m.iconSize * 0.56 {
            let half = m.cellW / 2
            let inner = m.iconSize * 0.52
            var depth = max(0, min(1, (half - abs(dx)) / max(1, half - inner)))
            if !canMerge { depth *= min(1, abs(dx) / inner) }
            nudgeKey = targetKey
            nudgeAmount = (dx < 0 ? 1 : -1) * 13 * depth
        }
        // 朝目标图标靠近的途中不挪位置，否则目标会被提前挤走。
        if canMerge, abs(dy) < m.iconSize * 0.56 {
            let toward = -(d.velocity.dx * (dx < 0 ? -1 : 1))
            if toward > 30 {
                clearSlot()
                rearmHover()
                return
            }
        }
        var index = slot.index
        if let own = keys.firstIndex(of: d.key), own < slot.index { index -= 1 }
        if dx > 0 { index += 1 }
        proposeSlot(index, from: local)
    }

    /// 图标停住后没有新的鼠标事件，过一会儿按停住的位置重新判定一次。
    private func rearmHover() {
        guard let d = drag else { return }
        d.hoverTimer?.cancel()
        d.hoverTimer = schedule(0.14) { [weak self] in
            guard let self, let d = self.drag else { return }
            d.hoverTimer = nil
            d.velocity = .zero
            self.evaluateDrag()
        }
    }

    private func proposeTarget(_ key: String) {
        guard let d = drag, d.dropTarget != key, d.pendingTarget != key else { return }
        clearTarget()
        d.pendingTarget = key
        d.targetTimer = schedule(0.10) { [weak self] in
            guard let self, let d = self.drag, d.pendingTarget == key else { return }
            d.pendingTarget = nil
            d.dropTarget = key
            self.mainGrid.itemLayer(key)?.setDropTarget(true)
        }
    }

    private func clearTarget() {
        guard let d = drag else { return }
        d.targetTimer?.cancel()
        d.targetTimer = nil
        d.pendingTarget = nil
        if let key = d.dropTarget {
            d.dropTarget = nil
            mainGrid.itemLayer(key)?.setDropTarget(false)
        }
    }

    private func proposeSlot(_ index: Int, from point: CGPoint) {
        guard let d = drag else { return }
        if d.pendingSlot == index {
            // 还在快速移动：重新计时，停稳了才挪。
            if hypot(d.velocity.dx, d.velocity.dy) < 260, hypot(point.x - d.slotOrigin.x, point.y - d.slotOrigin.y) < 26 { return }
        }
        clearSlot()
        if let loc = d.grid.location(of: d.key), loc.page == d.grid.page, loc.index == index { return }
        d.pendingSlot = index
        d.slotOrigin = point
        d.slotTimer = schedule(0.24) { [weak self] in
            guard let self, let d = self.drag, d.pendingSlot == index else { return }
            d.pendingSlot = nil
            self.movePlaceholder(toPage: d.grid.page, index: index)
        }
    }

    private func clearSlot() {
        guard let d = drag else { return }
        d.slotTimer?.cancel()
        d.slotTimer = nil
        d.pendingSlot = nil
    }

    private func movePlaceholder(toPage page: Int, index: Int) {
        guard let d = drag else { return }
        var pages = d.grid.pages
        if let loc = d.grid.location(of: d.key) { pages[loc.page].remove(at: loc.index) }
        while pages.count <= page { pages.append([]) }
        pages[page].insert(d.key, at: min(index, pages[page].count))
        applyNudge(nil, 0)
        d.grid.reflowPivot = (page, min(index, pages[page].count - 1))
        d.grid.setPages(LayoutStore.normalized(pages, keepEmpty: true), animated: true)
        d.grid.reflowPivot = nil
    }

    private func armEdge(_ direction: Int) {
        guard let d = drag, d.edgeDirection != direction else { return }
        clearEdge()
        d.edgeDirection = direction
        d.edgeTimer = schedule(0.6) { [weak self] in
            guard let self, let d = self.drag, d.edgeDirection == direction else { return }
            d.edgeDirection = 0
            d.edgeTimer = nil
            self.flipWhileDragging(direction)
            // 仍停在边缘则继续翻。
            d.edgeTimer = self.schedule(0.5) { [weak self] in
                guard let self, let d = self.drag else { return }
                d.edgeTimer = nil
                self.evaluateDrag()
            }
        }
    }

    private func clearEdge() {
        guard let d = drag else { return }
        d.edgeTimer?.cancel()
        d.edgeTimer = nil
        d.edgeDirection = 0
    }

    private func flipWhileDragging(_ direction: Int) {
        guard let d = drag else { return }
        let grid = d.grid
        let target = grid.page + direction
        guard target >= 0 else { return }
        if target >= grid.pageCount {
            // 最后一页还有别的条目时，才允许拖出新的一页。
            guard grid.currentKeys.contains(where: { $0 != d.key }) else { return }
            var pages = grid.pages
            pages.append([])
            grid.setPages(pages, animated: false)
        }
        grid.setPage(target, animated: true)
        let count = grid.pages[target].filter { $0 != d.key }.count
        movePlaceholder(toPage: target, index: count)
    }

    /// 把正在文件夹里拖的条目移到主界面继续拖。
    private func moveDragToTopLevel() {
        guard let d = drag, let folderKey = d.fromFolder else { return }
        d.cancelTimers()
        let remaining = folderGrid.pages.joined().filter { $0 != d.key }
        folderGrid.hiddenKey = nil
        folderLayers[d.key] = nil
        mainLayers[d.key] = d.layer

        var pages = store.pages
        if remaining.isEmpty {
            store.folders[folderKey] = nil
            for i in pages.indices { pages[i].removeAll { $0 == folderKey } }
        } else {
            store.folders[folderKey]?.apps = Array(remaining)
        }
        let page = min(mainGrid.page, pages.count - 1)
        pages[page].append(d.key)
        store.pages = LayoutStore.normalized(pages, keepEmpty: true)

        mainGrid.hiddenKey = d.key
        d.grid = mainGrid
        d.fromFolder = nil
        closeFolder(animated: true)
        reloadFromStore(animated: false)
    }

    private func endDrag() {
        guard let d = drag else { return }
        let target = d.dropTarget ?? d.pendingTarget
        applyNudge(nil, 0)
        if let target { mainGrid.itemLayer(target)?.setDropTarget(false) }
        d.cancelTimers()
        drag = nil
        let grid = d.grid
        grid.hiddenKey = nil

        if let target, grid === mainGrid, !isFolderKey(d.key) {
            // 放到另一个应用或文件夹上：合并。
            var pages = mainGrid.pages
            for i in pages.indices { pages[i].removeAll { $0 == d.key } }
            var destination = target
            var slot = 0
            var ghost: ItemLayer?
            if isFolderKey(target) {
                store.folders[target]?.apps.append(d.key)
                slot = (store.folders[target]?.apps.count ?? 1) - 1
            } else {
                let folderKey = LayoutStore.newFolderKey()
                let name = L.category(catalog.apps[target]?.category)
                    ?? L.category(catalog.apps[d.key]?.category) ?? L.untitledFolder
                store.folders[folderKey] = FolderData(name: name, apps: [target, d.key])
                for i in pages.indices {
                    if let j = pages[i].firstIndex(of: target) { pages[i][j] = folderKey }
                }
                destination = folderKey
                slot = 1
                // 原来的目标图标先留在原地，随后缩进新文件夹的第一格。
                if let old = mainLayers[target], old.superlayer != nil {
                    let pos = mainGrid.scroller.convert(old.position, to: dragLayer)
                    withoutActions {
                        old.removeFromSuperlayer()
                        dragLayer.insertSublayer(old, at: 0)
                        old.position = pos
                    }
                    old.setJiggling(false)
                    old.setDeleteBadge(false)
                    ghost = old
                }
                mainLayers[target] = nil
            }
            commitMainPages(pages)
            mainLayers[d.key] = nil
            reloadFromStore(animated: true)
            absorb(d.layer, ghost: ghost, into: destination, slot: slot)
            store.save()
            return
        }

        if grid === mainGrid {
            commitMainPages(mainGrid.pages)
        } else if let folderKey = d.fromFolder {
            store.folders[folderKey]?.apps = Array(folderGrid.pages.joined())
        }
        // 把图层交还给网格，并从当前位置弹回格子。
        let item = d.layer
        let pos = dragLayer.convert(item.position, to: grid.scroller)
        withoutActions {
            item.removeFromSuperlayer()
            grid.scroller.addSublayer(item)
            item.position = pos
        }
        item.spring("transform.scale", to: 1.0, stiffness: 320, damping: 26)
        reloadFromStore(animated: true)
        if jiggling { applyJiggle(to: item) }
        store.save()
    }

    /// 被拖的图标（以及新建文件夹时原来的目标图标）缩进文件夹底板里对应的小格。
    private func absorb(_ item: ItemLayer, ghost: ItemLayer?, into destination: String, slot: Int) {
        guard let dest = mainGrid.itemLayer(destination) else {
            item.removeFromSuperlayer()
            ghost?.removeFromSuperlayer()
            return
        }
        let duration: CFTimeInterval = 0.38
        let timing = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.14, 1.0)
        let iconOffsetY = -(m.itemHeight - m.iconSize) / 2

        func fly(_ layer: ItemLayer, to slot: Int, delay: CFTimeInterval) {
            guard let rect = dest.miniRect(slot) else { layer.removeFromSuperlayer(); return }
            let center = dest.convert(CGPoint(x: rect.midX, y: rect.midY), to: dragLayer)
            let scale = rect.width / m.iconSize
            let end = CGPoint(x: center.x, y: center.y - iconOffsetY * scale)
            dest.setMiniHidden(slot, true)
            layer.label.animate("opacity", to: 0.0, duration: 0.12)
            func move(_ keyPath: String, _ value: Any, done: (() -> Void)? = nil) {
                let from = (layer.presentation() ?? layer).value(forKeyPath: keyPath)
                let anim = CABasicAnimation(keyPath: keyPath)
                anim.fromValue = from
                anim.toValue = value
                anim.duration = duration
                anim.timingFunction = timing
                anim.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
                anim.fillMode = .backwards
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let done { CATransaction.setCompletionBlock(done) }
                layer.setValue(value, forKeyPath: keyPath)
                layer.add(anim, forKey: keyPath)
                CATransaction.commit()
            }
            move("position", NSValue(point: end))
            move("transform.scale", scale) {
                dest.setMiniHidden(slot, false)
                layer.removeFromSuperlayer()
            }
        }

        if let ghost {
            dest.animateFolderAppear()
            fly(ghost, to: 0, delay: 0)
            fly(item, to: slot, delay: 0.05)
        } else {
            fly(item, to: slot, delay: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.82) { dest.pulseTile() }
        }
    }

    /// 写回主界面布局；去掉空页，并让当前页仍停在原来那一页上。
    private func commitMainPages(_ pages: [[String]]) {
        let current = mainGrid.page
        var target = 0
        for (i, page) in pages.enumerated() where i < current && !page.isEmpty { target += 1 }
        if current < pages.count, pages[current].isEmpty { target = max(0, target - 1) }
        store.pages = LayoutStore.normalized(pages)
        mainGrid.setPages(store.pages, animated: false)
        if target != mainGrid.page { mainGrid.setPage(min(target, store.pages.count - 1), animated: false) }
    }

    /// 放弃拖拽，条目回到开始拖之前所在的位置。
    func cancelDrag() {
        longPress?.cancel()
        longPress = nil
        guard let d = drag else { return }
        applyNudge(nil, 0)
        if let target = d.dropTarget { mainGrid.itemLayer(target)?.setDropTarget(false) }
        d.cancelTimers()
        drag = nil
        d.grid.hiddenKey = nil
        let item = d.layer
        let pos = dragLayer.convert(item.position, to: d.grid.scroller)
        withoutActions {
            item.removeFromSuperlayer()
            d.grid.scroller.addSublayer(item)
            item.position = pos
            item.transform = CATransform3DIdentity
        }
        if d.grid === mainGrid { commitMainPages(mainGrid.pages) }
        reloadFromStore(animated: false)
    }

    // MARK: 删除应用

    private func confirmDelete(_ path: String) {
        guard let app = catalog.apps[path], let window else { return }
        let alert = NSAlert()
        alert.messageText = L.deleteTitle(app.name)
        alert.informativeText = L.deleteInfo
        alert.icon = NSWorkspace.shared.icon(forFile: path)
        alert.addButton(withTitle: L.delete)
        alert.addButton(withTitle: L.cancel)
        alert.window.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        controller.modalDepth += 1
        let response = alert.runModal()
        controller.modalDepth -= 1
        window.makeKeyAndOrderFront(nil)
        guard response == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            catalog.remove(path)
        } catch {
            let failed = NSAlert()
            failed.messageText = L.deleteFailed(app.name)
            failed.informativeText = L.deleteFailedInfo
            failed.addButton(withTitle: L.showInFinder)
            failed.addButton(withTitle: L.cancel)
            failed.window.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
            controller.modalDepth += 1
            let choice = failed.runModal()
            controller.modalDepth -= 1
            if choice == .alertFirstButtonReturn {
                controller.hide(restoreFocus: false, reason: "show in finder")
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } else {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}
