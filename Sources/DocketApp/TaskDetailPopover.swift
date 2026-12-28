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

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceRaised, appearance: effectiveAppearance)
        layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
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

// MARK: - 控制器

final class TaskDetailPanelController: NSObject, NSTextViewDelegate {
    /// 保存回调：任务 ID + 最新文本（空串表示清空）。人手建单写详细描述；Agent 写单只写本机备忘。
    var onSave: ((String, String) -> Void)?
    var onSaveMemo: ((String, String) -> Void)?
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
    private let editorFooter = NSTextField(labelWithString: "鼠标移开或点击别处自动保存 · Esc 收起")
    // v1.0.3：时间线（只读、轻量，不做搜索）
    private let timelineLabel = NSTextField(labelWithString: "时间线（只读）")
    private let timelineFilter = NSPopUpButton(frame: .zero, pullsDown: false)
    private let timelineScroll = NSScrollView()
    private let timelineText = NSTextView()
    private var editingTaskID: String?
    private var editorMode: EditorMode = .note
    private var isClosingEditor = false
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
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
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
    }

    func hidePreview() {
        previewTaskID = nil
        previewPanel.orderOut(nil)
    }

    // MARK: Editor

    private func buildEditor() {
        editorPanel.contentView = editorCard
        editorPanel.onCancel = { [weak self] in self?.saveAndCloseEditor() }
        editorCard.onMouseExit = { [weak self] in self?.saveAndCloseEditor() }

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
            scroll.layer?.cornerRadius = DocketTheme.chipRadius
            scroll.layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: nil)
        }
        configureInsetScroll(agentScroll)
        configureInsetScroll(editorScroll)
        configureInsetScroll(timelineScroll)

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
        agentText.textContainerInset = NSSize(width: 8, height: 8)
        agentText.isVerticallyResizable = true
        agentText.isHorizontallyResizable = false
        agentText.autoresizingMask = [.width]
        agentText.textContainer?.widthTracksTextView = true
        agentScroll.documentView = agentText

        editorText.isRichText = false
        editorText.allowsUndo = true
        editorText.drawsBackground = false
        editorText.textColor = DocketTheme.textPrimary
        editorText.font = .systemFont(ofSize: 13, weight: .regular)
        editorText.textContainerInset = NSSize(width: 8, height: 8)
        editorText.isVerticallyResizable = true
        editorText.isHorizontallyResizable = false
        editorText.autoresizingMask = [.width]
        editorText.textContainer?.widthTracksTextView = true
        editorText.delegate = self
        editorScroll.documentView = editorText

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
        timelineFilter.controlSize = .small
        timelineFilter.font = .systemFont(ofSize: 10.5)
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
        timelineText.textContainerInset = NSSize(width: 8, height: 8)
        timelineText.isVerticallyResizable = true
        timelineText.isHorizontallyResizable = false
        timelineText.autoresizingMask = [.width]
        timelineText.textContainer?.widthTracksTextView = true
        timelineScroll.documentView = timelineText

        for v in [editorTitle, editorCount, agentLabel, agentScroll, memoLabel,
                  editorScroll, editorPlaceholder, editorFooter, timelineLabel, timelineFilter, timelineScroll] {
            editorCard.addSubview(v)
        }

        noteTopConstraint = editorScroll.topAnchor.constraint(equalTo: editorTitle.bottomAnchor, constant: 10)
        memoTopConstraint = editorScroll.topAnchor.constraint(equalTo: memoLabel.bottomAnchor, constant: 4)

        NSLayoutConstraint.activate([
            editorTitle.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            editorTitle.topAnchor.constraint(equalTo: editorCard.topAnchor, constant: 12),
            editorTitle.trailingAnchor.constraint(lessThanOrEqualTo: editorCount.leadingAnchor, constant: -8),

            editorCount.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            editorCount.centerYAnchor.constraint(equalTo: editorTitle.centerYAnchor),
            editorCount.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),

            agentLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            agentLabel.topAnchor.constraint(equalTo: editorTitle.bottomAnchor, constant: 8),
            agentLabel.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),

            agentScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            agentScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            agentScroll.topAnchor.constraint(equalTo: agentLabel.bottomAnchor, constant: 4),
            agentScroll.heightAnchor.constraint(equalToConstant: 98),

            memoLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            memoLabel.topAnchor.constraint(equalTo: agentScroll.bottomAnchor, constant: 10),
            memoLabel.trailingAnchor.constraint(lessThanOrEqualTo: editorCard.trailingAnchor, constant: -14),

            editorScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            editorScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            editorScroll.bottomAnchor.constraint(equalTo: timelineLabel.topAnchor, constant: -8),

            timelineLabel.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            timelineLabel.trailingAnchor.constraint(lessThanOrEqualTo: timelineFilter.leadingAnchor, constant: -8),

            timelineFilter.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            timelineFilter.centerYAnchor.constraint(equalTo: timelineLabel.centerYAnchor),

            timelineScroll.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 14),
            timelineScroll.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -14),
            timelineScroll.topAnchor.constraint(equalTo: timelineLabel.bottomAnchor, constant: 4),
            timelineScroll.heightAnchor.constraint(equalToConstant: 108),
            timelineScroll.bottomAnchor.constraint(equalTo: editorFooter.topAnchor, constant: -8),

            editorPlaceholder.leadingAnchor.constraint(equalTo: editorScroll.leadingAnchor, constant: 13),
            editorPlaceholder.topAnchor.constraint(equalTo: editorScroll.topAnchor, constant: 12),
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
        let agentMode = task.isAgentAuthored
        applyEditorMode(agentMode ? .memo : .note)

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

        let size = NSSize(width: 360, height: agentMode ? 545 : 380)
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
        editorPanel.makeKeyAndOrderFront(nil)
        editorPanel.makeFirstResponder(editorText)
        editorText.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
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
        saveAndCloseEditor()
    }

    private func saveAndCloseEditor() {
        guard !isClosingEditor, let id = editingTaskID else { return }
        isClosingEditor = true
        let mode = editorMode
        let text = editorText.string
        editingTaskID = nil
        editorPanel.orderOut(nil)
        if mode == .memo {
            onSaveMemo?(id, text)
        } else {
            onSave?(id, text)
        }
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
