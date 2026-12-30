import AppKit

/// 文字胶囊分段控件：替代系统 `NSSegmentedControl`，作为卡片里的主题切换与排序切换。
/// 规范：`docs/DESIGN.md` §3.2、§3.3（文字胶囊）。
/// - 容器：`surfaceInset` 底、圆角 8、高 24、内边距 2，无描边、无阴影；
/// - 选项：文字 11pt Medium，高 20、圆角 6、左右内边距 8；
/// - 选中：`brandSoft` 底 + `brand` 文字（浅 4.73:1 / 深 6.38:1）；
/// - 未选：`textSecondary`；悬停文字转 `textPrimary`（160ms）；
/// - 禁用：整组透明度 0.45，不响应点击与悬停。
final class PillSegmentedControl: NSView {

    private(set) var selectedIndex: Int
    private var buttons: [PillOptionButton] = []
    private let onSelect: (Int) -> Void

    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            buttons.forEach { $0.isEnabled = isEnabled }
            alphaValue = isEnabled ? 1 : 0.45
        }
    }

    init(titles: [String], selected: Int, accessibilityLabel: String, onSelect: @escaping (Int) -> Void) {
        self.selectedIndex = min(max(selected, 0), max(titles.count - 1, 0))
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(accessibilityLabel)

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])

        for (index, title) in titles.enumerated() {
            let button = PillOptionButton(index: index, title: title)
            button.target = self
            button.action = #selector(optionTapped(_:))
            button.isSelectedPill = index == selectedIndex
            button.translatesAutoresizingMaskIntoConstraints = false
            let textWidth = ceil((title as NSString).size(withAttributes: [.font: PillOptionButton.selectedFont]).width)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: textWidth + 16),
                button.heightAnchor.constraint(equalToConstant: 20),
            ])
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.chipRadius
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: effectiveAppearance)
    }

    /// 主题切换后刷新整组选项配色。
    func refreshTheme() {
        buttons.forEach { $0.refreshTheme() }
    }

    /// 外部同步选中项（不触发回调）。
    func select(_ index: Int) {
        guard index >= 0, index < buttons.count, index != selectedIndex else { return }
        selectedIndex = index
        for (i, button) in buttons.enumerated() {
            button.isSelectedPill = i == index
        }
    }

    @objc private func optionTapped(_ sender: NSButton) {
        let index = sender.tag
        guard index != selectedIndex else { return }
        select(index)
        onSelect(index)
    }
}

/// 胶囊里的单个选项按钮：沿用 `PressFeedbackButton` 的按压反馈，自己做选中/悬停配色。
private final class PillOptionButton: PressFeedbackButton {
    /// 未选 Regular、选中 Medium：选中项只靠品牌柔底+品牌字+半个字重强调，不再整组 Medium。
    static let font = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let selectedFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    private let index: Int
    private let titleText: String
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    var isSelectedPill = false {
        didSet {
            guard isSelectedPill != oldValue else { return }
            refreshAppearance()
        }
    }

    init(index: Int, title: String) {
        self.index = index
        self.titleText = title
        super.init(frame: .zero)
        tag = index
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        refreshAppearance()
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 6
        let fill: NSColor
        if isSelectedPill {
            fill = DocketTheme.usesGlassSelection ? DocketTheme.glassSelectionFill : DocketTheme.brandSoft
        } else if hovering && isEnabled && DocketTheme.usesGlassSelection {
            fill = DocketTheme.glassSelectionHoverFill
        } else {
            fill = .clear
        }
        layer?.backgroundColor = DocketTheme.cg(fill, appearance: effectiveAppearance)
    }

    /// 主题切换后刷新选中态配色（玻璃与深色共用 darkAqua，不会自动触发外观回调）。
    func refreshTheme() {
        refreshAppearance()
    }

    private func refreshAppearance() {
        let color: NSColor
        if isSelectedPill {
            color = DocketTheme.usesGlassSelection ? DocketTheme.glassSelectionText : DocketTheme.brandOnSoft
        } else if hovering && isEnabled {
            color = DocketTheme.textPrimary
        } else {
            color = DocketTheme.textSecondary
        }
        attributedTitle = NSAttributedString(
            string: titleText,
            attributes: [
                .font: isSelectedPill ? Self.selectedFont : Self.font,
                .foregroundColor: color,
            ]
        )
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hovering = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        refreshAppearance()
    }
}