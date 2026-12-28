import AppKit

/// 顶部搜索框。未激活时图标和“搜索”居中；开始输入后靠左并显示光标。
final class SearchBox: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    private let icon = NSImageView()
    private let placeholder = NSTextField(labelWithString: L.search)
    private let clearButton = NSButton()
    private(set) var isActive = false
    private var backdrop: NSView?

    var onChange: ((String) -> Void)?
    /// 返回 true 表示已处理该编辑命令（方向键、回车、Esc 等）。
    var onCommand: ((Selector) -> Bool)?
    var onActivate: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        if #available(macOS 26.0, *) {
            // 系统玻璃材质做底，胶囊形。
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .clear
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = bounds.height / 2
            addSubview(glass)
            backdrop = glass
        } else {
            layer?.cornerRadius = 7
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
            layer?.borderColor = NSColor(white: 1, alpha: 0.24).cgColor
            layer?.borderWidth = 1
        }

        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        icon.contentTintColor = NSColor(white: 1, alpha: 0.75)
        addSubview(icon)

        placeholder.font = .systemFont(ofSize: 13)
        placeholder.textColor = NSColor(white: 1, alpha: 0.7)
        placeholder.sizeToFit()
        addSubview(placeholder)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .white
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)

        clearButton.isBordered = false
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        clearButton.contentTintColor = NSColor(white: 1, alpha: 0.7)
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.isHidden = true
        addSubview(clearButton)

        layoutContents(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func layoutContents(animated: Bool) {
        let h = bounds.height
        let iconSize = CGSize(width: 16, height: 16)
        let gap: CGFloat = 4
        let phSize = placeholder.frame.size
        var iconX: CGFloat = 8
        if !isActive {
            iconX = ((bounds.width - (iconSize.width + gap + phSize.width)) / 2).rounded()
        }
        let iconFrame = CGRect(x: iconX, y: ((h - iconSize.height) / 2).rounded(), width: iconSize.width, height: iconSize.height)
        let phFrame = CGRect(x: iconFrame.maxX + gap, y: ((h - phSize.height) / 2).rounded(), width: phSize.width, height: phSize.height)
        let apply = {
            (animated ? self.icon.animator() : self.icon).frame = iconFrame
            (animated ? self.placeholder.animator() : self.placeholder).frame = phFrame
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                apply()
            }
        } else {
            apply()
        }
        let fieldH = field.intrinsicContentSize.height
        field.frame = CGRect(x: 8 + iconSize.width + gap - 2, y: ((h - fieldH) / 2).rounded(),
                             width: bounds.width - (8 + iconSize.width + gap) - 24, height: fieldH)
        clearButton.frame = CGRect(x: bounds.width - 22, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView {
            glass.cornerRadius = newSize.height / 2
        }
        layoutContents(animated: false)
    }

    var text: String { field.stringValue }

    func activate() {
        guard !isActive else { return }
        isActive = true
        field.isHidden = false
        layoutContents(animated: true)
        window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = .white
        onActivate?()
    }

    /// 清空并回到未激活的外观。
    func deactivate(animated: Bool = true) {
        let hadText = !field.stringValue.isEmpty
        field.stringValue = ""
        placeholder.isHidden = false
        clearButton.isHidden = true
        if isActive {
            isActive = false
            field.isHidden = true
            layoutContents(animated: animated)
        }
        if hadText { onChange?("") }
    }

    @objc private func clearClicked() {
        field.stringValue = ""
        textChanged()
        window?.makeFirstResponder(field)
    }

    private func textChanged() {
        let value = field.stringValue
        placeholder.isHidden = !value.isEmpty
        clearButton.isHidden = value.isEmpty
        onChange?(value)
    }

    /// 点击统一由搜索框自己接：玻璃底板等子视图不参与，免得它们吞掉按下或抬起。
    /// 输入中时，文字区域和清除按钮照常响应。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        if isActive {
            let local = convert(point, from: superview)
            if !clearButton.isHidden, clearButton.frame.insetBy(dx: -4, dy: -4).contains(local) { return clearButton }
            if field.frame.contains(local) { return field.hitTest(local) ?? field }
        }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        activate()
    }

    override func mouseUp(with event: NSEvent) {}

    func controlTextDidChange(_ obj: Notification) {
        textChanged()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        onCommand?(commandSelector) ?? false
    }
}
