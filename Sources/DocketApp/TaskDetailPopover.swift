import AppKit
import DocketCore

/// 任务详情浮层控制器（v0.7）：
/// 1) 悬停任务 2 秒 → 鼠标右下只读预览（不可点、不抢焦点，挪开即隐藏）；
/// 2) 右键「查看任务详情…」→ 可编辑详情框，鼠标移出面板 / 点别处 / Esc 自动保存并关闭；最长 2000 字。

// MARK: - 预览面板

private final class DetailPreviewPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DetailPreviewContentView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.chipRadius
        layer?.borderWidth = 1
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceRaised, appearance: effectiveAppearance)
        layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
    }
}

// MARK: - 编辑面板

private final class DetailEditorPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 260),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isFloatingPanel = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private final class EditorCardView: NSView {
    var onMouseExit: (() -> Void)?
    private var tracking: NSTrackingArea?
    private let material = NSVisualEffectView()
    private let tintOverlay = NSView()
    /// macOS 26+ 原生液态玻璃背景；与主卡片同配方。
    private var liquidGlassView: NSView?
    /// 原生玻璃上的高光/亮边层。
    private let glassSheenView = GlassSheenView()
    /// 激活/失焦整窗明暗罩层，与主卡片一致。
    private let glassStateWash = NSView()
    private var keyWindowObservers: [NSObjectProtocol] = []

    /// 玻璃主题：与主卡片一致（macOS 26+ 原生液态玻璃，旧系统回退 hudWindow + 墨青罩层）；浅色/深色用实色抬升面。
    var glassEnabled = false {
        didSet {
            needsDisplay = true
            applyGlassStyle(to: self)
        }
    }

    /// 玻璃主题下给所有内嵌字段容器换上略沉的玻璃字段底色，保证半透明面板上的输入区可读。
    private func applyGlassStyle(to view: NSView) {
        if let field = view as? InsetFieldView { field.glassStyle = glassEnabled }
        view.subviews.forEach { applyGlassStyle(to: $0) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DocketTheme.cardRadius
        // 与主卡片一致的苹果连续圆角（squircle）。
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = DocketTheme.cardRadius
            glass.style = .clear
            glass.tintColor = DocketTheme.nativeGlassTint
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            glass.isHidden = true
            addSubview(glass)
            liquidGlassView = glass
        }

        material.translatesAutoresizingMaskIntoConstraints = false
        material.blendingMode = .behindWindow
        material.material = .hudWindow
        material.state = .active
        addSubview(material)

        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        tintOverlay.wantsLayer = true
        addSubview(tintOverlay)

        glassStateWash.translatesAutoresizingMaskIntoConstraints = false
        glassStateWash.wantsLayer = true
        glassStateWash.isHidden = true
        addSubview(glassStateWash)

        glassSheenView.translatesAutoresizingMaskIntoConstraints = false
        glassSheenView.cornerRadius = DocketTheme.cardRadius
        glassSheenView.isHidden = true
        addSubview(glassSheenView)

        NSLayoutConstraint.activate([
            material.leadingAnchor.constraint(equalTo: leadingAnchor),
            material.trailingAnchor.constraint(equalTo: trailingAnchor),
            material.topAnchor.constraint(equalTo: topAnchor),
            material.bottomAnchor.constraint(equalTo: bottomAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            tintOverlay.topAnchor.constraint(equalTo: topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassStateWash.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassStateWash.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassStateWash.topAnchor.constraint(equalTo: topAnchor),
            glassStateWash.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassSheenView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassSheenView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassSheenView.topAnchor.constraint(equalTo: topAnchor),
            glassSheenView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if let glass = liquidGlassView {
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyWindowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyWindowObservers.removeAll()
        guard let window else { return }
        let nc = NotificationCenter.default
        keyWindowObservers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.refreshGlassStateWash()
        })
        keyWindowObservers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.refreshGlassStateWash()
        })
        refreshGlassStateWash()
    }

    private func refreshGlassStateWash() {
        var isNativeGlass = false
        if #available(macOS 26.0, *), glassEnabled, !DocketTheme.reduceTransparency,
           liquidGlassView is NSGlassEffectView {
            isNativeGlass = true
        }
        let active = window?.isKeyWindow ?? false
        glassStateWash.isHidden = !isNativeGlass || !active
        if isNativeGlass, #available(macOS 26.0, *), let glass = liquidGlassView as? NSGlassEffectView {
            glass.tintColor = active ? DocketTheme.nativeGlassTint : DocketTheme.nativeGlassInactiveTint
        }
        guard isNativeGlass, active else { return }
        glassStateWash.layer?.backgroundColor = DocketTheme.glassActiveWash.cgColor
    }

    deinit {
        keyWindowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.cardRadius
        layer?.borderWidth = 1
        let glass = glassEnabled && !DocketTheme.reduceTransparency
        liquidGlassView?.isHidden = true
        glassSheenView.isHidden = true
        glassStateWash.isHidden = true
        if glass {
            if #available(macOS 26.0, *), let liquid = liquidGlassView as? NSGlassEffectView {
                // 与主卡片一致：macOS 26+ 直接使用原生 Liquid Glass。
                material.isHidden = true
                tintOverlay.isHidden = true
                liquid.isHidden = false
                liquid.cornerRadius = DocketTheme.cardRadius
                liquid.style = .clear
                liquid.tintColor = DocketTheme.nativeGlassTint
                glassSheenView.isHidden = false
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = NSColor.clear.cgColor
                refreshGlassStateWash()
            } else {
                // 旧系统回退：hudWindow 透后方 + 轻墨青罩层（0.30）+ 同款高光描边。
                material.isHidden = false
                tintOverlay.isHidden = false
                tintOverlay.layer?.backgroundColor = DocketTheme.glassCardTint.cgColor
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = DocketTheme.glassCardEdge.cgColor
            }
        } else {
            material.isHidden = true
            tintOverlay.isHidden = true
            layer?.borderWidth = 1
            layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceRaised, appearance: effectiveAppearance)
            layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseExited(with event: NSEvent) {
        onMouseExit?()
    }
}

/// 内嵌输入框容器：统一「surfaceInset 底 + 1px 描边 + fieldRadius 圆角」，随 appearance 自动切换主题。
private final class InsetFieldView: NSView {
    /// 位于玻璃主题编辑面板内（由 EditorCardView 统一下发）。
    var glassStyle = false {
        didSet { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.fieldRadius
        layer?.borderWidth = 1
        if glassStyle {
            layer?.backgroundColor = DocketTheme.glassFieldInset.cgColor
            layer?.borderColor = DocketTheme.glassFieldBorder.cgColor
        } else {
            layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: effectiveAppearance)
            layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
        }
    }
}

/// 系统下拉按钮去掉自带边框/底色，交给外层 InsetFieldView 统一容器；文字与箭头随主题。
private func applyBorderlessPopupStyle(
    _ popup: NSPopUpButton,
    size: NSControl.ControlSize = .regular,
    fontSize: CGFloat = 12
) {
    popup.isBordered = false
    popup.controlSize = size
    popup.font = .systemFont(ofSize: fontSize)
    popup.contentTintColor = DocketTheme.textPrimary
}

// MARK: - 自绘月历

/// 轻量月历选择视图：选中日只用品牌色字 + 细圆环（无系统蓝色填充块），格子与留白更舒展。
/// 日期回调只回传「年月日」，时分由调用方与当前值合并。
private final class CalendarPickerView: NSView {
    static let popoverSize = NSSize(width: 302, height: 336)

    var onSelect: ((Date) -> Void)?

    private let calendar = Calendar.current
    private var displayMonth: Date
    private var selectedDate: Date?

    private let monthLabel = NSTextField(labelWithString: "")
    private let gridView = NSGridView()
    private var dayButtons: [NSButton] = []
    private var dayDates: [Date] = []

    private let columns = 7
    private let rows = 6

    init(selected: Date?) {
        let base = selected ?? Date()
        self.selectedDate = selected
        self.displayMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: base)) ?? base
        super.init(frame: NSRect(origin: .zero, size: Self.popoverSize))
        translatesAutoresizingMaskIntoConstraints = false
        build()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        reload()
    }

    /// 打开弹层前同步选中日，并把展示月份翻到该日所在月。
    func setSelected(_ date: Date?) {
        selectedDate = date
        if let date,
           let month = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) {
            displayMonth = month
        }
        reload()
    }

    private func build() {
        wantsLayer = true

        monthLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        monthLabel.textColor = DocketTheme.textPrimary

        let prev = makeNavButton(symbol: "chevron.left", action: #selector(prevMonth))
        let next = makeNavButton(symbol: "chevron.right", action: #selector(nextMonth))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [monthLabel, spacer, prev, next])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 4

        // 星期 + 日期放进同一个 NSGridView，7 列固定等宽，避免两个独立 stack 错位或被拉伸。
        gridView.columnSpacing = 6
        gridView.rowSpacing = 8
        gridView.xPlacement = .center
        gridView.yPlacement = .center

        var weekdayCells: [NSView] = []
        for symbol in ["日", "一", "二", "三", "四", "五", "六"] {
            let l = NSTextField(labelWithString: symbol)
            l.alignment = .center
            l.font = .systemFont(ofSize: 10.5, weight: .medium)
            l.textColor = DocketTheme.textTertiary
            l.widthAnchor.constraint(equalToConstant: 34).isActive = true
            weekdayCells.append(l)
        }
        gridView.addRow(with: weekdayCells)

        for _ in 0..<rows {
            var cells: [NSView] = []
            for _ in 0..<columns {
                let b = NSButton()
                b.translatesAutoresizingMaskIntoConstraints = false
                b.isBordered = false
                b.focusRingType = .none
                b.alignment = .center
                b.wantsLayer = true
                b.layer?.cornerRadius = 17
                b.widthAnchor.constraint(equalToConstant: 34).isActive = true
                b.heightAnchor.constraint(equalToConstant: 34).isActive = true
                cells.append(b)
                dayButtons.append(b)
            }
            gridView.addRow(with: cells)
        }

        let root = NSStackView(views: [header, gridView])
        root.orientation = .vertical
        root.alignment = .centerX
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.centerXAnchor.constraint(equalTo: centerXAnchor),
            root.centerYAnchor.constraint(equalTo: centerYAnchor),
            header.widthAnchor.constraint(equalTo: gridView.widthAnchor),
            widthAnchor.constraint(equalToConstant: Self.popoverSize.width),
            heightAnchor.constraint(equalToConstant: Self.popoverSize.height),
        ])
    }

    private func makeNavButton(symbol: String, action: Selector) -> NSButton {
        let b = NSButton()
        b.translatesAutoresizingMaskIntoConstraints = false
        b.isBordered = false
        b.focusRingType = .none
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        b.contentTintColor = DocketTheme.textSecondary
        b.target = self
        b.action = action
        b.widthAnchor.constraint(equalToConstant: 26).isActive = true
        b.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return b
    }

    @objc private func prevMonth() {
        displayMonth = calendar.date(byAdding: .month, value: -1, to: displayMonth) ?? displayMonth
        reload()
    }

    @objc private func nextMonth() {
        displayMonth = calendar.date(byAdding: .month, value: 1, to: displayMonth) ?? displayMonth
        reload()
    }

    @objc private func dayTapped(_ sender: NSButton) {
        let i = sender.tag
        guard i >= 0, i < dayDates.count else { return }
        let date = dayDates[i]
        selectedDate = date
        if !calendar.isDate(date, equalTo: displayMonth, toGranularity: .month) {
            displayMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        }
        reload()
        onSelect?(date)
    }

    private func reload() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        monthLabel.stringValue = formatter.string(from: displayMonth)

        guard let firstOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: displayMonth)) else { return }
        let leading = calendar.component(.weekday, from: firstOfMonth) - 1
        guard let gridStart = calendar.date(byAdding: .day, value: -leading, to: firstOfMonth) else { return }

        dayDates.removeAll()
        for i in 0..<(rows * columns) {
            guard let date = calendar.date(byAdding: .day, value: i, to: gridStart) else { continue }
            dayDates.append(date)
            let button = dayButtons[i]
            button.tag = i
            button.target = self
            button.action = #selector(dayTapped(_:))

            let inMonth = calendar.isDate(date, equalTo: displayMonth, toGranularity: .month)
            let selected = selectedDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
            let today = calendar.isDateInToday(date)

            let color: NSColor
            if selected || today {
                color = DocketTheme.brand
            } else if !inMonth {
                color = DocketTheme.textTertiary
            } else {
                color = DocketTheme.textPrimary
            }
            let font = NSFont.systemFont(ofSize: 12.5,
                                         weight: (selected || today) ? .semibold : .regular)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            button.attributedTitle = NSAttributedString(
                string: "\(calendar.component(.day, from: date))",
                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]
            )

            button.layer?.backgroundColor = NSColor.clear.cgColor
            if selected {
                button.layer?.borderWidth = 1.5
                button.layer?.borderColor = DocketTheme.cg(DocketTheme.brand, appearance: effectiveAppearance)
            } else {
                button.layer?.borderWidth = 0
                button.layer?.borderColor = NSColor.clear.cgColor
            }
        }
    }
}

// MARK: - 控制器

/// 详情编辑面板里可编辑的字段新值（note/memo 另走 onSave/onSaveMemo）。
struct TaskEditFields {
    var title: String
    var dueAt: Date?
    var recurrence: RecurrencePreset
    var priority: Int
    var tags: [String]
    var project: String?
}

final class TaskDetailPanelController: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    /// 保存回调：任务 ID + 最新文本（空串表示清空）。人手建单写详细描述；Agent 写单只写本机备忘。
    var onSave: ((String, String) -> Void)?
    var onSaveMemo: ((String, String) -> Void)?
    /// v1.3.x：详情编辑面板全字段保存（标题/时间/循环/优先级/标签/项目）。
    var onSaveFields: ((String, TaskEditFields) -> Void)?
    /// v1.0.3：时间线只读数据源（按 task_id 读取 task_events）。
    var eventProvider: ((String) -> [TaskEvent])?

    private enum EditorMode {
        case note
        case memo
    }

    private let previewPanel = DetailPreviewPanel()
    private let previewText = NSTextField(wrappingLabelWithString: "")
    private let previewHint = NSTextField(labelWithString: "")
    private var previewTaskID: String?
    /// 只读预览显示期间轮询鼠标是否仍在主卡内：西窗是桌面层面板，跨出窗口时 mouseExited 可能丢失。
    private var previewOutsideTimer: Timer?

    private let editorPanel = DetailEditorPanel()
    private let editorCard = EditorCardView()
    private let editorTitle = NSTextField(labelWithString: "任务详情")
    private let editorCount = NSTextField(labelWithString: "")
    private let agentLabel = NSTextField(labelWithString: "Agent 写入（只读）")
    private let agentScroll = NSScrollView()
    private let agentText = NSTextView()
    private let memoLabel = NSTextField(labelWithString: "我的补充（仅本机备忘，不会传给 Agent）")
    private let editorScroll = NSScrollView()
    private let editorText = NSTextView()
    private let editorPlaceholder = NSTextField(labelWithString: "写下这件事的详细说明，例如背景、参与人、要准备的材料…")
    // v1.3.x：详情编辑面板字段区（标题/时间/循环/优先级/标签/项目/负责人）
    private let titleField = NSTextField()
    private let dueDateValueLabel = NSTextField(labelWithString: "")
    private let dueTimeValueLabel = NSTextField(labelWithString: "")
    private let clearDueButton = NSButton()
    private let datePopover = NSPopover()
    private let timePopover = NSPopover()
    private let calendarView = CalendarPickerView(selected: nil)
    private let clockPicker = NSDatePicker()
    private let hourPopup = NSPopUpButton()
    private let minutePopup = NSPopUpButton()
    private let recurrencePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let priorityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let tagsField = NSTextField()
    private let projectField = NSTextField()
    private let assigneeLabel = NSTextField()
    private let assigneeHintLabel = NSTextField(wrappingLabelWithString: "由 Agent 派发 / 认领时自动填写，暂不支持手动修改")
    private var loadedTask: DocketTask?
    private var dueCleared = false
    /// 当前到期时间（nil = 无到期）；日期/时间下拉都合并回这一个值。
    private var dueValue: Date?
    private let editorFooter = NSTextField(labelWithString: "鼠标移开或点击别处自动保存 · Esc 收起")
    // v1.0.3：时间线（只读、轻量，不做搜索）
    private let timelineLabel = NSTextField(labelWithString: "时间线（只读）")
    private let timelineFilter = NSPopUpButton(frame: .zero, pullsDown: false)
    private let timelineScroll = NSScrollView()
    private let timelineText = NSTextView()
    private var editingTaskID: String?
    /// 主卡片窗口：监听其移动/缩放，避免独立详情面板脱离锚点“飘”在屏幕上。
    private weak var hostWindow: NSWindow?
    /// 上一次主窗口原点，用于移动时按增量平移详情面板。
    private var lastHostOrigin: NSPoint?
    private var editorMode: EditorMode = .note
    private var isClosingEditor = false
    /// 弹出菜单（循环/优先级/时间线筛选）打开期间为 true，此时面板失 key 不关面板。
    private var isMenuTracking = false
    private var noteTopConstraint: NSLayoutConstraint!
    private var memoTopConstraint: NSLayoutConstraint!

    private static let previewWidth: CGFloat = 280
    private static let previewMaxHeight: CGFloat = 240

    override init() {
        super.init()
        buildPreview()
        buildEditor()
        NotificationCenter.default.addObserver(self, selector: #selector(editorResignedKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: editorPanel)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidBeginTracking(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidEndTracking(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
        // 西窗是 accessory + nonactivating 面板，切 App 时未必发 didResignActive；
        // 用 workspace 的「其他 App 成为前台」通知兜底收起高 level 浮层。
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(externalAppDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    deinit {
        previewOutsideTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: Preview

    private func buildPreview() {
        let content = DetailPreviewContentView()
        previewPanel.contentView = content

        previewText.translatesAutoresizingMaskIntoConstraints = false
        previewText.isSelectable = false
        previewText.maximumNumberOfLines = 0
        previewText.lineBreakMode = .byWordWrapping
        previewText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        previewHint.translatesAutoresizingMaskIntoConstraints = false
        previewHint.font = .systemFont(ofSize: 10.5, weight: .regular)
        previewHint.textColor = DocketTheme.textTertiary
        previewHint.maximumNumberOfLines = 1
        previewHint.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [previewText, previewHint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
    }

    /// 悬停 2 秒后在鼠标右下展开只读详情。
    /// Agent 写入的任务：上方展示 Agent 说明（只读），下方展示本机人工补充（不会传给 Agent）。
    func showPreview(task: DocketTask, at mouse: NSPoint) {
        let trimmed: (String?) -> String = { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        var shown = ""
        if task.isAgentAuthored {
            if let agentDetail = task.agentDetailText { shown = agentDetail }
            let memo = trimmed(task.memo)
            if !memo.isEmpty {
                if !shown.isEmpty { shown += "\n\n" }
                shown += "我的补充（仅本机备忘，不会传给 Agent）：\n" + memo
            }
        } else {
            shown = trimmed(task.note)
        }
        guard !shown.isEmpty else { return }
        previewTaskID = task.id

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        let attr = NSAttributedString(
            string: shown,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                .foregroundColor: DocketTheme.textPrimary,
                .paragraphStyle: para,
            ]
        )
        previewText.attributedStringValue = attr

        var hints: [String] = []
        if let rec = RecurrencePreset.summary(for: task) { hints.append(rec) }
        hints.append(task.isAgentAuthored ? "Agent 写入只读 · 右键查看/补充备忘" : "右键任务 · 查看/编辑详情")
        previewHint.stringValue = hints.joined(separator: " · ")

        let textBounds = attr.boundingRect(
            with: NSSize(width: Self.previewWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textH = min(ceil(textBounds.height), Self.previewMaxHeight)
        let hintH = ceil(previewHint.intrinsicContentSize.height)
        let width = Self.previewWidth + 24
        let height = 10 + textH + 6 + hintH + 10

        var origin = NSPoint(x: mouse.x + 14, y: mouse.y - 14 - height) // 鼠标右下
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            if origin.x + width > vf.maxX { origin.x = vf.maxX - width - 6 }
            if origin.x < vf.minX + 6 { origin.x = vf.minX + 6 }
            if origin.y < vf.minY + 6 { origin.y = vf.minY + 6 }
            if origin.y + height > vf.maxY { origin.y = vf.maxY - height - 6 }
        }
        previewPanel.setFrame(NSRect(x: origin.x, y: origin.y, width: width, height: height), display: true)
        previewPanel.orderFrontRegardless()
        startPreviewOutsideWatch()
    }

    func hidePreview() {
        stopPreviewOutsideWatch()
        previewTaskID = nil
        previewPanel.orderOut(nil)
    }

    /// 不依赖鼠标退出事件的兜底：预览是不可交互的悬停层，鼠标移出主卡热区即收起。
    private func startPreviewOutsideWatch() {
        previewOutsideTimer?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.previewPanel.isVisible, self.previewTaskID != nil else {
                self.stopPreviewOutsideWatch()
                return
            }
            guard let hostFrame = self.hostWindow?.frame else { return }
            // 8pt 容差避免贴边/滚动条边缘抖动；预览本身不接收鼠标，移出主卡即视为挪开。
            let zone = hostFrame.insetBy(dx: -8, dy: -8)
            if !zone.contains(NSEvent.mouseLocation) {
                self.hidePreview()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        previewOutsideTimer = timer
    }

    private func stopPreviewOutsideWatch() {
        previewOutsideTimer?.invalidate()
        previewOutsideTimer = nil
    }

    // MARK: Editor

    private func buildEditor() {
        editorPanel.contentView = editorCard
        editorPanel.onCancel = { [weak self] in self?.closeEditor() }

        editorTitle.translatesAutoresizingMaskIntoConstraints = false
        editorTitle.font = .systemFont(ofSize: 13, weight: .medium)
        editorTitle.textColor = DocketTheme.textPrimary

        editorCount.translatesAutoresizingMaskIntoConstraints = false
        editorCount.font = .systemFont(ofSize: 10.5, weight: .regular)
        editorCount.textColor = DocketTheme.textTertiary
        editorCount.alignment = .right

        func configureInsetScroll(_ scroll: NSScrollView) {
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = DocketTheme.fieldRadius
            scroll.layer?.borderWidth = 1
            scroll.layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: scroll.effectiveAppearance)
            scroll.layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: scroll.effectiveAppearance)
        }
        configureInsetScroll(agentScroll)
        configureInsetScroll(editorScroll)
        configureInsetScroll(timelineScroll)

        func applyBodyTypography(_ tv: NSTextView, lineSpacing: CGFloat, paragraphSpacing: CGFloat) {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = lineSpacing
            p.paragraphSpacing = paragraphSpacing
            tv.defaultParagraphStyle = p
            tv.typingAttributes[.paragraphStyle] = p
        }

        agentLabel.translatesAutoresizingMaskIntoConstraints = false
        agentLabel.font = .systemFont(ofSize: 11, weight: .medium)
        agentLabel.textColor = DocketTheme.textSecondary
        memoLabel.translatesAutoresizingMaskIntoConstraints = false
        memoLabel.font = .systemFont(ofSize: 11, weight: .regular)
        memoLabel.textColor = DocketTheme.textTertiary

        agentText.isRichText = false
        agentText.isEditable = false
        agentText.isSelectable = true
        agentText.drawsBackground = false
        agentText.textColor = DocketTheme.textPrimary
        agentText.font = .systemFont(ofSize: 12, weight: .regular)
        agentText.textContainerInset = NSSize(width: 10, height: 10)
        agentText.isVerticallyResizable = true
        agentText.isHorizontallyResizable = false
        agentText.autoresizingMask = [.width]
        agentText.textContainer?.widthTracksTextView = true
        agentScroll.documentView = agentText
        applyBodyTypography(agentText, lineSpacing: 3, paragraphSpacing: 6)

        editorText.isRichText = false
        editorText.allowsUndo = true
        editorText.drawsBackground = false
        editorText.textColor = DocketTheme.textPrimary
        editorText.font = .systemFont(ofSize: 13, weight: .regular)
        editorText.textContainerInset = NSSize(width: 10, height: 16)
        editorText.isVerticallyResizable = true
        editorText.isHorizontallyResizable = false
        editorText.autoresizingMask = [.width]
        editorText.textContainer?.widthTracksTextView = true
        editorText.delegate = self
        editorScroll.documentView = editorText
        applyBodyTypography(editorText, lineSpacing: 3, paragraphSpacing: 6)

        editorPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        editorPlaceholder.font = .systemFont(ofSize: 13, weight: .regular)
        editorPlaceholder.textColor = DocketTheme.textTertiary
        editorPlaceholder.maximumNumberOfLines = 2
        editorPlaceholder.lineBreakMode = .byWordWrapping
        editorPlaceholder.isSelectable = false

        editorFooter.translatesAutoresizingMaskIntoConstraints = false
        editorFooter.font = .systemFont(ofSize: 10.5, weight: .regular)
        editorFooter.textColor = DocketTheme.textTertiary

        timelineLabel.translatesAutoresizingMaskIntoConstraints = false
        timelineLabel.font = .systemFont(ofSize: 11, weight: .medium)
        timelineLabel.textColor = DocketTheme.textSecondary
        // v1.3：时间线筛选（全部 / 关键 / 验收 / 进度 / 沟通）
        timelineFilter.translatesAutoresizingMaskIntoConstraints = false
        applyBorderlessPopupStyle(timelineFilter, size: .small, fontSize: 10.5)
        timelineFilter.addItems(withTitles: ["全部", "关键", "验收", "进度", "沟通"])
        timelineFilter.target = self
        timelineFilter.action = #selector(timelineFilterChanged)
        timelineFilter.toolTip = "筛选时间线事件类型"
        timelineFilter.setContentHuggingPriority(.required, for: .horizontal)
        timelineFilter.setContentCompressionResistancePriority(.required, for: .horizontal)
        timelineText.isRichText = false
        timelineText.isEditable = false
        timelineText.isSelectable = true
        timelineText.drawsBackground = false
        timelineText.textColor = DocketTheme.textSecondary
        timelineText.font = .systemFont(ofSize: 11, weight: .regular)
        timelineText.textContainerInset = NSSize(width: 10, height: 8)
        timelineText.isVerticallyResizable = true
        timelineText.isHorizontallyResizable = false
        timelineText.autoresizingMask = [.width]
        timelineText.textContainer?.widthTracksTextView = true
        timelineScroll.documentView = timelineText
        applyBodyTypography(timelineText, lineSpacing: 2, paragraphSpacing: 4)

        // v1.3.x：字段区（标题/时间/循环/优先级/标签/项目/负责人）
        func fieldLabel(_ t: String) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.font = .systemFont(ofSize: 12, weight: .regular)
            l.textColor = DocketTheme.textSecondary
            l.alignment = .right
            return l
        }
        func styleField(_ f: NSTextField) {
            f.translatesAutoresizingMaskIntoConstraints = false
            f.font = .systemFont(ofSize: 12, weight: .regular)
            f.textColor = DocketTheme.textPrimary
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.lineBreakMode = .byTruncatingTail
            f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        // 内嵌输入框容器：给可编辑字段统一的底 + 描边 + 圆角，随主题自动切换。
        func box(_ v: NSView, height: CGFloat = 28) -> InsetFieldView {
            let b = InsetFieldView()
            b.translatesAutoresizingMaskIntoConstraints = false
            v.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 9),
                v.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -9),
                v.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                b.heightAnchor.constraint(equalToConstant: height),
            ])
            return b
        }
        // 下拉型字段：值标签 + 右侧箭头 + 覆盖整行的透明按钮（点击弹日历/时钟）。
        func makeDropField(_ valueLabel: NSTextField, action: Selector) -> NSView {
            valueLabel.translatesAutoresizingMaskIntoConstraints = false
            valueLabel.font = .systemFont(ofSize: 12, weight: .regular)
            valueLabel.lineBreakMode = .byTruncatingTail
            let chevron = NSImageView()
            chevron.translatesAutoresizingMaskIntoConstraints = false
            let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            chevron.contentTintColor = DocketTheme.textTertiary
            let click = NSButton()
            click.translatesAutoresizingMaskIntoConstraints = false
            click.isBordered = false
            click.focusRingType = .none
            click.title = ""
            click.target = self
            click.action = action
            let b = InsetFieldView()
            b.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(valueLabel)
            b.addSubview(chevron)
            b.addSubview(click)
            NSLayoutConstraint.activate([
                valueLabel.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 9),
                valueLabel.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                valueLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -6),
                chevron.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -9),
                chevron.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                chevron.widthAnchor.constraint(equalToConstant: 10),
                click.leadingAnchor.constraint(equalTo: b.leadingAnchor),
                click.trailingAnchor.constraint(equalTo: b.trailingAnchor),
                click.topAnchor.constraint(equalTo: b.topAnchor),
                click.bottomAnchor.constraint(equalTo: b.bottomAnchor),
                b.heightAnchor.constraint(equalToConstant: 28),
            ])
            return b
        }

        styleField(titleField)
        titleField.placeholderString = "任务标题"
        titleField.delegate = self

        // 日期下拉：自绘月历（无系统选中蓝块、格子更舒展）；时间下拉：系统时钟选时分。
        calendarView.onSelect = { [weak self] day in self?.handleCalendarPick(day) }

        clockPicker.datePickerStyle = .clockAndCalendar
        clockPicker.datePickerElements = [.hourMinute]
        clockPicker.datePickerMode = .single
        clockPicker.focusRingType = .none
        clockPicker.target = self
        clockPicker.action = #selector(clockChanged)

        func installPopover(_ popover: NSPopover, content: NSView, size: NSSize) {
            content.translatesAutoresizingMaskIntoConstraints = false
            let host = NSViewController()
            let root = NSView(frame: NSRect(origin: .zero, size: size))
            root.addSubview(content)
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            ])
            host.view = root
            popover.contentViewController = host
            popover.behavior = .transient
        }
        installPopover(datePopover, content: calendarView, size: CalendarPickerView.popoverSize)

        // 时间弹层：系统表盘 + 下方数字时分下拉，二者双向同步（24 小时制）。
        for h in 0..<24 { hourPopup.addItem(withTitle: String(format: "%02d", h)) }
        for m in 0..<60 { minutePopup.addItem(withTitle: String(format: "%02d", m)) }
        applyBorderlessPopupStyle(hourPopup, size: .small, fontSize: 12)
        applyBorderlessPopupStyle(minutePopup, size: .small, fontSize: 12)
        hourPopup.target = self
        minutePopup.target = self
        hourPopup.action = #selector(digitalTimeChanged)
        minutePopup.action = #selector(digitalTimeChanged)
        let hourUnit = NSTextField(labelWithString: "时")
        hourUnit.font = .systemFont(ofSize: 11)
        hourUnit.textColor = DocketTheme.textTertiary
        let minuteUnit = NSTextField(labelWithString: "分")
        minuteUnit.font = .systemFont(ofSize: 11)
        minuteUnit.textColor = DocketTheme.textTertiary
        let digitalRow = NSStackView(views: [box(hourPopup, height: 26), hourUnit,
                                             box(minutePopup, height: 26), minuteUnit])
        digitalRow.orientation = .horizontal
        digitalRow.alignment = .centerY
        digitalRow.spacing = 6
        let timeContainer = NSStackView(views: [clockPicker, digitalRow])
        timeContainer.orientation = .vertical
        timeContainer.alignment = .centerX
        timeContainer.spacing = 12
        timeContainer.translatesAutoresizingMaskIntoConstraints = false
        installPopover(timePopover, content: timeContainer, size: NSSize(width: 176, height: 220))

        clearDueButton.translatesAutoresizingMaskIntoConstraints = false
        clearDueButton.title = "清除"
        clearDueButton.isBordered = false
        clearDueButton.font = .systemFont(ofSize: 12)
        clearDueButton.contentTintColor = DocketTheme.textTertiary
        clearDueButton.target = self
        clearDueButton.action = #selector(clearDueTapped)
        clearDueButton.setContentHuggingPriority(.required, for: .horizontal)

        recurrencePopup.translatesAutoresizingMaskIntoConstraints = false
        applyBorderlessPopupStyle(recurrencePopup)
        recurrencePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recurrencePopup.addItems(withTitles: RecurrencePreset.allCases.map { $0.menuTitle(dueAt: nil) })
        recurrencePopup.target = self
        recurrencePopup.action = #selector(recurrenceChanged)

        priorityPopup.translatesAutoresizingMaskIntoConstraints = false
        applyBorderlessPopupStyle(priorityPopup)
        priorityPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for p in 0...3 { priorityPopup.addItem(withTitle: DuePresentation.priorityName(p)) }
        priorityPopup.target = self
        priorityPopup.action = #selector(priorityChanged)

        styleField(tagsField)
        tagsField.placeholderString = "逗号分隔"
        tagsField.delegate = self
        styleField(projectField)
        projectField.placeholderString = "可留空"
        projectField.delegate = self

        styleField(assigneeLabel)
        assigneeLabel.isEditable = false
        assigneeLabel.isSelectable = false
        assigneeLabel.textColor = DocketTheme.textSecondary

        assigneeHintLabel.translatesAutoresizingMaskIntoConstraints = false
        assigneeHintLabel.font = .systemFont(ofSize: 10.5)
        assigneeHintLabel.textColor = DocketTheme.textTertiary
        assigneeHintLabel.lineBreakMode = .byWordWrapping
        assigneeHintLabel.maximumNumberOfLines = 0
        let assigneeStack = NSStackView(views: [assigneeLabel, assigneeHintLabel])
        assigneeStack.orientation = .vertical
        assigneeStack.alignment = .leading
        assigneeStack.spacing = 3

        // 时间行：日期下拉（当月日历）+ 时间下拉（时分）+ 清除
        let dateBox = makeDropField(dueDateValueLabel, action: #selector(openDatePopover(_:)))
        let timeBox = makeDropField(dueTimeValueLabel, action: #selector(openTimePopover(_:)))
        dateBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        timeBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        let timeFieldRow = NSStackView(views: [dateBox, timeBox, clearDueButton])
        timeFieldRow.orientation = .horizontal
        timeFieldRow.alignment = .centerY
        timeFieldRow.spacing = 10

        // 循环 / 优先级 / 时间线筛选统一用 InsetFieldView 容器，与日期、输入框同高同底色。
        let recurrenceBox = box(recurrencePopup)
        let priorityBox = box(priorityPopup)
        let timelineFilterBox = box(timelineFilter, height: 24)

        // 用 NSGridView 做标准表单网格：label 列右对齐，控件列撑满。
        let fieldStack = NSGridView(views: [
            [fieldLabel("标题"), box(titleField)],
            [fieldLabel("时间"), timeFieldRow],
            [fieldLabel("循环"), recurrenceBox],
            [fieldLabel("优先级"), priorityBox],
            [fieldLabel("标签"), box(tagsField)],
            [fieldLabel("项目"), box(projectField)],
            [fieldLabel("负责人"), assigneeStack],
        ])
        fieldStack.translatesAutoresizingMaskIntoConstraints = false
        fieldStack.rowSpacing = 14
        fieldStack.columnSpacing = 12
        fieldStack.column(at: 0).xPlacement = .trailing
        fieldStack.column(at: 0).width = 52
        fieldStack.column(at: 1).xPlacement = .fill

        for v in [editorTitle, fieldStack, agentLabel, agentScroll, memoLabel,
                  editorScroll, editorPlaceholder, editorFooter, timelineLabel, timelineFilterBox, timelineScroll] {
            editorCard.addSubview(v)
        }
        // 字数统计浮在编辑框右下角，需在 editorScroll 之后加入以位于其上层。
        editorCard.addSubview(editorCount)

        noteTopConstraint = editorScroll.topAnchor.constraint(equalTo: fieldStack.bottomAnchor, constant: 14)
        memoTopConstraint = editorScroll.topAnchor.constraint(equalTo: memoLabel.bottomAnchor, constant: 6)

        NSLayoutConstraint.activate([
            editorTitle.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            editorTitle.topAnchor.constraint(equalTo: editorCard.topAnchor, constant: 12),
            editorTitle.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),

            fieldStack.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            fieldStack.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            fieldStack.topAnchor.constraint(equalTo: editorTitle.bottomAnchor, constant: 12),

            agentLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            agentLabel.topAnchor.constraint(equalTo: fieldStack.bottomAnchor, constant: 14),
            agentLabel.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),

            agentScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            agentScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            agentScroll.topAnchor.constraint(equalTo: agentLabel.bottomAnchor, constant: 6),
            agentScroll.heightAnchor.constraint(equalToConstant: 98),

            memoLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            memoLabel.topAnchor.constraint(equalTo: agentScroll.bottomAnchor, constant: 12),
            memoLabel.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),

            editorScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            editorScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            editorScroll.bottomAnchor.constraint(equalTo: timelineLabel.topAnchor, constant: -8),

            editorCount.trailingAnchor.constraint(equalTo: editorScroll.trailingAnchor, constant: -10),
            editorCount.bottomAnchor.constraint(equalTo: editorScroll.bottomAnchor, constant: -8),

            timelineLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            timelineLabel.trailingAnchor.constraint(lessThanOrEqualTo: timelineFilterBox.leadingAnchor, constant: -8),

            timelineFilterBox.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            timelineFilterBox.centerYAnchor.constraint(equalTo: timelineLabel.centerYAnchor),

            timelineScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            timelineScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            timelineScroll.topAnchor.constraint(equalTo: timelineLabel.bottomAnchor, constant: 4),
            timelineScroll.heightAnchor.constraint(equalToConstant: 108),
            timelineScroll.bottomAnchor.constraint(equalTo: editorFooter.topAnchor, constant: -8),

            editorPlaceholder.leadingAnchor.constraint(equalTo: editorScroll.leadingAnchor, constant: 13),
            editorPlaceholder.topAnchor.constraint(equalTo: editorScroll.topAnchor, constant: 18),
            editorPlaceholder.trailingAnchor.constraint(lessThanOrEqualTo: editorScroll.trailingAnchor, constant: -12),

            editorFooter.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            editorFooter.bottomAnchor.constraint(equalTo: editorCard.bottomAnchor, constant: -10),
            editorFooter.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),
        ])
        noteTopConstraint.isActive = true
        applyEditorMode(.note)
        updateCount()
    }

    private func applyEditorMode(_ mode: EditorMode) {
        editorMode = mode
        let isAgent = (mode == .memo)
        agentLabel.isHidden = !isAgent
        agentScroll.isHidden = !isAgent
        memoLabel.isHidden = !isAgent
        noteTopConstraint?.isActive = !isAgent
        memoTopConstraint?.isActive = isAgent
    }

    /// 右键「查看任务详情…」打开详情框，靠任务的右侧/下方展开。
    /// - 人手建单：详细描述可编辑（原行为）。
    /// - Agent 写入的任务：Agent 说明只读展示；下方只编辑「我的补充」（仅本机备忘，不进 taskJSON / 不传给 Agent）。
    func showEditor(task: DocketTask, anchorScreenRect: NSRect) {
        editingTaskID = task.id
        isClosingEditor = false
        lastHostOrigin = hostWindow?.frame.origin
        let agentMode = task.isAgentAuthored
        applyEditorMode(agentMode ? .memo : .note)

        // 跟随主卡片当前主题（玻璃 / 浅色 / 深色）：独立 NSPanel 不会自动继承主窗口 appearance。
        let theme = currentTheme()
        let appearance = theme.appearance
        editorPanel.appearance = appearance
        editorCard.glassEnabled = (theme == .glass)
        // 大段文本/备注的滚动区不是 InsetFieldView，单独同步玻璃字段底色（其余字段由 EditorCardView 统一下发）。
        let glass = theme == .glass
        for scroll in [agentScroll, editorScroll, timelineScroll] {
            if glass {
                scroll.layer?.backgroundColor = DocketTheme.glassFieldInset.cgColor
                scroll.layer?.borderColor = DocketTheme.glassFieldBorder.cgColor
            } else {
                scroll.layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: appearance)
                scroll.layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: appearance)
            }
        }
        datePopover.appearance = appearance
        timePopover.appearance = appearance

        // v1.3.x：填充字段区
        loadedTask = task
        dueCleared = false
        dueValue = task.dueAt
        titleField.stringValue = task.title
        let fallbackDue = task.dueAt ?? Date()
        calendarView.setSelected(task.dueAt)
        clockPicker.dateValue = fallbackDue
        syncDigitalTime(fallbackDue)
        updateDueLabels()
        refreshRecurrenceMenu(dueAt: task.dueAt)
        let preset = RecurrencePreset.from(task: task) ?? .none
        if let idx = RecurrencePreset.allCases.firstIndex(of: preset) { recurrencePopup.selectItem(at: idx) }
        priorityPopup.selectItem(at: min(max(task.priority, 0), 3))
        tagsField.stringValue = task.tags.joined(separator: ",")
        projectField.stringValue = task.project ?? ""
        let assignee = (task.assignee ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        assigneeLabel.stringValue = assignee.isEmpty ? "（未指定）" : assignee

        let text: String
        if agentMode {
            editorTitle.stringValue = "任务详情 · Agent 写入只读"
            agentText.string = task.agentDetailText ?? "（Agent 未填写说明）"
            agentText.textColor = task.agentDetailText == nil ? DocketTheme.textTertiary : DocketTheme.textPrimary
            text = task.memo ?? ""
            editorPlaceholder.stringValue = "补充一条只给自己看的备忘，例如：已确认、等对方回复、明天再催…"
            editorFooter.stringValue = "人工补充只留本机，不会传给 Agent · 移开或点击别处自动保存 · Esc 收起"
        } else {
            editorTitle.stringValue = "任务详情"
            text = task.note ?? ""
            editorPlaceholder.stringValue = "写下这件事的详细说明，例如背景、参与人、要准备的材料…"
            editorFooter.stringValue = "鼠标移开或点击别处自动保存 · Esc 收起"
        }
        editorText.string = text
        editorText.textColor = DocketTheme.textPrimary
        editorPlaceholder.isHidden = !text.isEmpty
        updateCount()

        let size = NSSize(width: 380, height: agentMode ? 772 : 602)
        editorPanel.setContentSize(size)
        reloadTimeline(taskId: task.id)
        editorPanel.contentView?.layoutSubtreeIfNeeded()
        var origin = NSPoint(x: anchorScreenRect.maxX - size.width + 24, y: anchorScreenRect.minY - size.height - 6)
        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            if origin.x < vf.minX + 8 { origin.x = vf.minX + 8 }
            if origin.x + size.width > vf.maxX - 8 { origin.x = vf.maxX - size.width - 8 }
            if origin.y < vf.minY + 8 { origin.y = anchorScreenRect.maxY + 6 }
            if origin.y + size.height > vf.maxY - 8 { origin.y = vf.maxY - size.height - 8 }
        }
        editorPanel.setFrame(NSRect(origin: origin, size: size), display: true)
        // 延迟到当前鼠标事件（双击 / 右键菜单）处理完后再成为 key，避免主窗口在 mouseUp 时夺回 key 导致面板闪关。
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosingEditor else { return }
            self.editorPanel.makeKeyAndOrderFront(nil)
            self.editorPanel.makeFirstResponder(self.editorText)
            self.editorText.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
    }

    /// v1.0.3：刷新正在查看的任务时间线（卡片刷新/事件新增后即时更新，不丢历史）。
    func refreshTimelineIfEditing() {
        guard let id = editingTaskID, editorPanel.isVisible else { return }
        reloadTimeline(taskId: id)
    }

    @objc private func timelineFilterChanged() {
        if let id = editingTaskID { reloadTimeline(taskId: id) }
    }

    private func filteredTimelineEvents(_ events: [TaskEvent]) -> [TaskEvent] {
        let idx = timelineFilter.indexOfSelectedItem
        switch idx {
        case 1: // 关键：验收/阻塞/唤醒/回池/状态终态
            let keep: Set<String> = ["submit", "accept", "reject", "ask", "answer", "lease_expired", "wake", "waiting_overdue", "failed", "done", "native_bind", "native_unbind"]
            return events.filter { keep.contains($0.kind) }
        case 2: // 验收
            return events.filter { ["submit", "accept", "reject"].contains($0.kind) }
        case 3: // 进度
            return events.filter { ["claim", "progress", "done", "failed", "retry", "reopen", "lease_expired"].contains($0.kind) }
        case 4: // 沟通
            return events.filter { ["comment", "ask", "answer"].contains($0.kind) }
        default:
            return events
        }
    }

    private func reloadTimeline(taskId: String) {
        let allEvents = eventProvider?(taskId) ?? []
        let events = filteredTimelineEvents(allEvents)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        if allEvents.isEmpty {
            timelineText.string = "暂无事件（建单、认领、进度、验收等会记录在这里）"
            return
        }
        if events.isEmpty {
            timelineText.string = "该筛选下暂无事件（当前共 \(allEvents.count) 条）"
            return
        }
        let shown = events.count > 100 ? Array(events.suffix(100)) : events
        var lines: [String] = []
        if events.count > 100 { lines.append("（仅显示最近 100 条）") }
        for e in shown {
            let actor = (e.actor?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? "" : " · \(e.actor!)"
            let text = e.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = text.isEmpty ? "" : "\n    \(text)"
            lines.append("\(formatter.string(from: e.createdAt))  \(Self.timelineLabel(for: e.kind))\(actor)\(body)")
        }
        timelineText.string = lines.joined(separator: "\n")
        timelineText.scrollToEndOfDocument(nil)
    }

    static func timelineLabel(for kind: String) -> String {
        switch kind {
        case "created": return "建单"
        case "native_bind": return "绑定原生定时"
        case "native_unbind": return "解绑原生定时"
        case "wake": return "唤醒"
        case "claim": return "认领"
        case "progress": return "进度"
        case "ask": return "等人回答"
        case "answer": return "回答"
        case "comment": return "回一句"
        case "submit": return "提交待验收"
        case "accept": return "验收通过"
        case "reject": return "退回"
        case "lease_expired": return "租约回池"
        case "done": return "完成"
        case "failed": return "失败"
        case "retry": return "重试"
        case "reopen": return "重新打开"
        case "waiting_overdue": return "回答超时"
        default: return kind
        }
    }

    @objc private func editorResignedKey(_ note: Notification) {
        // 弹出菜单打开期间面板失 key 属正常（菜单是独立 window），不关面板。
        guard !isMenuTracking else { return }
        closeEditor()
    }

    @objc private func menuDidBeginTracking(_ note: Notification) { isMenuTracking = true }
    @objc private func menuDidEndTracking(_ note: Notification) { isMenuTracking = false }

    /// 用户切到其他 App：收起悬停预览与编辑浮层，避免高 level 面板压在别的窗口/全屏空间上。
    @objc private func externalAppDidActivate(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // 延迟到下一轮 runloop：避开切换瞬间菜单/日期 popover 拆除与文本提交的事件重入。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hidePreview()
            if self.editingTaskID != nil { self.closeEditor() }
        }
    }

    /// 绑定主卡片窗口，监听其几何变化。重复绑定同一窗口不会重复注册。
    func attachHostWindow(_ window: NSWindow?) {
        guard let window, window !== hostWindow else { return }
        if let old = hostWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: old)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: old)
        }
        hostWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(hostFrameDidResize),
                                               name: NSWindow.didResizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(hostFrameDidMove),
                                               name: NSWindow.didMoveNotification, object: window)
    }

    /// 主窗口缩放（系统边缘 resize 或自定义手柄 setFrame 都会触发）：
    /// 列表会重排、锚点任务位置可能变化，直接收起详情；closeEditor 会兜底保存，不丢输入。
    @objc private func hostFrameDidResize() {
        lastHostOrigin = hostWindow?.frame.origin
        guard editingTaskID != nil else { return }
        closeEditor()
    }

    /// 主窗口移动：详情面板按相同增量跟随，并夹在当前屏幕可见区域内。
    @objc private func hostFrameDidMove() {
        guard editorPanel.isVisible, editingTaskID != nil, let host = hostWindow else { return }
        let origin = host.frame.origin
        guard let last = lastHostOrigin else {
            lastHostOrigin = origin
            return
        }
        lastHostOrigin = origin
        let dx = origin.x - last.x
        let dy = origin.y - last.y
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }

        var frame = editorPanel.frame
        frame.origin.x += dx
        frame.origin.y += dy
        if let visible = (editorPanel.screen ?? NSScreen.main)?.visibleFrame {
            let minX = visible.minX + 8
            let minY = visible.minY + 8
            let maxX = max(minX, visible.maxX - frame.width - 8)
            let maxY = max(minY, visible.maxY - frame.height - 8)
            frame.origin.x = min(max(frame.origin.x, minX), maxX)
            frame.origin.y = min(max(frame.origin.y, minY), maxY)
        }
        editorPanel.setFrameOrigin(frame.origin)
    }

    private func closeEditor() {
        guard !isClosingEditor, editingTaskID != nil else { return }
        // 兜底保存（Esc 时文本可能尚未失焦），随后关面板。
        saveTextNow()
        saveFieldsNow()
        isClosingEditor = true
        editingTaskID = nil
        loadedTask = nil
        editorPanel.orderOut(nil)
    }

    /// 字段值变化即时保存（静默，不关面板）。
    private func saveFieldsNow() {
        guard !isClosingEditor, let id = editingTaskID else { return }
        onSaveFields?(id, collectFields())
    }

    /// 详细说明 / 备忘文本失焦即时保存（静默，不关面板）。
    private func saveTextNow() {
        guard !isClosingEditor, let id = editingTaskID else { return }
        let text = editorText.string
        if editorMode == .memo {
            onSaveMemo?(id, text)
        } else {
            onSave?(id, text)
        }
    }

    // MARK: 失焦保存

    func textDidEndEditing(_ notification: Notification) {
        saveTextNow()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        saveFieldsNow()
    }

    /// 收集字段区当前值（标题/时间/循环/优先级/标签/项目）。
    private func collectFields() -> TaskEditFields {
        let idx = min(max(recurrencePopup.indexOfSelectedItem, 0), RecurrencePreset.allCases.count - 1)
        var preset = RecurrencePreset.allCases[idx]
        let due: Date? = combinedDue()
        // 循环依赖到期日：无到期时只能「不循环」。
        if preset != .none && due == nil { preset = .none }
        let tags = tagsField.stringValue
            .components(separatedBy: CharacterSet(charactersIn: ",， "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let proj = projectField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return TaskEditFields(
            title: titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            dueAt: due,
            recurrence: preset,
            priority: min(max(priorityPopup.indexOfSelectedItem, 0), 3),
            tags: tags,
            project: proj.isEmpty ? nil : proj
        )
    }

    /// 当前到期值；本次打开后点过「清除」则为 nil。
    private func combinedDue() -> Date? {
        dueCleared ? nil : dueValue
    }

    /// 读取主卡片保存的主题：玻璃 / 深色同为 darkAqua，浅色为 aqua。
    private func currentTheme() -> CardTheme {
        let raw = UserDefaults.standard.string(forKey: CardTheme.storageKey) ?? CardTheme.glass.rawValue
        return CardTheme(rawValue: raw) ?? .glass
    }

    private func currentThemeAppearance() -> NSAppearance? {
        currentTheme().appearance
    }

    private static let dueDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()
    private static let dueTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 刷新日期 / 时间下拉按钮文案与占位色。
    private func updateDueLabels() {
        if let due = dueValue {
            dueDateValueLabel.stringValue = Self.dueDateFormatter.string(from: due)
            dueTimeValueLabel.stringValue = Self.dueTimeFormatter.string(from: due)
            dueDateValueLabel.textColor = DocketTheme.textPrimary
            dueTimeValueLabel.textColor = DocketTheme.textPrimary
        } else {
            dueDateValueLabel.stringValue = "日期"
            dueTimeValueLabel.stringValue = "时间"
            dueDateValueLabel.textColor = DocketTheme.textTertiary
            dueTimeValueLabel.textColor = DocketTheme.textTertiary
        }
    }

    @objc private func openDatePopover(_ sender: NSButton) {
        datePopover.appearance = currentThemeAppearance()
        calendarView.setSelected(dueValue)
        // 锚定矩形与日历等宽且从字段左缘开始：NSPopover 会居中于该矩形，
        // 从而使日历左缘对齐字段左缘向右展开，而不是居中在左缘点上向左溢出。
        showFieldPopover(datePopover, from: sender, width: CalendarPickerView.popoverSize.width)
    }

    @objc private func openTimePopover(_ sender: NSButton) {
        timePopover.appearance = currentThemeAppearance()
        showFieldPopover(timePopover, from: sender, width: 176)
    }

    private func showFieldPopover(_ popover: NSPopover, from sender: NSButton, width: CGFloat) {
        guard let anchor = sender.superview else { return }
        let rect = CGRect(x: 0, y: 0, width: width, height: anchor.bounds.height)
        popover.show(relativeTo: rect, of: anchor, preferredEdge: .minY)
    }

    /// 自绘月历选日：保留原时分；原本无到期则沿用当前时分。选完即收起日历。
    private func handleCalendarPick(_ pickedDay: Date) {
        let cal = Calendar.current
        let picked = cal.dateComponents([.year, .month, .day], from: pickedDay)
        let base = dueValue ?? Date()
        var comps = cal.dateComponents([.hour, .minute], from: base)
        comps.year = picked.year
        comps.month = picked.month
        comps.day = picked.day
        guard let merged = cal.date(from: comps) else { return }
        dueValue = merged
        dueCleared = false
        clockPicker.dateValue = merged
        updateDueLabels()
        refreshRecurrenceMenu(dueAt: merged)
        saveFieldsNow()
        datePopover.performClose(nil)
    }

    /// 时钟选时分：保留原日期；原本无到期则沿用今天。
    @objc private func clockChanged() {
        let cal = Calendar.current
        let pickedTime = cal.dateComponents([.hour, .minute], from: clockPicker.dateValue)
        let base = dueValue ?? Date()
        var comps = cal.dateComponents([.year, .month, .day], from: base)
        comps.hour = pickedTime.hour
        comps.minute = pickedTime.minute
        guard let merged = cal.date(from: comps) else { return }
        applyDueTime(merged, syncDigital: true)
    }

    /// 数字下拉选时分：与表盘走同一合并逻辑。
    @objc private func digitalTimeChanged() {
        let cal = Calendar.current
        let base = dueValue ?? clockPicker.dateValue
        var comps = cal.dateComponents([.year, .month, .day], from: base)
        comps.hour = max(hourPopup.indexOfSelectedItem, 0)
        comps.minute = max(minutePopup.indexOfSelectedItem, 0)
        guard let merged = cal.date(from: comps) else { return }
        clockPicker.dateValue = merged
        applyDueTime(merged, syncDigital: false)
    }

    private func applyDueTime(_ merged: Date, syncDigital: Bool) {
        dueValue = merged
        dueCleared = false
        if syncDigital {
            let c = Calendar.current.dateComponents([.hour, .minute], from: merged)
            syncDigitalTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
        }
        updateDueLabels()
        refreshRecurrenceMenu(dueAt: merged)
        saveFieldsNow()
    }

    private func syncDigitalTime(_ date: Date) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        syncDigitalTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
    }

    private func syncDigitalTime(hour: Int, minute: Int) {
        let h = min(max(hour, 0), 23)
        let m = min(max(minute, 0), 59)
        if hourPopup.indexOfSelectedItem != h { hourPopup.selectItem(at: h) }
        if minutePopup.indexOfSelectedItem != m { minutePopup.selectItem(at: m) }
    }

    /// 刷新循环菜单标题（每周 X / 每月 N 日依赖到期日）。
    private func refreshRecurrenceMenu(dueAt: Date?) {
        let current = recurrencePopup.indexOfSelectedItem
        recurrencePopup.removeAllItems()
        for p in RecurrencePreset.allCases {
            recurrencePopup.addItem(withTitle: p.menuTitle(dueAt: dueAt))
        }
        if current >= 0, current < RecurrencePreset.allCases.count {
            recurrencePopup.selectItem(at: current)
        }
    }

    @objc private func clearDueTapped() {
        dueCleared = true
        dueValue = nil
        updateDueLabels()
        refreshRecurrenceMenu(dueAt: nil)
        saveFieldsNow()
    }

    @objc private func recurrenceChanged() {
        refreshRecurrenceMenu(dueAt: combinedDue())
        saveFieldsNow()
    }

    @objc private func priorityChanged() {
        saveFieldsNow()
    }

    private func updateCount() {
        let n = editorText.string.count
        editorCount.stringValue = "\(n) / \(TaskStore.detailMaxLength)"
        editorCount.textColor = n >= TaskStore.detailMaxLength ? DocketTheme.p1 : DocketTheme.textTertiary
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        if editorText.string.count > TaskStore.detailMaxLength {
            editorText.string = String(editorText.string.prefix(TaskStore.detailMaxLength))
        }
        editorPlaceholder.isHidden = !editorText.string.isEmpty
        updateCount()
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool {
        let current = textView.string as NSString
        let replacement = replacementString ?? ""
        let next = current.replacingCharacters(in: affectedCharRange, with: replacement)
        return next.count <= TaskStore.detailMaxLength
    }
}
