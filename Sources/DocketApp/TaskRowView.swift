import AppKit
import DocketCore

/// 卡片宽度档位（与 B-R01 断点对齐）：窄 ≤330 / 中 331–430 / 宽 ≥431。
enum CardWidthClass {
    case narrow
    case medium
    case wide

    static func from(width: CGFloat) -> CardWidthClass {
        if width <= 330 { return .narrow }
        if width <= 430 { return .medium }
        return .wide
    }
}

/// 任务行的时间状态语义：决定时间文案与颜色。
enum DueTone {
    case normal
    case secondary
    case urgent
    case soon
    case running
    case failed
    case lost
    case done

    var color: NSColor {
        switch self {
        case .normal: return DocketTheme.textPrimary
        case .secondary: return DocketTheme.textSecondary
        case .urgent: return DocketTheme.p0
        case .soon: return DocketTheme.p1
        case .running: return DocketTheme.running
        case .failed: return DocketTheme.p0
        case .lost: return DocketTheme.lost
        case .done: return DocketTheme.textTertiary
        }
    }
}

enum DuePresentation {
    static let soonWindow: TimeInterval = 30 * 60
    /// 失联阈值：心跳超过 15 分钟只提示，不自动重派、不改回 pending。
    static let lostThreshold: TimeInterval = 15 * 60

    static func isLost(_ task: DocketTask, now: Date = Date()) -> Bool {
        guard task.status == .running else { return false }
        let last = task.heartbeatAt ?? task.updatedAt
        return now.timeIntervalSince(last) > lostThreshold
    }

    /// 根据任务状态与当前时间生成时间行文案/语气。无 due 且无运行态时返回 nil。
    static func evaluate(_ task: DocketTask, now: Date = Date()) -> (text: String, tone: DueTone)? {
        // v0.7：Agent 任务不再显示泛称「agent」，一律署具体名字（认领人优先，其次指派人；都没有才「待指派」）。
        let signer = task.claimedBy ?? task.assignee
        let prefix: String = task.kind == .agent ? "\(signer ?? "待指派") · " : ""

        switch task.status {
        case .running:
            let who = task.claimedBy ?? task.assignee ?? "待指派"
            if isLost(task, now: now) {
                let last = task.heartbeatAt ?? task.updatedAt
                return ("失联 \(durationText(now.timeIntervalSince(last))) · \(who)", .lost)
            }
            if let due = task.dueAt {
                return ("执行中 · \(who) · \(relativeOrClock(due, now: now))", .running)
            }
            return ("执行中 · \(who)", .running)
        case .waitingHuman:
            let who = task.waitingBy ?? task.claimedBy ?? task.assignee ?? "Agent"
            return ("等人回答 · \(who) 等你拍板", .soon)
        case .pendingReview:
            let who = task.completedBy.flatMap { $0 == "agent" ? (task.claimedBy ?? task.assignee) : $0 } ?? task.assignee ?? "Agent"
            return ("待验收 · \(who) 已提交", .soon)
        case .failed:
            let who = task.claimedBy ?? task.assignee ?? "待指派"
            if let due = task.dueAt {
                return ("失败 · \(who) · \(clockText(due))", .failed)
            }
            return ("失败 · \(who)", .failed)
        case .skipped:
            if let due = task.dueAt {
                return (prefix + "已跳过 · \(clockText(due))", .secondary)
            }
            return (prefix + "已跳过", .secondary)
        case .done:
            guard let due = task.dueAt else { return nil }
            return (prefix + clockText(due), .done)
        case .pending, .due:
            guard let due = task.dueAt else { return nil }
            if due < now {
                return (prefix + "已超时 \(overdueText(from: due, to: now))", .urgent)
            }
            let remaining = due.timeIntervalSince(now)
            if remaining <= soonWindow {
                return (prefix + "\(remainingText(remaining))后 · \(clockText(due))", .soon)
            }
            return (prefix + relativeOrClock(due, now: now), .normal)
        }
    }

    static func priorityColor(_ priority: Int) -> NSColor {
        DocketTheme.priority(priority)
    }

    static func priorityName(_ priority: Int) -> String {
        switch priority {
        case 0: return "P0 紧急"
        case 1: return "P1 重要"
        case 2: return "P2 常规"
        default: return "P3 无"
        }
    }

    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func clockText(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今天 \(hmFormatter.string(from: date))" }
        if cal.isDateInTomorrow(date) { return "明天 \(hmFormatter.string(from: date))" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    private static func relativeOrClock(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今天 \(hmFormatter.string(from: date))" }
        if cal.isDateInTomorrow(date) { return "明天 \(hmFormatter.string(from: date))" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    private static func overdueText(from past: Date, to now: Date) -> String {
        durationText(now.timeIntervalSince(past))
    }

    private static func remainingText(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval / 60))
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时" }
        return "\(hours / 24) 天"
    }

    private static func durationText(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval / 60))
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时" }
        return "\(hours / 24) 天"
    }
}

/// 凭证路径状态：普通文件可预览；缺失/目录明确降级提示。
enum ProofPathState {
    case file(URL)
    case missing
    case directory

    init(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) {
            if isDir.boolValue {
                self = .directory
            } else {
                self = .file(URL(fileURLWithPath: expanded))
            }
        } else {
            self = .missing
        }
    }

    var isPreviewable: Bool {
        if case .file = self { return true }
        return false
    }

    var toolTip: String {
        switch self {
        case .file: return "查看凭证"
        case .missing: return "凭证文件缺失"
        case .directory: return "凭证不是普通文件"
        }
    }

    var menuTitle: String {
        switch self {
        case .file: return "查看凭证"
        case .missing: return "查看凭证（凭证文件缺失）"
        case .directory: return "查看凭证（不是普通文件）"
        }
    }

    var toast: String {
        switch self {
        case .file: return ""
        case .missing: return "凭证文件缺失"
        case .directory: return "凭证不可预览：不是普通文件"
        }
    }
}

/// 清单中的一行：优先级圆圈 + 标题（+ 状态时间/执行进度）+ 凭证/顺延/删除等操作。
/// active：活动任务；completed：已完成历史（done/skipped）。
final class TaskRowView: NSView {
    enum Mode {
        case active
        case completed
    }

    var onToggle: (() -> Void)?
    var onDelete: (() -> Void)?
    var onSetPriority: ((Int) -> Void)?
    var onDefer: ((TimeInterval) -> Void)?
    var onReopen: (() -> Void)?
    var onShowProof: ((String) -> Void)?
    var onCopyPath: ((String) -> Void)?
    /// v0.7：右键「循环」四档。
    var onSetRecurrence: ((RecurrencePreset) -> Void)?
    /// v0.7：右键「查看任务详情…」打开可编辑详情框（参数：任务、行在屏幕上的矩形）。
    var onEditDetail: ((DocketTask, NSRect) -> Void)?
    /// v1.3.x：单击行选中高亮。
    var onSelect: ((DocketTask) -> Void)?
    /// v0.7：悬停标题 2 秒后在鼠标右下展开只读详情（参数：任务、鼠标屏幕坐标）。
    var onShowDetailPreview: ((DocketTask, NSPoint) -> Void)?
    var onHideDetailPreview: (() -> Void)?
    /// v0.9.2：右键「回一句…」写入 task_events(comment)，不改任务状态。
    var onReply: ((DocketTask) -> Void)?
    /// v1.0.1：待验收卡片的右键「验收通过 / 退回重做…」。
    var onAccept: ((DocketTask) -> Void)?
    var onReject: ((DocketTask) -> Void)?
    // v1.2：归档
    var onArchive: ((DocketTask) -> Void)?

    private var task: DocketTask?
    /// 供选中态判断的行任务 ID。
    var taskID: String? { task?.id }
    private var mode: Mode = .active
    private var widthClass: CardWidthClass = .medium
    private var isHovering = false

    private let checkButton = NSButton()
    private let selectedView = NSView()
    private let selectedBar = NSView()
    private let hoverView = HoverBackgroundView()
    var isSelected = false { didSet { updateSelected() } }
    private let titleLabel = NSTextField(labelWithString: "")
    private let dueLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private let actionsStack = NSStackView()
    private let proofButton = PressFeedbackButton()
    private let deferButton = PressFeedbackButton()
    private let deleteButton = PressFeedbackButton()
    private var trackingArea: NSTrackingArea?
    /// 悬停标题 2 秒才弹详情（DESIGN 交互：停留超过 2s 展开，挪开隐藏）。
    private var hoverDetailTimer: Timer?
    private static let hoverDetailDelay: TimeInterval = 2.0

    /// 顺延可选项：30 分钟 / 1 小时 / 1 天。
    private let deferOptions: [(title: String, interval: TimeInterval)] = [
        ("顺延 30 分钟", 30 * 60),
        ("顺延 1 小时", 60 * 60),
        ("顺延 1 天", 24 * 60 * 60),
    ]

    init(task: DocketTask, mode: Mode = .active, widthClass: CardWidthClass = .medium) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
        configure(with: task, mode: mode, widthClass: widthClass)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(externalAppDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 文本标签不拦截右键：命中非按钮子视图时统一由行视图处理菜单，
    /// 按钮（圆圈、凭证、顺延、删除）保持各自的点击行为。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit == nil { return nil }
        if hit is NSButton { return hit }
        return self
    }

    private func setup() {
        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.isBordered = false
        checkButton.setButtonType(.momentaryChange)
        checkButton.target = self
        checkButton.action = #selector(checkTapped)

        // 选中高亮（DESIGN.md 清单交互重构）：brandSoft 底 + 左 brand 竖条
        selectedView.translatesAutoresizingMaskIntoConstraints = false
        selectedView.wantsLayer = true
        selectedView.layer?.cornerRadius = DocketTheme.chipRadius
        selectedView.alphaValue = 0
        selectedBar.translatesAutoresizingMaskIntoConstraints = false
        selectedBar.wantsLayer = true
        selectedBar.layer?.cornerRadius = 1.5
        selectedBar.alphaValue = 0

        // 悬停柔底（DESIGN.md §3.4）：8pt 圆角 surfaceInset
        hoverView.translatesAutoresizingMaskIntoConstraints = false

        // 层序：底 = 选中底，中 = 悬停柔底，顶 = 左竖条
        addSubview(selectedView)
        addSubview(hoverView)
        addSubview(selectedBar)
        NSLayoutConstraint.activate([
            selectedView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            selectedView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            selectedView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            selectedView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            selectedBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            selectedBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            selectedBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            selectedBar.widthAnchor.constraint(equalToConstant: 3),
            hoverView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            hoverView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            hoverView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
        addSubview(checkButton)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = DocketTheme.titleFont
        titleLabel.maximumNumberOfLines = 3
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.cell?.wraps = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dueLabel.translatesAutoresizingMaskIntoConstraints = false
        dueLabel.font = DocketTheme.dueFont
        dueLabel.textColor = DocketTheme.textTertiary
        dueLabel.maximumNumberOfLines = 1
        dueLabel.lineBreakMode = .byTruncatingTail
        dueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = DocketTheme.detailFont
        detailLabel.textColor = DocketTheme.textSecondary
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.isHidden = true

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(dueLabel)
        textStack.addArrangedSubview(detailLabel)
        addSubview(textStack)

        func configureIconButton(_ button: NSButton, symbol: String, description: String, tint: NSColor, action: Selector) {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
            button.contentTintColor = tint
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.widthAnchor.constraint(equalToConstant: 18).isActive = true
            button.heightAnchor.constraint(equalToConstant: 18).isActive = true
            button.isHidden = true
        }

        configureIconButton(proofButton, symbol: "doc.text", description: "查看凭证", tint: DocketTheme.textTertiary, action: #selector(proofTapped))
        configureIconButton(deferButton, symbol: "arrow.clockwise.circle", description: "顺延", tint: DocketTheme.textTertiary, action: #selector(deferTapped(_:)))
        configureIconButton(deleteButton, symbol: "xmark.circle.fill", description: "删除", tint: DocketTheme.textTertiary, action: #selector(deleteTapped))

        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 6
        actionsStack.addArrangedSubview(proofButton)
        actionsStack.addArrangedSubview(deferButton)
        actionsStack.addArrangedSubview(deleteButton)
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)
        actionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(actionsStack)

        NSLayoutConstraint.activate([
            checkButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DocketTheme.rowLeading),
            checkButton.topAnchor.constraint(equalTo: topAnchor, constant: DocketTheme.rowVertical + 1),
            checkButton.widthAnchor.constraint(equalToConstant: 18),
            checkButton.heightAnchor.constraint(equalToConstant: 18),

            textStack.leadingAnchor.constraint(equalTo: checkButton.trailingAnchor, constant: 10),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: DocketTheme.rowVertical),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DocketTheme.rowVertical),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -8),

            actionsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DocketTheme.rowTrailing),
            actionsStack.centerYAnchor.constraint(equalTo: checkButton.centerYAnchor),
        ])
    }

    func configure(with task: DocketTask, mode: Mode, widthClass: CardWidthClass) {
        self.task = task
        self.mode = mode
        self.widthClass = widthClass
        cancelDetailPreview()

        // DESIGN.md §4：窄档标题单行截断，其余档位最多 3 行折行。
        switch widthClass {
        case .narrow:
            titleLabel.maximumNumberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.cell?.wraps = false
            titleLabel.cell?.truncatesLastVisibleLine = true
        default:
            titleLabel.maximumNumberOfLines = 3
            titleLabel.lineBreakMode = .byWordWrapping
            titleLabel.cell?.wraps = true
            titleLabel.cell?.truncatesLastVisibleLine = false
        }

        detailLabel.isHidden = true
        detailLabel.stringValue = ""

        switch mode {
        case .completed:
            configureCompleted(task)
        case .active:
            configureActive(task)
        }
        updateActionVisibility()
    }

    /// 仅刷新时间敏感文案（心跳失联/超时），不重建行。
    func refresh() {
        guard let task else { return }
        configure(with: task, mode: mode, widthClass: widthClass)
    }

    private func configureActive(_ task: DocketTask) {
        // 执行中：品牌色实心环 + 中心点（smallcircle.filled.circle），静态不呼吸（DESIGN.md §3.4）
        // 等人回答：问号环 + 警示色，置顶（v0.9.1）
        let isRunning = task.status == .running
        let isWaiting = task.status == .waitingHuman
        let isReview = task.status == .pendingReview
        checkButton.image = NSImage(
            systemSymbolName: isRunning ? "smallcircle.filled.circle" : ((isWaiting || isReview) ? (isReview ? "checkmark.circle" : "questionmark.circle") : "circle"),
            accessibilityDescription: "完成"
        )
        checkButton.contentTintColor = isRunning
            ? DocketTheme.brand
            : ((isWaiting || isReview) ? DocketTheme.p1 : DuePresentation.priorityColor(task.priority))

        titleLabel.attributedStringValue = NSAttributedString(
            string: task.title,
            attributes: [
                .foregroundColor: DocketTheme.textPrimary,
                .font: DocketTheme.titleFont,
            ]
        )

        if let presentation = DuePresentation.evaluate(task) {
            dueLabel.isHidden = false
            dueLabel.stringValue = presentation.text
            dueLabel.textColor = presentation.tone.color
        } else {
            dueLabel.isHidden = true
            dueLabel.stringValue = ""
        }

        var detailParts: [String] = []
        switch task.status {
        case .running:
            if let pct = task.progressPct { detailParts.append("自报 \(pct)%") }
            if let note = task.progressNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                detailParts.append(note)
            }
        case .failed:
            if let note = task.progressNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                detailParts.append(note)
            }
        case .waitingHuman:
            // 时间行已写「等人回答 · @x 等你拍板」，详情行只放问题摘要，不重复。
            if let q = task.waitingQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                let oneLine = q.replacingOccurrences(of: "\n", with: " ")
                detailParts.append("问题：" + (oneLine.count > 56 ? String(oneLine.prefix(56)) + "…" : oneLine))
            }
        case .pendingReview:
            detailParts.append("右键可验收或退回")
            if let path = task.outputPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                detailParts.append("凭证：" + (path as NSString).lastPathComponent)
            }
        default:
            // 待办 / 到点：验收口径优先，其次把给 Agent 的指令（prompt）亮在卡片上
            if task.isOverdueUnclaimed {
                detailParts.append("⚠ 未唤醒")
            } else if task.kind == .agent && task.dueAt != nil && task.nativeBound {
                detailParts.append("原生定时：已绑定")
            }
            if let acc = task.acceptance?.trimmingCharacters(in: .whitespacesAndNewlines), !acc.isEmpty {
                let oneLine = acc.replacingOccurrences(of: "\n", with: " ")
                detailParts.append("验收：" + (oneLine.count > 56 ? String(oneLine.prefix(56)) + "…" : oneLine))
            }
            if let prompt = task.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
                let oneLine = prompt.replacingOccurrences(of: "\n", with: " ")
                detailParts.append("指令：" + (oneLine.count > 56 ? String(oneLine.prefix(56)) + "…" : oneLine))
            }
        }
        if let p = task.project?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            detailParts.append("项目:" + p)
        }
        if !task.tags.isEmpty {
            detailParts.append(task.tags.map { "#" + $0 }.joined(separator: " "))
        }
        // v1.0.3：窄卡详情退化为最近一条时间线摘要（单行，最多 18 字）；宽档继续显示完整详情 + 事件气泡。
        var narrowSummary = false
        if widthClass == .narrow {
            if let summary = timelineText(for: task, maxLength: 18),
               !(task.status == .waitingHuman && task.latestEventKind == "ask") {
                detailParts = [summary]
                narrowSummary = true
            } else {
                detailParts = []
            }
        }
        // v0.9.2：最近一条事件气泡（含卡片回一句 / 验收 / 退回 / 提交 / 租约回池）；等人回答的 ask 已由问题行展示，不重复。
        if widthClass != .narrow, let bubble = bubbleText(for: task),
           !(task.status == .waitingHuman && task.latestEventKind == "ask") {
            detailParts.insert(bubble, at: 0)
        }
        // 窄档只显示单行时间线摘要；宽档显示完整详情行。
        if !detailParts.isEmpty && (widthClass != .narrow || narrowSummary) {
            detailLabel.stringValue = detailParts.joined(separator: " · ")
            let bubbleIsReject = task.latestEventKind == "reject"
            let bubbleIsLease = task.latestEventKind == "lease_expired"
            detailLabel.textColor = (task.status == .failed || bubbleIsReject)
                ? DocketTheme.p0
                : ((task.status == .waitingHuman || task.status == .pendingReview || bubbleIsLease) ? DocketTheme.p1 : DocketTheme.textSecondary)
            detailLabel.isHidden = false
        }
    }

    private func bubbleText(for task: DocketTask, maxLength: Int = 44) -> String? {
        guard let raw = task.latestEventText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let oneLine = raw.replacingOccurrences(of: "\n", with: " ")
        let short = oneLine.count > maxLength ? String(oneLine.prefix(maxLength)) + "…" : oneLine
        switch task.latestEventKind {
        case "reject": return "↩︎ 退回：" + short
        case "accept": return "✓ 验收：" + short
        case "answer": return "💬 回复：" + short
        case "ask": return "❓ 提问：" + short
        case "lease_expired": return "♻️ 回池：" + short
        case "submit": return "📝 提交：" + short
        case "comment": return "💬 " + short
        default: return nil
        }
    }

    /// v1.0.3：时间线事件摘要（窄卡退化为单行；详情面板显示完整时间线）。
    private func timelineText(for task: DocketTask, maxLength: Int) -> String? {
        guard let raw = task.latestEventText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let oneLine = raw.replacingOccurrences(of: "\n", with: " ")
        let short = oneLine.count > maxLength ? String(oneLine.prefix(maxLength)) + "…" : oneLine
        switch task.latestEventKind {
        case "created": return "＋ 建单：" + short
        case "native_bind": return "⏰ 绑定：" + short
        case "native_unbind": return "⏰ 解绑：" + short
        case "wake": return "🔔 唤醒：" + short
        case "claim": return "🙋 认领：" + short
        case "progress": return "📈 进度：" + short
        case "done": return "✅ 完成：" + short
        case "failed": return "⚠ 失败：" + short
        case "retry": return "↻ 重试：" + short
        case "reopen": return "↺ 重开：" + short
        case "reject": return "↩︎ 退回：" + short
        case "accept": return "✓ 验收：" + short
        case "answer": return "💬 回复：" + short
        case "ask": return "❓ 提问：" + short
        case "lease_expired": return "♻️ 回池：" + short
        case "submit": return "📝 提交：" + short
        case "comment": return "💬 回一句：" + short
        default: return "💬 " + short
        }
    }

    private func configureCompleted(_ task: DocketTask) {
        let done = task.status == .done
        checkButton.image = NSImage(
            systemSymbolName: done ? "checkmark.circle.fill" : "minus.circle",
            accessibilityDescription: "重新打开"
        )
        checkButton.contentTintColor = done ? DocketTheme.textSecondary : DocketTheme.textTertiary

        let attributes: [NSAttributedString.Key: Any]
        if done {
            attributes = [
                .foregroundColor: DocketTheme.textSecondary,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: DocketTheme.textTertiary,
                .font: DocketTheme.titleFont,
            ]
        } else {
            attributes = [
                .foregroundColor: DocketTheme.textSecondary,
                .font: DocketTheme.titleFont,
            ]
        }
        titleLabel.attributedStringValue = NSAttributedString(string: task.title, attributes: attributes)

        // 窄档隐藏完成时间；中/宽档常驻。
        if widthClass == .narrow {
            dueLabel.isHidden = true
            dueLabel.stringValue = ""
        } else {
            let date = task.completedAt ?? task.updatedAt
            if done {
                let rawWho = task.completedBy ?? ""
                // done 记录里 --by agent 是泛称，展示时还原成具体署名人。
                let who: String
                if rawWho == "agent" {
                    who = task.claimedBy ?? task.assignee ?? "未署名"
                } else if rawWho == "manual" {
                    who = "人工"
                } else {
                    who = rawWho
                }
                dueLabel.stringValue = "\(DuePresentation.clockText(date)) 完成" + (who.isEmpty ? "" : " · \(who)")
            } else {
                dueLabel.stringValue = "已跳过 · \(DuePresentation.clockText(date))"
            }
            dueLabel.isHidden = false
            dueLabel.textColor = DocketTheme.textTertiary
        }

        let path = (task.outputPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if done && !path.isEmpty {
            let state = ProofPathState(path: path)
            proofButton.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: state.toolTip)
            proofButton.contentTintColor = state.isPreviewable ? DocketTheme.textSecondary : DocketTheme.textTertiary
            proofButton.toolTip = state.toolTip
        } else {
                proofButton.toolTip = nil
            }
        // v0.9.2：已完成/已跳过任务也显示最近一条事件气泡（验收/退回/回一句）。
        if widthClass != .narrow, let bubble = bubbleText(for: task, maxLength: 52) {
            detailLabel.stringValue = bubble
            detailLabel.textColor = task.latestEventKind == "reject" ? DocketTheme.p0 : DocketTheme.textSecondary
            detailLabel.isHidden = false
        }
    }

    private var hasProofEntry: Bool {
        guard mode == .completed, let task, task.status == .done else { return false }
        let path = (task.outputPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !path.isEmpty
    }

    private func updateActionVisibility() {
        switch mode {
        case .completed:
            deferButton.isHidden = true
            deleteButton.isHidden = true
            if hasProofEntry {
                switch widthClass {
                case .wide: proofButton.isHidden = false
                case .medium: proofButton.isHidden = !isHovering
                case .narrow: proofButton.isHidden = true
                }
            } else {
                proofButton.isHidden = true
            }
        case .active:
            proofButton.isHidden = true
            deleteButton.isHidden = !isHovering
            deferButton.isHidden = !isHovering
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseDown(with event: NSEvent) {
        guard let task else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            // 双击行 → 弹出任务详情（可编辑全字段）。
            let rectInWindow = convert(bounds, to: nil)
            let screenRect = window?.convertToScreen(rectInWindow) ?? .zero
            onEditDetail?(task, screenRect)
            return
        }
        // 单击 → 选中高亮。
        onSelect?(task)
        super.mouseDown(with: event)
    }

    private func updateSelected() {
        let target: CGFloat = isSelected ? 1 : 0
        selectedView.layer?.backgroundColor = DocketTheme.cg(DocketTheme.brandSoft, appearance: effectiveAppearance)
        selectedBar.layer?.backgroundColor = DocketTheme.cg(DocketTheme.brand, appearance: effectiveAppearance)
        if DocketTheme.reduceMotion {
            selectedView.alphaValue = target
            selectedBar.alphaValue = target
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = DocketTheme.Motion.quick
                ctx.timingFunction = DocketTheme.Motion.easeOut
                selectedView.animator().alphaValue = target
                selectedBar.animator().alphaValue = target
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        hoverView.setHovered(true)
        updateActionVisibility()
        scheduleDetailPreview()
        // 操作图标入场 160ms 淡入；宽档常驻图标不重播（DESIGN.md §2.2）
        guard !DocketTheme.reduceMotion else { return }
        for button in [proofButton, deferButton, deleteButton] where !button.isHidden && button.alphaValue == 1 {
            button.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = DocketTheme.Motion.quick
                ctx.timingFunction = DocketTheme.Motion.easeOut
                button.animator().alphaValue = 1
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        handlePointerExit()
    }

    /// 切到其他 App 时鼠标退出事件可能被系统切换吞掉，用前台应用切换通知补一次退出复位。
    @objc private func externalAppDidActivate(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        handlePointerExit()
    }

    private func handlePointerExit() {
        isHovering = false
        hoverView.setHovered(false)
        updateActionVisibility()
        cancelDetailPreview()
        for button in [proofButton, deferButton, deleteButton] {
            button.alphaValue = 1
        }
    }

    /// 悬停 2 秒后弹出详情预览；鼠标挪开（mouseExited）或刷新时取消。
    private func scheduleDetailPreview() {
        hoverDetailTimer?.invalidate()
        guard let task, let note = task.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return }
        let timer = Timer(timeInterval: Self.hoverDetailDelay, repeats: false) { [weak self] _ in
            guard let self, let task = self.task else { return }
            self.onShowDetailPreview?(task, NSEvent.mouseLocation)
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverDetailTimer = timer
    }

    private func cancelDetailPreview() {
        hoverDetailTimer?.invalidate()
        hoverDetailTimer = nil
        onHideDetailPreview?()
    }

    deinit {
        hoverDetailTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - 右键菜单

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let task else { return nil }

        if mode == .completed {
            let menu = NSMenu()
            // 关闭自动启用，确保“查看凭证”在缺失/目录状态下保持禁用。
            menu.autoenablesItems = false
            let reopenItem = NSMenuItem(
                title: "重新打开",
                action: #selector(reopenChosen),
                keyEquivalent: ""
            )
            reopenItem.target = self
            menu.addItem(reopenItem)

            let replyItem = NSMenuItem(
                title: "回一句…",
                action: #selector(replyChosen),
                keyEquivalent: ""
            )
            replyItem.target = self
            menu.addItem(replyItem)

            let path = (task.outputPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if task.status == .done && !path.isEmpty {
                menu.addItem(NSMenuItem.separator())
                let state = ProofPathState(path: path)
                let viewItem = NSMenuItem(
                    title: state.menuTitle,
                    action: #selector(proofMenuChosen),
                    keyEquivalent: ""
                )
                viewItem.target = self
                viewItem.isEnabled = state.isPreviewable
                menu.addItem(viewItem)

                let copyItem = NSMenuItem(
                    title: "复制路径",
                    action: #selector(copyPathChosen),
                    keyEquivalent: ""
                )
                copyItem.target = self
                menu.addItem(copyItem)
            }
            return menu
        }

        let menu = NSMenu()

        // v1.3.x：统一编辑入口（双击行或右键「编辑…」打开详情面板）。
        let editItem = NSMenuItem(title: "编辑…", action: #selector(editDetailChosen), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)
        menu.addItem(NSMenuItem.separator())

        // v1.0.1：待验收任务最先给「验收通过 / 退回重做…」。
        if task.status == .pendingReview {
            let acceptItem = NSMenuItem(title: "验收通过", action: #selector(acceptChosen), keyEquivalent: "")
            acceptItem.target = self
            menu.addItem(acceptItem)
            let rejectItem = NSMenuItem(title: "退回重做…", action: #selector(rejectChosen), keyEquivalent: "")
            rejectItem.target = self
            menu.addItem(rejectItem)
            menu.addItem(NSMenuItem.separator())
        }

        let priorityItem = NSMenuItem(title: "优先级", action: nil, keyEquivalent: "")
        let priorityMenu = NSMenu()
        for p in 0...3 {
            let item = NSMenuItem(
                title: DuePresentation.priorityName(p),
                action: #selector(priorityChosen(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = p
            item.state = task.priority == p ? .on : .off
            priorityMenu.addItem(item)
        }
        priorityItem.submenu = priorityMenu
        menu.addItem(priorityItem)

        if task.dueAt != nil || task.status == .pending || task.status == .due {
            let deferItem = NSMenuItem(title: "顺延时间", action: nil, keyEquivalent: "")
            let deferMenu = NSMenu()
            for option in deferOptions {
                let item = NSMenuItem(
                    title: option.title,
                    action: #selector(deferChosen(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = option.interval
                deferMenu.addItem(item)
            }
            deferItem.submenu = deferMenu
            menu.addItem(deferItem)
        }

        // v0.7：循环（既定四档：不循环 / 每天 / 每周X / 每月N日）
        let recurrenceItem = NSMenuItem(title: "循环", action: nil, keyEquivalent: "")
        let recurrenceMenu = NSMenu()
        let currentPreset = RecurrencePreset.from(task: task)
        for (idx, preset) in RecurrencePreset.allCases.enumerated() {
            let item = NSMenuItem(
                title: preset.menuTitle(dueAt: task.dueAt),
                action: #selector(recurrenceChosen(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = idx
            item.state = (currentPreset == preset) ? .on : .off
            // 没有到期时间时只能选「不循环」（引擎需要到期日推下一期）
            item.isEnabled = preset == .none || task.dueAt != nil
            recurrenceMenu.addItem(item)
        }
        recurrenceItem.submenu = recurrenceMenu
        menu.addItem(recurrenceItem)

        // v1.2：归档
        let archiveItem = NSMenuItem(title: "归档任务", action: #selector(archiveChosen), keyEquivalent: "")
        archiveItem.target = self
        menu.addItem(archiveItem)

        menu.addItem(NSMenuItem.separator())

        // v0.9.2：卡片回一句（只作补充记录，不改状态）
        let replyItem = NSMenuItem(
            title: "回一句…",
            action: #selector(replyChosen),
            keyEquivalent: ""
        )
        replyItem.target = self
        menu.addItem(replyItem)

        return menu
    }

    @objc private func archiveChosen() {
        guard let task else { return }
        onArchive?(task)
    }

    @objc private func replyChosen() {
        guard let task else { return }
        onReply?(task)
    }

    @objc private func acceptChosen() {
        guard let task else { return }
        onAccept?(task)
    }

    @objc private func rejectChosen() {
        guard let task else { return }
        onReject?(task)
    }

    @objc private func recurrenceChosen(_ sender: NSMenuItem) {
        let presets = RecurrencePreset.allCases
        guard sender.tag >= 0, sender.tag < presets.count else { return }
        onSetRecurrence?(presets[sender.tag])
    }

    @objc private func editDetailChosen() {
        guard let task else { return }
        let rectInWindow = convert(bounds, to: nil)
        let screenRect = window?.convertToScreen(rectInWindow) ?? .zero
        onEditDetail?(task, screenRect)
    }

    @objc private func priorityChosen(_ sender: NSMenuItem) {
        onSetPriority?(sender.tag)
    }

    @objc private func deferChosen(_ sender: NSMenuItem) {
        if let interval = sender.representedObject as? TimeInterval {
            onDefer?(interval)
        }
    }

    @objc private func deferTapped(_ sender: NSButton) {
        let menu = NSMenu()
        for option in deferOptions {
            let item = NSMenuItem(
                title: option.title,
                action: #selector(deferChosen(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = option.interval
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func checkTapped() {
        if mode == .completed {
            onReopen?()
        } else {
            onToggle?()
        }
    }

    @objc private func deleteTapped() {
        onDelete?()
    }

    @objc private func reopenChosen() {
        onReopen?()
    }

    @objc private func proofTapped() {
        guard let path = task?.outputPath else { return }
        onShowProof?(path)
    }

    @objc private func proofMenuChosen() {
        guard let path = task?.outputPath else { return }
        onShowProof?(path)
    }

    @objc private func copyPathChosen() {
        guard let path = task?.outputPath else { return }
        onCopyPath?(path)
    }
}