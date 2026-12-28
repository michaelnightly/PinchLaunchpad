import AppKit

/// 一块屏幕上启动台的全部版式尺寸。坐标系以左上角为原点、y 向下。
struct Metrics: Equatable {
    static let columns = 7
    static let rows = 5
    static let perPage = columns * rows

    let size: CGSize
    let scale: CGFloat

    let searchRect: CGRect
    let gridRect: CGRect
    let cellW: CGFloat
    let cellH: CGFloat
    let iconSize: CGFloat
    let labelFontSize: CGFloat
    let labelGap: CGFloat
    let labelHeight: CGFloat
    let dotsY: CGFloat

    /// 文件夹展开后的面板区域，以及面板内网格相对面板的偏移。
    let folderPanel: CGRect
    let folderCellOrigin: CGPoint
    let folderTitleCenterY: CGFloat

    var itemWidth: CGFloat { cellW - 6 }
    var itemHeight: CGFloat { iconSize + labelGap + labelHeight }

    /// reserveDock：程序坞留在启动台上面时，版面给它让出位置；程序坞被盖住时用整块屏幕。
    init(screen: NSScreen, reserveDock: Bool) {
        let frame = screen.frame
        let visible = screen.visibleFrame
        self.init(size: frame.size,
                  scale: screen.backingScaleFactor,
                  topSafe: screen.safeAreaInsets.top,
                  leftInset: reserveDock ? max(0, visible.minX - frame.minX) : 0,
                  rightInset: reserveDock ? max(0, frame.maxX - visible.maxX) : 0,
                  bottomInset: reserveDock ? max(0, visible.minY - frame.minY) : 0)
    }

    init(size: CGSize, scale: CGFloat, topSafe: CGFloat, leftInset: CGFloat, rightInset: CGFloat, bottomInset: CGFloat) {
        self.size = size
        self.scale = scale
        let w = size.width
        let h = size.height

        // 搜索框：有刘海时放在刘海下方。
        let searchW: CGFloat = 240
        let searchH: CGFloat = 28
        let searchTop = max(topSafe + 12, (h * 0.032).rounded())
        searchRect = CGRect(x: ((w - searchW) / 2).rounded(), y: searchTop, width: searchW, height: searchH)

        // 页码圆点：紧贴程序坞上方。
        dotsY = h - bottomInset - max(22, (h * 0.026).rounded())

        // 网格区域。
        let usableW = w - leftInset - rightInset
        let side = (usableW * 0.088).rounded()
        let gridTop = searchRect.maxY + (h * 0.034).rounded()
        let gridBottom = dotsY - (h * 0.028).rounded()
        gridRect = CGRect(x: leftInset + side, y: gridTop, width: usableW - side * 2, height: gridBottom - gridTop)
        cellW = gridRect.width / CGFloat(Metrics.columns)
        cellH = gridRect.height / CGFloat(Metrics.rows)

        labelFontSize = h < 800 ? 12 : 13
        labelGap = 5
        labelHeight = labelFontSize + 5
        iconSize = min((cellH - labelGap - labelHeight - 16), cellW * 0.58).rounded(.down)

        let padX: CGFloat = 26
        let padTop: CGFloat = 18
        folderPanel = CGRect(x: gridRect.minX - padX, y: gridRect.minY - padTop,
                             width: gridRect.width + padX * 2, height: (dotsY + 18) - (gridRect.minY - padTop))
        folderCellOrigin = CGPoint(x: padX, y: padTop)
        folderTitleCenterY = searchRect.midY
    }
}
