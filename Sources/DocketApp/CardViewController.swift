import AppKit
import DocketCore

/// 卡片外观主题：玻璃毛玻璃 / 浅色实底 / 深色实底。
enum CardTheme: String, CaseIterable {
    case glass
    case light
    case dark

    static let storageKey = "Docket.theme.v1"

    var segmentTitle: String {
        switch self {
        case .glass: return "玻璃"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .glass, .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

/// 卡片主体：顶部标题/日期/主题切换、排序与锁定工具条、可滚动任务列表、底部输入行、右下角缩放手柄。
/// 鼠标移入列表才淡入纵向滚动条、移出淡出的 overlay 滚动视图。
/// 强制 overlay 细条，避免系统「始终显示滚动条」偏好下常驻宽轨道。
final class HoverScrollView: NSScrollView {
    private var hoverTrackingArea: NSTrackingArea?
    private var isHoveringList = false
    private var boundsObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureHoverScroller()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureHoverScroller()
    }

    private func configureHoverScroller() {
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = false
        contentView.postsBoundsChangedNotifications = true
        verticalScroller?.alphaValue = 0

        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: contentView, queue: .main
        ) { [weak self] _ in
            // 惯性滚动时系统可能重新拉起 scroller 透明度；鼠标已移出时持续压回隐藏。
            guard let self, !self.isHoveringList else { return }
            self.verticalScroller?.alphaValue = 0
        }
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area

        // 跟踪区建立时鼠标可能已经停在列表内（不会补发 mouseEntered），按当前位置同步一次。
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(point)
            if inside != isHoveringList { setScrollerVisible(inside, animated: false) }
        }
    }

    override func tile() {
        super.tile()
        // 布局或 scroller 重建后，移出状态下保持隐藏。
        if !isHoveringList { verticalScroller?.alphaValue = 0 }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setScrollerVisible(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setScrollerVisible(false)
    }

    private func setScrollerVisible(_ visible: Bool, animated: Bool = true) {
        isHoveringList = visible
        let apply: () -> Void = { [weak self] in
            self?.verticalScroller?.animator().alphaValue = visible ? 0.85 : 0
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = visible ? 0.16 : 0.22
                ctx.allowsImplicitAnimation = true
                apply()
            }
        } else {
            verticalScroller?.alphaValue = visible ? 0.85 : 0
        }
    }
}

final class CardViewController: NSViewController, NSTextFieldDelegate {
    private let viewModel: CardViewModel

    /// Esc 结束编辑后请求 AppDelegate 把窗口降回桌面层。
    var onRequestDismiss: (() -> Void)?

    static let lockKey = "Docket.locked.v1"
    static let completedExpandedKey = "Docket.completedExpanded.v1"

    private var theme: CardTheme = {
        let raw = UserDefaults.standard.string(forKey: CardTheme.storageKey) ?? CardTheme.glass.rawValue
        return CardTheme(rawValue: raw) ?? .glass
    }()

    private let container = NSView()
    private let effectView = NSVisualEffectView()
    private let glassOverlay = NSView()
    /// macOS 26+ 原生液态玻璃背景；低版本回退 effectView + glassOverlay。
    private var liquidGlassView: NSView?
    /// 原生玻璃上的高光/亮边层（仅 macOS 26+ 玻璃主题显示）。
    private let glassSheenView = GlassSheenView()
    /// 激活/失焦时的整窗明暗罩层：激活压深、移出提亮（与原生默认相反）。
    private let glassStateWash = NSView()
    private var keyWindowObservers: [NSObjectProtocol] = []
    private let brandMarkView = BrandMarkView()
    private let composerBox = RoundedFieldView()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var themeControl: PillSegmentedControl!
    private var sortControl: PillSegmentedControl!
    private let pinButton = PressFeedbackButton()
    private let searchField = NSSearchField()
    private let templatePopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let inputField = NSTextField()
    private let composerHintLabel = NSTextField(wrappingLabelWithString: "")
    private let rowsStack = NSStackView()
    private let scrollView = HoverScrollView()
    private let listContainer = NSView()
    private let emptyStack = NSStackView()
    private let resizeHandle = ResizeHandleView()
    private let toastView = ToastView()
    private var toastWorkItem: DispatchWorkItem?
    /// v0.7：任务详情悬停预览 + 右键可编辑详情框。
    private let detailController = TaskDetailPanelController()
    private var refreshTimer: Timer?
    private var webhookTimer: Timer?
    /// 输入区 notice 提示的自动消失定时器（错误提示除外）。
    private var composerHintTimer: Timer?
    private var isFlushingWebhooks = false
    private var completedExpanded: Bool = UserDefaults.standard.bool(forKey: CardViewController.completedExpandedKey)
    private var showAllCompleted = false
    private var completedHeaderView: NSView?
    private var widthClass: CardWidthClass = .medium

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    init(viewModel: CardViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        container.wantsLayer = true
        container.layer?.cornerRadius = DocketTheme.cardRadius
        // 苹果连续圆角（squircle），比普通圆角更接近原生小组件。
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = DocketTheme.cardRadius
            glass.style = .clear
            glass.tintColor = DocketTheme.nativeGlassTint
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            glass.isHidden = true
            container.addSubview(glass)
            liquidGlassView = glass
        }

        effectView.translatesAutoresizingMaskIntoConstraints = false
        // 必须 behindWindow 才能实时模糊窗口后的桌面壁纸；withinWindow 在透明无边框窗口内无内容可模糊。
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        container.addSubview(effectView)

        // 玻璃主题的品牌墨青罩层：压在 .hudWindow 之上、内容之下（DESIGN.md §1.2）。
        glassOverlay.translatesAutoresizingMaskIntoConstraints = false
        glassOverlay.wantsLayer = true
        glassOverlay.isHidden = true
        container.addSubview(glassOverlay)

        glassStateWash.translatesAutoresizingMaskIntoConstraints = false
        glassStateWash.wantsLayer = true
        glassStateWash.isHidden = true
        container.addSubview(glassStateWash)

        glassSheenView.translatesAutoresizingMaskIntoConstraints = false
        glassSheenView.cornerRadius = DocketTheme.cardRadius
        glassSheenView.isHidden = true
        container.addSubview(glassSheenView)

        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: container.topAnchor),
            effectView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            effectView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            glassOverlay.topAnchor.constraint(equalTo: container.topAnchor),
            glassOverlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            glassOverlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            glassOverlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            glassStateWash.topAnchor.constraint(equalTo: container.topAnchor),
            glassStateWash.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            glassStateWash.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            glassStateWash.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            glassSheenView.topAnchor.constraint(equalTo: container.topAnchor),
            glassSheenView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            glassSheenView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            glassSheenView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        if let glass = liquidGlassView {
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: container.topAnchor),
                glass.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }

        view = container
        applyTheme()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildLayout()
        if view.bounds.width > 0 {
            widthClass = CardWidthClass.from(width: view.bounds.width)
        }
        viewModel.onChange = { [weak self] in
            self?.reloadRows()
        }
        detailController.onSave = { [weak self] id, text in
            self?.viewModel.setDetail(id: id, text: text)
        }
        detailController.onSaveMemo = { [weak self] id, text in
            self?.viewModel.setMemo(id: id, text: text)
        }
        // v1.3.x：详情面板全字段保存。
        detailController.onSaveFields = { [weak self] id, fields in
            self?.applyFields(id: id, fields: fields)
        }
        // v1.0.3：详情面板内时间线（只读，按 task_events 顺序展示）。
        detailController.eventProvider = { [weak self] id in
            (try? self?.viewModel.store.events(taskId: id)) ?? []
        }
        reloadRows()
        applyLockState()
        startRefreshTimer()
        startWebhookTimer()
        // 系统「降低透明度」变化时，玻璃主题需要回退实底（DESIGN.md §2.4）。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    @objc private func accessibilityDisplayOptionsChanged() {
        applyTheme()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard isViewLoaded, view.bounds.width > 0 else { return }
        let next = CardWidthClass.from(width: view.bounds.width)
        if next != widthClass {
            widthClass = next
            reloadRows()
        }
    }

    private func startRefreshTimer() {
        // 轻量定时：每 20 秒重读数据库并刷新失联/超时文案；数据不变时不重建行。
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // v1.0.0：回收租约过期的 running 任务回 due，写事件并通知。
                if let reclaimed = try? self.viewModel.store.reclaimExpiredLeases(), !reclaimed.isEmpty {
                    for task in reclaimed { Notifier.shared.notifyLeaseReclaimed(task) }
                }
                self.viewModel.reload()
                let didWake = WakeCenter.shared.process(tasks: self.viewModel.activeTasks, store: self.viewModel.store)
                if didWake { self.viewModel.reload() }
                // v1.0.2：唤醒模板（默认关闭；无 wake.json 或未启用时为空操作）。
                let wakeCmdSummary = WakeCmdDispatcher.dispatchAsync(store: self.viewModel.store)
                if !wakeCmdSummary.dispatched.isEmpty { self.viewModel.reload() }
                // v1.2：等人回答超时提醒一次（写 waiting_reminded_at 去重，不重复轰炸）。
                if let overdue = try? self.viewModel.store.overdueWaiting(), !overdue.isEmpty {
                    for task in overdue {
                        Notifier.shared.notifyWaitingOverdue(task)
                        _ = try? self.viewModel.store.markWaitingReminded(id: task.id)
                    }
                    self.viewModel.reload()
                }
                Notifier.shared.reconcile(tasks: self.viewModel.activeTasks)
                Notifier.shared.reconcileWaitingHuman(tasks: self.viewModel.activeTasks)
                Notifier.shared.reconcilePendingReview(tasks: self.viewModel.activeTasks)
                Notifier.shared.observeProgress(tasks: self.viewModel.activeTasks)
                for case let row as TaskRowView in self.rowsStack.arrangedSubviews {
                    row.refresh()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// v0.9.3：每 5 秒在后台队列处理出站 webhook，不占用主线程、不阻塞任务操作。
    private func startWebhookTimer() {
        guard WebhookDispatcher.hasConfig() else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, !self.isFlushingWebhooks else { return }
            self.isFlushingWebhooks = true
            DispatchQueue.global(qos: .utility).async {
                if let store = try? TaskStore() {
                    WebhookDispatcher.flush(store: store)
                }
                DispatchQueue.main.async { self.isFlushingWebhooks = false }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        webhookTimer = timer
    }

    deinit {
        refreshTimer?.invalidate()
        webhookTimer?.invalidate()
        toastWorkItem?.cancel()
        keyWindowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // 此时 view.window 已稳定，按持久化锁定状态关闭背景拖动。
        applyLockState()
        // 让详情面板感知主窗口移动/缩放，避免独立浮层脱离锚点。
        detailController.attachHostWindow(view.window)
        observeKeyWindow()
        refreshGlassStateWash()
    }

    private func observeKeyWindow() {
        keyWindowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyWindowObservers.removeAll()
        guard let window = view.window else { return }
        let nc = NotificationCenter.default
        keyWindowObservers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.refreshGlassStateWash()
        })
        keyWindowObservers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.refreshGlassStateWash()
        })
    }

    private func refreshGlassStateWash() {
        var isNativeGlass = false
        if #available(macOS 26.0, *), theme == .glass, !DocketTheme.reduceTransparency,
           liquidGlassView is NSGlassEffectView {
            isNativeGlass = true
        }
        let active = view.window?.isKeyWindow ?? false
        glassStateWash.isHidden = !isNativeGlass || !active
        if isNativeGlass, #available(macOS 26.0, *), let glass = liquidGlassView as? NSGlassEffectView {
            glass.tintColor = active ? DocketTheme.nativeGlassTint : DocketTheme.nativeGlassInactiveTint
        }
        guard isNativeGlass, active else { return }
        glassStateWash.layer?.backgroundColor = DocketTheme.glassActiveWash.cgColor
    }

    // MARK: - Theme

    private func applyTheme() {
        container.appearance = theme.appearance
        brandMarkView.isDarkStyle = theme != .light
        container.layer?.borderWidth = 1

        liquidGlassView?.isHidden = true
        glassSheenView.isHidden = true
        switch theme {
        case .glass:
            if DocketTheme.reduceTransparency {
                // 系统「降低透明度」：毛玻璃回退深墨实底（DESIGN.md §2.4）。
                effectView.isHidden = true
                glassOverlay.isHidden = true
                container.layer?.backgroundColor = DocketTheme.solid(0x0E211D).cgColor
                container.layer?.borderColor = DocketTheme.solid(0xEAF5F1, alpha: 0.09).cgColor
            } else if #available(macOS 26.0, *), let glass = liquidGlassView as? NSGlassEffectView {
                // 原生 Liquid Glass：通透度与色泽由系统材质决定，不再叠墨青罩层与自绘描边。
                effectView.isHidden = true
                glassOverlay.isHidden = true
                glass.isHidden = false
                glass.cornerRadius = DocketTheme.cardRadius
                glass.style = .clear
                glass.tintColor = DocketTheme.nativeGlassTint
                glassSheenView.isHidden = false
                container.layer?.backgroundColor = NSColor.clear.cgColor
                container.layer?.borderWidth = 0
                container.layer?.borderColor = NSColor.clear.cgColor
            } else {
                effectView.isHidden = false
                effectView.material = .hudWindow
                glassOverlay.isHidden = false
                glassOverlay.layer?.backgroundColor = DocketTheme.glassCardTint.cgColor
                container.layer?.backgroundColor = NSColor.clear.cgColor
                container.layer?.borderColor = DocketTheme.glassCardEdge.cgColor
            }
        case .light:
            effectView.isHidden = true
            glassOverlay.isHidden = true
            container.layer?.backgroundColor = DocketTheme.solid(0xFCFCFC).cgColor
            container.layer?.borderColor = DocketTheme.solid(0x0F2621, alpha: 0.08).cgColor
        case .dark:
            effectView.isHidden = true
            glassOverlay.isHidden = true
            container.layer?.backgroundColor = DocketTheme.solid(0x0E211D).cgColor
            container.layer?.borderColor = DocketTheme.solid(0xEAF5F1, alpha: 0.09).cgColor
        }
        composerBox.refreshAppearance()
        toastView.refreshAppearance()
        themeControl?.refreshTheme()
        sortControl?.refreshTheme()
        refreshGlassStateWash()
    }

    private func selectTheme(at index: Int) {
        let all = CardTheme.allCases
        guard index >= 0, index < all.count else { return }
        theme = all[index]
        UserDefaults.standard.set(theme.rawValue, forKey: CardTheme.storageKey)
        applyTheme()
        // 主题切换 200ms 淡入（DESIGN.md §2.2）：直接切换 + 轻淡入，减少动态时跳过。
        guard !DocketTheme.reduceMotion, view.window != nil, let layer = container.layer else { return }
        layer.removeAnimation(forKey: "theme.fade")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 1
        fade.duration = DocketTheme.Motion.standard
        fade.timingFunction = DocketTheme.Motion.easeOut
        layer.add(fade, forKey: "theme.fade")
    }

    // MARK: - Layout

    private func buildLayout() {
        // 顶栏：品牌标记 24 + 「西窗」18pt 品牌字 + 主题分段（DESIGN.md §3.2）
        brandMarkView.translatesAutoresizingMaskIntoConstraints = false
        brandMarkView.setContentHuggingPriority(.required, for: .horizontal)
        brandMarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
        brandMarkView.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            brandMarkView.widthAnchor.constraint(equalToConstant: 24),
            brandMarkView.heightAnchor.constraint(equalToConstant: 24),
        ])

        let titleLabel = NSTextField(labelWithString: "西窗")
        titleLabel.font = DocketTheme.brandWordmark()
        titleLabel.textColor = DocketTheme.textPrimary
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        // 主题切换用文字胶囊（DESIGN.md §3.2），不再用系统分段控件
        themeControl = PillSegmentedControl(
            titles: CardTheme.allCases.map(\.segmentTitle),
            selected: CardTheme.allCases.firstIndex(of: theme) ?? 0,
            accessibilityLabel: "外观主题"
        ) { [weak self] index in
            self?.selectTheme(at: index)
        }
        themeControl.setContentHuggingPriority(.required, for: .horizontal)
        themeControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [brandMarkView, titleLabel, headerSpacer, searchField, themeControl])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 8, right: 12)
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // 工具行：日期（左）+ 排序分段 + 固定按钮（右）（DESIGN.md §3.3）
        subtitleLabel.font = DocketTheme.dateFont
        subtitleLabel.textColor = DocketTheme.textSecondary
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sortControl = PillSegmentedControl(
            titles: ["到期", "优先级"],
            selected: viewModel.sort == .due ? 0 : 1,
            accessibilityLabel: "排序方式"
        ) { [weak self] index in
            self?.viewModel.sort = index == 0 ? .due : .priority
        }
        sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        sortControl.setContentHuggingPriority(.required, for: .horizontal)

        pinButton.isBordered = false
        pinButton.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "固定位置")
        pinButton.contentTintColor = DocketTheme.textTertiary
        pinButton.target = self
        pinButton.action = #selector(toggleLock)
        pinButton.toolTip = "固定窗口位置（锁定拖动与缩放）"
        pinButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pinButton.widthAnchor.constraint(equalToConstant: DocketTheme.hitTarget),
            pinButton.heightAnchor.constraint(equalToConstant: DocketTheme.hitTarget),
        ])
        pinButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        pinButton.setContentHuggingPriority(.required, for: .horizontal)

        let toolbarSpacer = NSView()
        toolbarSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toolbarSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // v1.2 搜索 + v1.3 模板快捷选择（均为卡片内嵌，不另开窗口）
        searchField.placeholderString = "搜索"
        searchField.font = .systemFont(ofSize: 11, weight: .regular)
        searchField.controlSize = .small
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 108).isActive = true
        searchField.toolTip = "搜索标题 / 备注 / 指令 / 标签 / 项目"

        templatePopup.bezelStyle = .rounded
        templatePopup.controlSize = .small
        templatePopup.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "任务模板")
        templatePopup.toolTip = "套用任务模板"
        templatePopup.target = self
        templatePopup.action = #selector(templateChosen)
        refreshTemplateMenu()

        let toolbar = NSStackView(views: [subtitleLabel, toolbarSpacer, templatePopup, sortControl, pinButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 8, right: 10)
        toolbar.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let separator1 = makeSeparator()
        let separator2 = makeSeparator()

        listContainer.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        // 滚动条显隐与 overlay 样式由 HoverScrollView 统一管理（移入淡入、移出淡出）。
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)

        listContainer.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: listContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
        ])

        let clipView = scrollView.contentView
        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(rowsStack)

        NSLayoutConstraint.activate([
            documentView.widthAnchor.constraint(equalTo: clipView.widthAnchor),

            rowsStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 6),
            // 滚动条改为 overlay 后不再占布局宽度，左右各补 8pt 留白、保持对称，并避免卡片与滚动条重叠。
            rowsStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 8),
            // 滚动条改为 overlay 后不再占布局宽度，右侧补 8pt 留白，避免卡片紧贴窗边并与滚动条重叠。
            rowsStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -8),
            rowsStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -6),
        ])

        // 空态
        let emptyIcon = NSImageView()
        emptyIcon.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
        emptyIcon.contentTintColor = DocketTheme.textTertiary
        emptyIcon.symbolConfiguration = .init(pointSize: 26, weight: .regular)

        let emptyTitle = NSTextField(labelWithString: "今天还没有任务")
        emptyTitle.font = DocketTheme.emptyTitleFont
        emptyTitle.textColor = DocketTheme.textSecondary
        emptyTitle.alignment = .center

        let emptyHint = NSTextField(labelWithString: "按 ⌥⌘T，说一句要做什么")
        emptyHint.font = DocketTheme.emptyHintFont
        emptyHint.textColor = DocketTheme.textTertiary
        emptyHint.alignment = .center

        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 8
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStack.addArrangedSubview(emptyIcon)
        emptyStack.setCustomSpacing(10, after: emptyIcon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyHint)

        listContainer.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
            emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: listContainer.leadingAnchor, constant: 16),
            emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: listContainer.trailingAnchor, constant: -16),
        ])

        // 轻提示（已重新打开 / 已复制路径 / 凭证文件缺失）
        toastView.translatesAutoresizingMaskIntoConstraints = false
        toastView.isHidden = true
        listContainer.addSubview(toastView)
        NSLayoutConstraint.activate([
            toastView.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
            toastView.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: -10),
            toastView.leadingAnchor.constraint(greaterThanOrEqualTo: listContainer.leadingAnchor, constant: 12),
            toastView.trailingAnchor.constraint(lessThanOrEqualTo: listContainer.trailingAnchor, constant: -12),
        ])

        // 底部输入区（DESIGN.md §3.6）：内嵌面 + 1px 描边；聚焦时描边转品牌色。
        composerBox.translatesAutoresizingMaskIntoConstraints = false

        inputField.translatesAutoresizingMaskIntoConstraints = false
        composerHintLabel.translatesAutoresizingMaskIntoConstraints = false
        inputField.isBordered = false
        inputField.drawsBackground = false
        inputField.focusRingType = .none
        inputField.font = DocketTheme.inputFont
        inputField.textColor = DocketTheme.textPrimary
        inputField.placeholderAttributedString = NSAttributedString(
            string: "添加任务，如：明天下午3点 开会",
            attributes: [.foregroundColor: DocketTheme.textTertiary, .font: DocketTheme.inputFont]
        )
        inputField.delegate = self
        inputField.target = self
        inputField.action = #selector(submit)
        composerHintLabel.font = DocketTheme.hintFont
        composerHintLabel.maximumNumberOfLines = 2
        composerHintLabel.lineBreakMode = .byWordWrapping
        composerHintLabel.isHidden = true
        composerBox.addSubview(inputField)
        composerBox.addSubview(composerHintLabel)
        NSLayoutConstraint.activate([
            inputField.topAnchor.constraint(equalTo: composerBox.topAnchor, constant: 9),
            inputField.leadingAnchor.constraint(equalTo: composerBox.leadingAnchor, constant: 12),
            inputField.trailingAnchor.constraint(equalTo: composerBox.trailingAnchor, constant: -12),
            inputField.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            composerHintLabel.topAnchor.constraint(equalTo: inputField.bottomAnchor, constant: 4),
            composerHintLabel.leadingAnchor.constraint(equalTo: composerBox.leadingAnchor, constant: 12),
            composerHintLabel.trailingAnchor.constraint(equalTo: composerBox.trailingAnchor, constant: -12),
            composerHintLabel.bottomAnchor.constraint(equalTo: composerBox.bottomAnchor, constant: -9),
        ])
        composerHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // 焦点态：输入框成为第一响应者时描边转品牌色（DESIGN.md §3.6、§5）。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(composerBeganEditing),
            name: NSControl.textDidBeginEditingNotification,
            object: inputField
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(composerEndedEditing),
            name: NSControl.textDidEndEditingNotification,
            object: inputField
        )

        let composerWrap = NSView()
        composerWrap.translatesAutoresizingMaskIntoConstraints = false
        composerWrap.addSubview(composerBox)
        NSLayoutConstraint.activate([
            composerBox.topAnchor.constraint(equalTo: composerWrap.topAnchor, constant: 10),
            composerBox.bottomAnchor.constraint(equalTo: composerWrap.bottomAnchor, constant: -15),
            composerBox.leadingAnchor.constraint(equalTo: composerWrap.leadingAnchor, constant: 10),
            composerBox.trailingAnchor.constraint(equalTo: composerWrap.trailingAnchor, constant: -10),
        ])

        let root = NSStackView(views: [header, toolbar, separator1, listContainer, separator2, composerWrap])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: container.topAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            // 垂直排列的每一块都显式铺满卡片宽度；否则无固有宽度的 composerWrap 会被压成最小宽度。
            header.widthAnchor.constraint(equalTo: root.widthAnchor),
            separator1.widthAnchor.constraint(equalTo: root.widthAnchor),
            toolbar.widthAnchor.constraint(equalTo: root.widthAnchor),
            listContainer.widthAnchor.constraint(equalTo: root.widthAnchor),
            separator2.widthAnchor.constraint(equalTo: root.widthAnchor),
            composerWrap.widthAnchor.constraint(equalTo: root.widthAnchor),
            separator1.heightAnchor.constraint(equalToConstant: 1),
            separator2.heightAnchor.constraint(equalToConstant: 1),
            toolbar.heightAnchor.constraint(equalToConstant: 28),
            composerWrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
        ])

        listContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        listContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        let minListHeight = listContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 150)
        minListHeight.priority = .required
        minListHeight.isActive = true

        // 右下角缩放手柄（叠加在最上层，热区略放大；系统边缘 resize 同时可用）。
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(resizeHandle, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            resizeHandle.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
            resizeHandle.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -1),
            resizeHandle.widthAnchor.constraint(equalToConstant: 26),
            resizeHandle.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    // MARK: - Sort & Lock

    @objc private func toggleLock() {
        let next = !UserDefaults.standard.bool(forKey: Self.lockKey)
        UserDefaults.standard.set(next, forKey: Self.lockKey)
        applyLockState()
    }

    /// 锁定后：背景不可拖动、缩放手柄隐藏；AppDelegate 同时关闭吸边。
    private func applyLockState() {
        let locked = UserDefaults.standard.bool(forKey: Self.lockKey)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        pinButton.image = NSImage(
            systemSymbolName: locked ? "pin.fill" : "pin",
            accessibilityDescription: locked ? "解锁位置" : "固定位置"
        )?.withSymbolConfiguration(config)
        pinButton.contentTintColor = locked ? DocketTheme.brand : DocketTheme.textTertiary
        pinButton.toolTip = locked ? "已固定，点击解锁拖动" : "固定窗口位置（锁定拖动与缩放）"
        view.window?.isMovableByWindowBackground = !locked
        resizeHandle.isHidden = locked
    }

    // MARK: - Data

    private func reloadRows() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        completedHeaderView = nil

        let active = viewModel.activeTasks
        let completed = viewModel.completedTasks
        searchField.isHidden = widthClass == .narrow
        templatePopup.isHidden = widthClass == .narrow || TaskTemplateStore.load().isEmpty
        refreshTemplateMenu()
        let attention = active.filter { $0.status == .waitingHuman || $0.status == .pendingReview }.count
        (NSApp.delegate as? AppDelegate)?.updateMenuBarBadge(count: attention)
        emptyStack.isHidden = !(active.isEmpty && completed.isEmpty)
        sortControl.select(viewModel.sort == .due ? 0 : 1)
        sortControl.isEnabled = !active.isEmpty
        detailController.refreshTimelineIfEditing()

        let dateText = Self.dateFormatter.string(from: Date())
        let pending = viewModel.pendingCount
        let showCount = pending > 0 && widthClass != .narrow
        subtitleLabel.stringValue = showCount ? "\(dateText) · \(pending) 项待办" : dateText

        Notifier.shared.reconcile(tasks: active)
        Notifier.shared.observeProgress(tasks: active)

        var lastGroupKey: String?
        for task in active {
            if viewModel.groupByProject {
                let key = (task.project?.isEmpty == false) ? task.project! : "__none__"
                if key != lastGroupKey {
                    rowsStack.addArrangedSubview(makeProjectGroupHeader(title: key == "__none__" ? "未归属项目" : "项目 · \(key)", count: active.filter { (($0.project?.isEmpty == false) ? $0.project! : "__none__") == key }.count))
                    lastGroupKey = key
                }
            }
            let row = TaskRowView(task: task, mode: .active, widthClass: widthClass)
            row.onToggle = { [weak self] in
                self?.viewModel.complete(id: task.id)
            }
            row.onDelete = { [weak self] in
                self?.viewModel.delete(id: task.id)
            }
            row.onSetPriority = { [weak self] priority in
                self?.viewModel.setPriority(id: task.id, priority: priority)
            }
            row.onDefer = { [weak self] interval in
                self?.viewModel.deferTask(id: task.id, by: interval)
            }
            row.onSetRecurrence = { [weak self] preset in
                guard let self else { return }
                if !self.viewModel.setRecurrence(id: task.id, preset: preset) {
                    self.showToast("先给任务设置到期时间，再开循环")
                }
            }
            row.onEditDetail = { [weak self] task, rect in
                self?.detailController.hidePreview()
                self?.detailController.showEditor(task: task, anchorScreenRect: rect)
            }
            row.onShowDetailPreview = { [weak self] task, point in
                self?.detailController.showPreview(task: task, at: point)
            }
            row.onHideDetailPreview = { [weak self] in
                self?.detailController.hidePreview()
            }
            row.onReply = { [weak self] task in
                self?.promptReply(for: task)
            }
            row.onSelect = { [weak self] task in
                self?.selectRow(task.id)
            }
            row.onAccept = { [weak self] task in
                self?.confirmAccept(task)
            }
            row.onReject = { [weak self] task in
                self?.promptReject(for: task)
            }
            row.onArchive = { [weak self] task in
                self?.viewModel.setArchived(id: task.id, archived: true)
                self?.showToast("已归档（可在设置/CLI --archived 查看）")
            }
            rowsStack.addArrangedSubview(row)
        }

        guard !completed.isEmpty else { return }

        let header = makeCompletedHeader(count: completed.count)
        rowsStack.addArrangedSubview(header)
        completedHeaderView = header

        guard completedExpanded else { return }

        let shown = showAllCompleted ? completed : Array(completed.prefix(10))
        for task in shown {
            let row = TaskRowView(task: task, mode: .completed, widthClass: widthClass)
            row.onReopen = { [weak self] in
                self?.reopenCompleted(task)
            }
            row.onShowProof = { [weak self] path in
                self?.showProof(path: path)
            }
            row.onCopyPath = { [weak self] path in
                self?.copyProofPath(path: path)
            }
            row.onReply = { [weak self] task in
                self?.promptReply(for: task)
            }
            rowsStack.addArrangedSubview(row)
        }

        if !showAllCompleted && completed.count > 10 {
            rowsStack.addArrangedSubview(makeShowAllButton(total: completed.count))
        }
    }

    private func makeProjectGroupHeader(title: String, count: Int) -> NSView {
        let label = NSTextField(labelWithString: "\(title)（\(count)）")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = DocketTheme.textSecondary
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: wrap.centerYAnchor, constant: 1),
            label.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor, constant: -4),
        ])
        return wrap
    }

    private func makeCompletedHeader(count: Int) -> NSView {
        // 三档统一「已完成 N」+ chevron：v0.5 窄档只写「✓ N」且不带 symbol 时实测空白（#1010），
        // 这里不再按宽度分叉标题（DESIGN.md §3.5）。
        let title = "已完成 \(count)"
        let symbol: String? = completedExpanded ? "chevron.down" : "chevron.right"
        let attributed = NSAttributedString(
            string: title,
            attributes: [
                .font: DocketTheme.sectionFont,
                .foregroundColor: DocketTheme.textSecondary,
            ]
        )
        let view = ActionRowView(title: attributed, symbol: symbol, height: 28) { [weak self] in
            self?.toggleCompleted()
        }
        view.toolTip = completedExpanded ? "收起已完成" : "展开已完成"

        // 在 header 内部顶部画 1px 分隔线，与活动区形成层次，不额外增加 arrangedSubview。
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let line = makeSeparator()
        wrap.addSubview(line)
        wrap.addSubview(view)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 37),
            line.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 4),
            line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 12),
            line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -12),
            line.heightAnchor.constraint(equalToConstant: 1),
            view.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 9),
            view.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    private func makeShowAllButton(total: Int) -> NSView {
        let attributed = NSAttributedString(
            string: "查看全部 (\(total))",
            attributes: [
                .font: DocketTheme.sectionFont,
                .foregroundColor: DocketTheme.textSecondary,
            ]
        )
        let view = ActionRowView(title: attributed, symbol: nil, height: 28) { [weak self] in
            self?.showAllCompletedTapped()
        }
        view.toolTip = "临时展开全部已完成（不跨重启）"
        return view
    }

    @objc private func toggleCompleted() {
        completedExpanded.toggle()
        if !completedExpanded { showAllCompleted = false }
        UserDefaults.standard.set(completedExpanded, forKey: Self.completedExpandedKey)
        reloadRows()
    }

    @objc private func showAllCompletedTapped() {
        showAllCompleted = true
        reloadRows()
    }

    private func reopenCompleted(_ task: DocketTask) {
        if viewModel.reopen(id: task.id) {
            showToast("已重新打开")
        } else {
            showToast("重新打开失败，任务状态可能已变化")
        }
    }

    private func showProof(path: String) {
        let state = ProofPathState(path: path)
        switch state {
        case .file(let url):
            ProofPreviewController.shared.preview(url)
        case .missing, .directory:
            showToast(state.toast)
        }
    }

    private func copyProofPath(path: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        showToast("已复制路径")
    }

    /// v1.0.1：待验收 → 验收通过（done）。
    private func confirmAccept(_ task: DocketTask) {
        let alert = NSAlert()
        alert.messageText = "验收通过 · \(task.title)"
        alert.informativeText = "通过后任务进入已完成，凭证与事件记录保留。"
        alert.addButton(withTitle: "验收通过")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if viewModel.accept(id: task.id) {
            showToast("已验收通过")
        } else {
            showToast("验收失败，任务状态可能已变化")
        }
    }

    /// v1.0.1：待验收 → 退回重做（回 due 并写退回原因）。
    private func promptReject(for task: DocketTask) {
        let alert = NSAlert()
        alert.messageText = "退回重做 · \(task.title)"
        alert.informativeText = "退回后任务回到待认领（due），原因会写入事件，由 Agent 重新认领修改。"
        alert.addButton(withTitle: "退回")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "写明退回原因…"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let reason = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            showToast("请写明退回原因")
            return
        }
        if viewModel.reject(id: task.id, reason: reason) {
            showToast("已退回重做")
        } else {
            showToast("退回失败，任务状态可能已变化")
        }
    }

    /// v0.9.2：卡片回一句（写 task_events kind=comment；不改任务状态，不发给 Agent）。
    /// v1.3.x：单击选中高亮（单选）。
    private var selectedTaskID: String?
    private func selectRow(_ id: String) {
        selectedTaskID = id
        for v in rowsStack.arrangedSubviews {
            if let r = v as? TaskRowView {
                r.isSelected = (r.taskID == id)
            }
        }
    }

    /// v1.3.x：详情面板全字段保存（标题/时间/循环/优先级/标签/项目）。
    private func applyFields(id: String, fields: TaskEditFields) {
        let title = fields.title
        if !title.isEmpty {
            viewModel.setTitle(id: id, title: title)
        }
        viewModel.setDueAt(id: id, dueAt: fields.dueAt)
        // 循环依赖到期日；先设时间再设循环。
        let preset = fields.dueAt == nil ? .none : fields.recurrence
        _ = viewModel.setRecurrence(id: id, preset: preset)
        viewModel.setPriority(id: id, priority: fields.priority)
        viewModel.setTags(id: id, tags: fields.tags)
        viewModel.setProject(id: id, project: fields.project)
        // 字段即时保存（静默）；卡片随 reload 实时刷新，不再逐次弹 toast。
    }

    private func promptReply(for task: DocketTask) {
        let alert = NSAlert()
        alert.messageText = "回一句 · \(task.title)"
        alert.informativeText = "只作为补充记录（comment），不会改变任务状态，也不会发给 Agent。"
        alert.addButton(withTitle: "记下")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "写一句…"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            showToast("先写点内容")
            return
        }
        if viewModel.addComment(id: task.id, text: text) {
            showToast("已记一句")
        }
    }

    @objc private func searchChanged() {
        viewModel.searchQuery = searchField.stringValue
    }

    private func refreshTemplateMenu() {
        templatePopup.removeAllItems()
        templatePopup.addItem(withTitle: "")
        for tpl in TaskTemplateStore.load() {
            let title = tpl.id + (tpl.titlePrefix.map { " · \($0)" } ?? "")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = tpl.id
            templatePopup.menu?.addItem(item)
        }
    }

    @objc private func templateChosen() {
        guard let id = templatePopup.selectedItem?.representedObject as? String else { return }
        inputField.stringValue = "/\(id) "
        view.window?.makeFirstResponder(inputField)
    }

    private func showToast(_ text: String) {
        toastWorkItem?.cancel()
        toastView.present(text)
        let work = DispatchWorkItem { [weak self] in
            self?.toastView.dismiss()
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    /// 菜单栏「查看历史」：展开已完成区并把 header 滚到完整可见。
    func revealHistory() {
        guard viewModel.completedCount > 0 else {
            showToast("暂无已完成任务")
            return
        }
        completedExpanded = true
        UserDefaults.standard.set(true, forKey: Self.completedExpandedKey)
        viewModel.reload()
        reloadRows()
        DispatchQueue.main.async { [weak self] in
            guard let self, let header = self.completedHeaderView, let doc = self.scrollView.documentView else { return }
            self.view.layoutSubtreeIfNeeded()
            let rect = header.convert(header.bounds, to: doc)
            doc.scrollToVisible(rect)
        }
    }

    // MARK: - Input

    @objc private func submit() {
        let outcome = viewModel.add(title: inputField.stringValue)
        if let error = outcome.error {
            showComposerHint(error, isError: true)
            return
        }
        if let notice = outcome.notice {
            showComposerHint(notice, isError: false)
        } else {
            hideComposerHint()
        }
        inputField.stringValue = ""
        view.window?.makeFirstResponder(inputField)
    }

    private func showComposerHint(_ text: String, isError: Bool) {
        composerHintLabel.stringValue = text
        composerHintLabel.textColor = isError ? DocketTheme.p0 : DocketTheme.p1
        composerHintLabel.isHidden = false
        composerHintTimer?.invalidate()
        // 非错误 notice（默认时间/顺延等）数秒后自动消失，避免单次发布后一直停留。
        if !isError {
            composerHintTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: false) { [weak self] _ in
                self?.hideComposerHint()
            }
        }
    }

    private func hideComposerHint() {
        composerHintTimer?.invalidate()
        composerHintTimer = nil
        composerHintLabel.isHidden = true
        composerHintLabel.stringValue = ""
    }

    @objc private func composerBeganEditing() {
        composerBox.isFocused = true
    }

    @objc private func composerEndedEditing() {
        composerBox.isFocused = false
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === searchField {
            viewModel.searchQuery = field.stringValue
            return
        }
        if !composerHintLabel.isHidden, composerHintLabel.textColor == DocketTheme.p0 {
            hideComposerHint()
        }
    }

    func focusComposer() {
        view.window?.makeFirstResponder(inputField)
    }

    /// Esc 结束编辑并请求沉底；降层由 AppDelegate 统一处理。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            view.window?.makeFirstResponder(nil)
            onRequestDismiss?()
            return true
        }
        return false
    }
}

/// 右下角拖拽缩放手柄：保持窗口顶边、左边不动，向右下拖动改变宽高。
final class ResizeHandleView: NSView {
    private var startMouse: NSPoint = .zero
    private var startFrame: NSRect = .zero

    // 关键：返回 false，禁止“拖动背景移动窗口”机制接管手柄事件，
    // 否则 mouseDragged 不触发，表现为拖右下角没有反应。
    override var mouseDownCanMoveWindow: Bool { false }

    /// 西窗常态在桌面层，App 非激活时首击默认会被系统吞掉；
    /// 显式接收首击，保证切到别的 App 后回来第一下就能拖。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 仅当 DOCKET_RESIZE_DEBUG=1 时写入 ~/Library/Logs/Docket/resize-debug.log。
    private static func debugLog(_ text: String) {
        guard ProcessInfo.processInfo.environment["DOCKET_RESIZE_DEBUG"] == "1" else { return }
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Docket", isDirectory: true)
        let url = dir.appendingPathComponent("resize-debug.log")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = NSImage(
            systemSymbolName: "arrow.down.right",
            accessibilityDescription: "拖拽调整卡片大小"
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        imageView.contentTintColor = DocketTheme.textTertiary
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startFrame = window?.frame ?? .zero
        Self.debugLog("mouseDown frame=\(NSStringFromRect(startFrame))")
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startMouse.x
        let dy = current.y - startMouse.y

        let width = min(max(startFrame.width + dx, PanelGeometry.minSize.width), PanelGeometry.maxSize.width)
        let height = min(max(startFrame.height - dy, PanelGeometry.minSize.height), PanelGeometry.maxSize.height)

        var frame = startFrame
        frame.size = NSSize(width: width, height: height)
        // 顶边固定：macOS 坐标原点在左下，高度变化时反推 origin.y。
        frame.origin.y = startFrame.maxY - height

        // 根因修复：contentViewController 的 preferredContentSize 会锁死内容尺寸，
        // 必须先同步它，再 setFrame；否则 setFrame 的 size 会当场被 AppKit 弹回。
        let size = frame.size
        window.contentViewController?.preferredContentSize = size
        window.setFrame(frame, display: true)
        Self.debugLog("drag target=\(NSStringFromSize(size)) actual=\(NSStringFromRect(window.frame))")
    }

    override func mouseUp(with event: NSEvent) {
        if let window {
            let size = window.frame.size
            window.contentViewController?.preferredContentSize = size
            PanelGeometry.save(size)
            Self.debugLog("mouseUp saved=\(NSStringFromSize(size))")
        }
    }
}

/// 可点击的分区标题/入口行：点击整行触发，左对齐，不依赖 NSButton 的标题排版。
final class ActionRowView: NSView {
    private let onClick: () -> Void
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let hoverView = HoverBackgroundView()
    private var trackingArea: NSTrackingArea?

    init(title: NSAttributedString, symbol: String?, height: CGFloat, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true

        hoverView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hoverView)
        NSLayoutConstraint.activate([
            hoverView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            hoverView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            hoverView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])

        label.translatesAutoresizingMaskIntoConstraints = false
        label.attributedStringValue = title
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)

        if let symbol {
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            iconView.contentTintColor = DocketTheme.textTertiary
            addSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 10),
                iconView.heightAnchor.constraint(equalToConstant: 10),
                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            ])
        } else {
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12).isActive = true
        }
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        hoverView.setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        hoverView.setHovered(false)
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

/// 行悬停柔底：8pt 圆角 + `surfaceInset`；透明度过渡可被打断（DESIGN.md §2.2）。
final class HoverBackgroundView: NSView {
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.chipRadius
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: effectiveAppearance)
    }

    func setHovered(_ hovered: Bool, animated: Bool = true) {
        guard hovered != self.hovered else { return }
        self.hovered = hovered
        let target: CGFloat = hovered ? 1 : 0
        if animated && !DocketTheme.reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = DocketTheme.Motion.quick
                ctx.timingFunction = DocketTheme.Motion.easeOut
                self.animator().alphaValue = target
            }
        } else {
            alphaValue = target
        }
    }
}

/// 输入框容器：内嵌面 + 1px 描边；聚焦时描边转品牌色（DESIGN.md §3.6）。
final class RoundedFieldView: NSView {
    var isFocused = false {
        didSet {
            guard isFocused != oldValue else { return }
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.fieldRadius
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: effectiveAppearance)
        layer?.borderWidth = 1
        layer?.borderColor = DocketTheme.cg(isFocused ? DocketTheme.brand : DocketTheme.border, appearance: effectiveAppearance)
    }

    func refreshAppearance() {
        needsDisplay = true
    }
}

/// 轻提示条：贴在列表底部，用于“已重新打开 / 已复制路径 / 凭证文件缺失”等短反馈。
/// 入场 opacity + 6pt 位移 200ms ease-out；离场 160ms；可被新 Toast 打断（DESIGN.md §2.2、§3.8）。
final class ToastView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var isShowing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.opacity = 0
        layer?.cornerRadius = DocketTheme.chipRadius
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = DocketTheme.toastFont
        label.alignment = .center
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = DocketTheme.cg(isDark ? DocketTheme.toastFillDark : DocketTheme.toastFillLight, appearance: effectiveAppearance)
        layer?.borderWidth = 1
        layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
        label.textColor = isDark ? DocketTheme.toastTextOnDark : DocketTheme.toastTextOnLight
    }

    func refreshAppearance() {
        needsDisplay = true
    }

    func setText(_ text: String) {
        label.stringValue = text
        needsLayout = true
    }

    /// 展示：首次出现播放入场；已在屏上则直接换字（不重播），随后计时器负责离场。
    func present(_ text: String) {
        setText(text)
        isHidden = false
        needsDisplay = true
        let wasShowing = isShowing
        isShowing = true
        guard !wasShowing else { return }
        layer?.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = DocketTheme.Motion.standard
        fade.timingFunction = DocketTheme.Motion.easeOut
        fade.isRemovedOnCompletion = true
        layer?.opacity = 1
        layer?.add(fade, forKey: "toast.fade")
        if !DocketTheme.reduceMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = -6
            slide.toValue = 0
            slide.duration = DocketTheme.Motion.standard
            slide.timingFunction = DocketTheme.Motion.easeOut
            layer?.add(slide, forKey: "toast.slide")
        }
    }

    func dismiss() {
        guard isShowing else { return }
        isShowing = false
        guard let layer else {
            isHidden = true
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = 0
        fade.duration = DocketTheme.Motion.quick
        fade.timingFunction = DocketTheme.Motion.easeOut
        fade.isRemovedOnCompletion = true
        layer.opacity = 0
        layer.add(fade, forKey: "toast.fade")
        if !DocketTheme.reduceMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = (layer.presentation()?.transform).map { CATransform3DGetAffineTransform($0).ty } ?? 0
            slide.toValue = -4
            slide.duration = DocketTheme.Motion.quick
            slide.timingFunction = DocketTheme.Motion.easeOut
            layer.add(slide, forKey: "toast.slide")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DocketTheme.Motion.quick + 0.02) { [weak self] in
            guard let self, !self.isShowing else { return }
            self.isHidden = true
        }
    }
}

/// 从上往下排列的文档视图。
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}


/// 图标按钮按压反馈：按下当帧透明度降到 0.72，松开 100ms 恢复（DESIGN.md §2.2）。
/// 不改图层变换，避免 AppKit 视图层锚点在不同父视图翻转下偏移。
class PressFeedbackButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        let rest = alphaValue
        if DocketTheme.reduceMotion {
            alphaValue = 0.72
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = DocketTheme.Motion.instant
                ctx.timingFunction = DocketTheme.Motion.easeOut
                self.animator().alphaValue = 0.72
            }
        }
        super.mouseDown(with: event)
        if DocketTheme.reduceMotion {
            alphaValue = rest
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = DocketTheme.Motion.quick
                ctx.timingFunction = DocketTheme.Motion.easeOut
                self.animator().alphaValue = rest
            }
        }
    }
}
