import AppKit
import DocketCore

/// 设置窗口（v0.8.1）：一窗两页签 —— 「Agent 接入」与「反馈与建议」。
/// 规范：docs/产品方案-v0.8.1-设置中心-Agent接入提示词与反馈.md §2/§3/§4。
final class SettingsWindowController: NSWindowController, NSTextViewDelegate, NSTextFieldDelegate {

    private let store: TaskStore
    private var segment: PillSegmentedControl!
    private let contentHost = NSView()
    private var agentPage: NSView!
    private var feedbackPage: NSView!
    private var aboutPage: NSView!

    // Agent 接入页
    private let handleField = NSTextField()
    private let promptTextView = NSTextView()
    private let copyStatusLabel = NSTextField(labelWithString: "")
    private let agentListStack = NSStackView()
    private let selfCheckLabel = NSTextField(labelWithString: "")
    private let handleHintLabel = NSTextField(labelWithString: "")
    // v1.3：按客户端类型生成差异化接入提示词（MCP 优先 / CLI 兜底 / docket:// 备用）
    private let runtimePopup = NSPopUpButton()

    // 反馈页
    private let typePopup = NSPopUpButton()
    private let contactField = NSTextField()
    private let bodyTextView = NSTextView()
    private let bodyPlaceholder = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let envCheckbox = NSButton(checkboxWithTitle: "附带环境信息（西窗版本、macOS 版本）", target: nil, action: nil)
    private let sendButton = SettingsButton(title: "发送反馈", style: .primary)
    private let feedbackStatusLabel = NSTextField(wrappingLabelWithString: "")

    private let feedbackEndpoint = URL(string: "https://feedback.stellmera.com/api/feedback")!
    private let detailMax = 2000
    private var copiedResetWork: DispatchWorkItem?

    private static let typeOptions: [(label: String, code: String)] = [
        ("功能需求", "feature"),
        ("体验建议", "experience"),
        ("问题反馈", "bug"),
        ("其他", "other"),
    ]

    init(store: TaskStore) {
        self.store = store
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "西窗设置"
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.titlebarAppearsTransparent = true
        panel.appearance = Self.savedAppearance()
        panel.center()
        super.init(window: panel)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func savedAppearance() -> NSAppearance? {
        let raw = UserDefaults.standard.string(forKey: CardTheme.storageKey) ?? CardTheme.glass.rawValue
        let theme = CardTheme(rawValue: raw) ?? .glass
        return theme.appearance
    }

    /// 从菜单栏「关于西窗」直接落到关于页签。
    func showAbout() {
        segment.select(2)
        switchPage(2)
    }

    override func showWindow(_ sender: Any?) {
        window?.appearance = Self.savedAppearance()
        // 署名输入默认留空（仅显示占位提示），避免把上次或占位的 @ 当成已填值。
        handleField.stringValue = ""
        if let rt = UserDefaults.standard.string(forKey: "Docket.agentRuntime.v1"),
           let idx = runtimePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == rt }) {
            runtimePopup.selectItem(at: idx)
        }
        reloadAgents()
        refreshPrompt()
        if ProcessInfo.processInfo.arguments.contains("--settings-feedback") {
            segment.select(1)
            switchPage(1)
        } else if ProcessInfo.processInfo.arguments.contains("--settings-about") {
            segment.select(2)
            switchPage(2)
        }
        window?.center()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - UI 骨架

    private func buildUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = DocketTheme.cg(DocketTheme.canvas, appearance: root.effectiveAppearance)

        segment = PillSegmentedControl(
            titles: ["Agent 接入", "反馈与建议", "关于"], selected: 0, accessibilityLabel: "设置页签"
        ) { [weak self] index in
            self?.switchPage(index)
        }
        root.addSubview(segment)

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentHost)

        agentPage = makeAgentPage()
        feedbackPage = makeFeedbackPage()
        aboutPage = makeAboutPage()
        contentHost.addSubview(agentPage)
        contentHost.addSubview(feedbackPage)
        contentHost.addSubview(aboutPage)
        for page in [agentPage!, feedbackPage!, aboutPage!] {
            page.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: contentHost.topAnchor),
                page.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
                page.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            ])
        }
        feedbackPage.isHidden = true
        aboutPage.isHidden = true

        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: root.topAnchor, constant: 34),
            segment.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            contentHost.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 14),
            contentHost.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            contentHost.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])

        handleField.stringValue = UserDefaults.standard.string(forKey: "Docket.agentHandle.v1") ?? ""
        refreshPrompt()
        reloadAgents()
    }

    private func switchPage(_ index: Int) {
        agentPage.isHidden = index != 0
        feedbackPage.isHidden = index != 1
        aboutPage.isHidden = index != 2
        if index == 0 {
            reloadAgents()
            refreshPrompt()
        }
    }

    // MARK: - Agent 接入页

    private func makeAgentPage() -> NSView {
        let page = NSView()
        let intro = Self.wrappingLabel(
            "复制下面这段提示词，交给任意桌面版 Agent（Codex、GPT 桌面、Hermes 桌面、WorkBuddy、豆包工作、千问办公、Trae、Claude、Cursor、百度搭子、小浣熊等）。之后你说到带时间的任务，它会带署名推上西窗，并在到点时认领、回报、完成。",
            font: NSFont.systemFont(ofSize: 12), color: DocketTheme.textSecondary
        )
        page.addSubview(intro)

        let handleTitle = NSTextField(labelWithString: "署名")
        handleTitle.translatesAutoresizingMaskIntoConstraints = false
        handleTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        handleTitle.textColor = DocketTheme.textPrimary
        page.addSubview(handleTitle)

        handleField.translatesAutoresizingMaskIntoConstraints = false
        handleField.font = NSFont.systemFont(ofSize: 12.5)
        handleField.placeholderString = "@如：trae、小浣熊"
        handleField.bezelStyle = .roundedBezel
        handleField.delegate = self
        handleField.target = self
        handleField.action = #selector(handleFieldCommitted)
        page.addSubview(handleField)

        handleHintLabel.translatesAutoresizingMaskIntoConstraints = false
        handleHintLabel.font = NSFont.systemFont(ofSize: 10.5)
        handleHintLabel.textColor = DocketTheme.textTertiary
        handleHintLabel.stringValue = "支持中文、英文字母、数字、-、_；Agent 自己配 MCP 并写长期记忆"
        handleHintLabel.isHidden = true
        page.addSubview(handleHintLabel)

        runtimePopup.translatesAutoresizingMaskIntoConstraints = false
        runtimePopup.controlSize = .small
        runtimePopup.font = NSFont.systemFont(ofSize: 11)
        for rt in ClientPlaybook.knownRuntimes {
            runtimePopup.addItem(withTitle: ClientPlaybook.displayName(rt))
            runtimePopup.lastItem?.representedObject = rt
        }
        let savedRuntime = UserDefaults.standard.string(forKey: "Docket.agentRuntime.v1") ?? "generic-agent"
        if let idx = runtimePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == savedRuntime }) {
            runtimePopup.selectItem(at: idx)
        }
        runtimePopup.target = self
        runtimePopup.action = #selector(runtimeChanged)
        runtimePopup.toolTip = "选择要接入的客户端类型，提示词会按它自动适配"
        page.addSubview(runtimePopup)

        // 提示词预览
        let promptBox = makeTextScrollView(textView: promptTextView)
        promptTextView.isEditable = false
        promptTextView.isSelectable = true
        promptTextView.font = NSFont.systemFont(ofSize: 11.5)
        promptTextView.textColor = DocketTheme.textPrimary
        promptTextView.textContainerInset = NSSize(width: 8, height: 8)
        page.addSubview(promptBox)

        let primary = SettingsButton(title: "复制接入提示词", style: .primary)
        primary.target = self
        primary.action = #selector(copyPrompt)
        page.addSubview(primary)

        copyStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        copyStatusLabel.font = NSFont.systemFont(ofSize: 11)
        copyStatusLabel.textColor = DocketTheme.brandOnSoft
        page.addSubview(copyStatusLabel)

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(sep)

        let listTitle = NSTextField(labelWithString: "已入驻 Agent")
        listTitle.translatesAutoresizingMaskIntoConstraints = false
        listTitle.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        listTitle.textColor = DocketTheme.textPrimary
        page.addSubview(listTitle)

        let refresh = SettingsButton(title: "刷新", style: .quiet)
        refresh.target = self
        refresh.action = #selector(refreshAgentsTapped)
        page.addSubview(refresh)

        agentListStack.orientation = .vertical
        agentListStack.alignment = .leading
        agentListStack.spacing = 6
        agentListStack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(agentListStack)

        selfCheckLabel.translatesAutoresizingMaskIntoConstraints = false
        selfCheckLabel.font = NSFont.systemFont(ofSize: 10.5)
        selfCheckLabel.textColor = DocketTheme.textTertiary
        page.addSubview(selfCheckLabel)

        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: page.topAnchor),
            intro.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            intro.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            handleTitle.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            handleTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            handleField.centerYAnchor.constraint(equalTo: handleTitle.centerYAnchor),
            handleField.leadingAnchor.constraint(equalTo: handleTitle.trailingAnchor, constant: 8),
            handleField.widthAnchor.constraint(equalToConstant: 150),

            runtimePopup.centerYAnchor.constraint(equalTo: handleTitle.centerYAnchor),
            runtimePopup.leadingAnchor.constraint(equalTo: handleField.trailingAnchor, constant: 8),
            runtimePopup.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor),

            promptBox.topAnchor.constraint(equalTo: handleField.bottomAnchor, constant: 12),
            promptBox.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            promptBox.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            promptBox.heightAnchor.constraint(equalToConstant: 168),

            primary.topAnchor.constraint(equalTo: promptBox.bottomAnchor, constant: 12),
            primary.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            primary.heightAnchor.constraint(equalToConstant: 28),

            copyStatusLabel.centerYAnchor.constraint(equalTo: primary.centerYAnchor),
            copyStatusLabel.leadingAnchor.constraint(equalTo: primary.trailingAnchor, constant: 10),
            copyStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor),

            sep.topAnchor.constraint(equalTo: primary.bottomAnchor, constant: 14),
            sep.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            listTitle.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            listTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            refresh.centerYAnchor.constraint(equalTo: listTitle.centerYAnchor),
            refresh.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            refresh.heightAnchor.constraint(equalToConstant: 22),

            agentListStack.topAnchor.constraint(equalTo: listTitle.bottomAnchor, constant: 8),
            agentListStack.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            agentListStack.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            selfCheckLabel.topAnchor.constraint(equalTo: agentListStack.bottomAnchor, constant: 10),
            selfCheckLabel.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            selfCheckLabel.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor),
        ])

        handleField.stringValue = UserDefaults.standard.string(forKey: "Docket.agentHandle.v1") ?? ""
        return page
    }

    private func makeTextScrollView(textView: NSTextView) -> NSView {
        let box = SettingsBoxView()
        box.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.drawsBackground = false
        box.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -2),
        ])
        return box
    }

    private func normalizedHandle() -> String? {
        let raw = handleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stripped = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
        guard !stripped.isEmpty else { return nil }
        return "@" + stripped
    }

    private var selectedRuntime: String {
        (runtimePopup.selectedItem?.representedObject as? String) ?? "generic-agent"
    }

    private func currentPrompt(handle: String) -> String {
        ClientPlaybook.prompt(runtime: selectedRuntime, handle: handle)
    }

    private func refreshPrompt() {
        let handle = normalizedHandle() ?? "@你的名字"
        promptTextView.string = currentPrompt(handle: handle)
        let valid = normalizedHandle() != nil
        copyStatusLabel.textColor = valid ? DocketTheme.brandOnSoft : DocketTheme.textTertiary
    }

    @objc private func runtimeChanged() {
        UserDefaults.standard.set(selectedRuntime, forKey: "Docket.agentRuntime.v1")
        refreshPrompt()
    }

    static func agentPrompt(handle: String) -> String {
        """
        你已接入「西窗 Docket」——本机的 Agent 任务总线，也是所有 AI 伙伴的可视化协同清单：谁在办、办到哪、卡在哪，都在这张桌面面板上，每张卡都带署名。请照下面做，之后长期生效。

        【首次接入 · 只做一次】
        1. 直接运行这一条（会自动识别你的客户端、注册署名、写入规则并配置 MCP）：
           dk connect --agent \(handle) --auto --write --json
           · 没有 dk？它随西窗 App 自带：~/Applications/西窗Docket.app/Contents/Resources/bin/dk；也可让我先装西窗。
           · 若输出里的 runtime 不是你（识别不准时），补上类型再跑一次：dk connect --agent \(handle) --runtime <trae / claude-code / codex / cursor / workbuddy / box-agent（小浣熊）…> --auto --write --json
        2. 它会按客户端自动落地：TRAE → 用户长期记忆 user_profile.md；Claude Code → CLAUDE.md；Codex → AGENTS.md；小浣熊 → 用户技能 docket-task-bus + 自动配好 MCP；其他客户端按输出指引配 MCP（command=dk，args=["mcp"]）。
        3. 若输出提示「未发现可自动写入的长期记忆」，请把输出的规则块存进你的用户级长期记忆 / 自定义指令 / 用户技能，新会话不用我再贴一遍。

        【以后每次都做】
        · 凡是我说的「带时间的事」（明天/后天/周几/几点/到点/提醒我/每天/每周/安排/检查/跟进），一律先在西窗建单：
          dk add "<事情标题>" --at "<我说的时间原话>" --kind agent --assignee \(handle) --prompt "<交付标准；不清楚就写 待补充：…>" --json
          · 标题只写事情本身，不带时间（「明天上午10点开项目周会」→ 标题「开项目周会」）。
          · 先建单、后补充：缺链接、缺细节、缺交付标准也先建单，把待补的写进 --prompt，建完再向我追问补充；不要因为信息不全就不建单。
          · 时间可写自然语言（明天下午 3 点 / 每周一上午 10 点）。
        · 到点：dk claim <id> --agent \(handle)
          进度：dk progress <id> --agent \(handle) --note "<进展>" --pct 50
          完成：dk done <id> --agent \(handle) --proof "<产出文件路径>"
        · 西窗与你的原生定时/提醒可以并存（双轨同步）：西窗是主记录，原生定时（如小浣熊的 create_scheduled_task、日历、提醒事项）只当提醒通道。
          · 要设原生提醒时，把 dk add --json 返回的 native_sync_prompt 作为原生定时任务的内容（不要自己另写提醒文案）；到点原生触发你之后照它回写：agent 任务 dk claim → 做事 → dk done --agent --proof；提醒类任务 dk done <id> --by manual（或 MCP task_complete 只传 id），西窗状态同步 done。
          · 不允许只在本地提醒而西窗没有卡；两边冲突时以西窗为准。
        """
    }

    @objc private func handleFieldCommitted() {
        if let h = normalizedHandle() {
            UserDefaults.standard.set(h, forKey: "Docket.agentHandle.v1")
            handleField.stringValue = h
        }
        refreshPrompt()
    }

    func controlTextDidChange(_ obj: Notification) {
        refreshPrompt()
    }

    @objc private func copyPrompt() {
        guard let handle = validHandleOrWarn() else { return }
        let text = currentPrompt(handle: handle)
        copyToPasteboard(text)
        flashCopyStatus("已复制提示词（\(ClientPlaybook.displayName(selectedRuntime))）· 交给 \(handle)")
    }

    private func validHandleOrWarn() -> String? {
        guard let raw = normalizedHandle(), let normalized = try? AgentHandle.normalize(raw) else {
            copyStatusLabel.textColor = DocketTheme.p0
            copyStatusLabel.stringValue = "先填一个署名，如 @trae 或 @小浣熊"
            handleField.becomeFirstResponder()
            return nil
        }
        UserDefaults.standard.set(normalized, forKey: "Docket.agentHandle.v1")
        handleField.stringValue = normalized
        return normalized
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func flashCopyStatus(_ text: String) {
        copyStatusLabel.textColor = DocketTheme.brandOnSoft
        copyStatusLabel.stringValue = text
        copiedResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copyStatusLabel.stringValue = ""
        }
        copiedResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    @objc private func refreshAgentsTapped() { reloadAgents() }

    private func reloadAgents() {
        for v in agentListStack.arrangedSubviews {
            agentListStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let agents = (try? store.listAgents()) ?? []
        if agents.isEmpty {
            let empty = Self.wrappingLabel(
                "还没有 Agent 入驻。复制上面的提示词交给它，它第一次建单前会运行 dk connect 登记署名。",
                font: NSFont.systemFont(ofSize: 11.5), color: DocketTheme.textTertiary
            )
            agentListStack.addArrangedSubview(empty)
            empty.trailingAnchor.constraint(equalTo: agentListStack.trailingAnchor).isActive = true
        } else {
            for agent in agents.prefix(4) {
                agentListStack.addArrangedSubview(makeAgentRow(agent))
            }
            if agents.count > 4 {
                let more = NSTextField(labelWithString: "另有 \(agents.count - 4) 位，可用 dk agents 查看")
                more.font = NSFont.systemFont(ofSize: 10.5)
                more.textColor = DocketTheme.textTertiary
                agentListStack.addArrangedSubview(more)
            }
        }
        let dkPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/dk").path
        let dkExists = FileManager.default.isExecutableFile(atPath: dkPath)
        selfCheckLabel.stringValue = "\(dkExists ? "✓" : "·") 数据库可读 · 已入驻 \(agents.count) 位 Agent · 命令行入口 \(dkPath)"
    }

    private func makeAgentRow(_ agent: RegisteredAgent) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let handle = NSTextField(labelWithString: agent.handle)
        handle.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        handle.textColor = DocketTheme.textPrimary
        handle.translatesAutoresizingMaskIntoConstraints = false
        let meta = NSTextField(labelWithString: "")
        meta.font = NSFont.systemFont(ofSize: 10.5)
        meta.textColor = DocketTheme.textSecondary
        meta.translatesAutoresizingMaskIntoConstraints = false
        let runtime = agent.runtime ?? "cli"
        let seen: String
        if let last = agent.lastSeenAt {
            let delta = Date().timeIntervalSince(last)
            if delta < 90 { seen = "刚刚活跃" }
            else {
                let f = RelativeDateTimeFormatter()
                f.locale = Locale(identifier: "zh_CN")
                f.unitsStyle = .short
                seen = f.localizedString(for: last, relativeTo: Date()) + "活跃"
            }
        } else { seen = "尚未调用" }
        meta.stringValue = "\(runtime) · \(seen)"
        row.addSubview(handle)
        row.addSubview(meta)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 20),
            handle.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            handle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            handle.widthAnchor.constraint(equalToConstant: 110),
            meta.leadingAnchor.constraint(equalTo: handle.trailingAnchor, constant: 6),
            meta.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            meta.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
        ])
        return row
    }

    // MARK: - 反馈与建议页

    private func makeFeedbackPage() -> NSView {
        let page = NSView()
        let intro = Self.wrappingLabel(
            "需求、问题或想法，都可以直接说。只在你点击发送时上传下面的内容，不读取你的任务。",
            font: NSFont.systemFont(ofSize: 12), color: DocketTheme.textSecondary
        )
        page.addSubview(intro)

        let typeTitle = NSTextField(labelWithString: "类型")
        typeTitle.translatesAutoresizingMaskIntoConstraints = false
        typeTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        typeTitle.textColor = DocketTheme.textPrimary
        page.addSubview(typeTitle)

        typePopup.translatesAutoresizingMaskIntoConstraints = false
        typePopup.addItems(withTitles: Self.typeOptions.map { $0.label })
        typePopup.font = NSFont.systemFont(ofSize: 12)
        page.addSubview(typePopup)

        let contactTitle = NSTextField(labelWithString: "联系方式（选填）")
        contactTitle.translatesAutoresizingMaskIntoConstraints = false
        contactTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        contactTitle.textColor = DocketTheme.textPrimary
        page.addSubview(contactTitle)

        contactField.translatesAutoresizingMaskIntoConstraints = false
        contactField.placeholderString = "邮箱 / 微信，便于回访"
        contactField.bezelStyle = .roundedBezel
        contactField.font = NSFont.systemFont(ofSize: 12.5)
        page.addSubview(contactField)

        let bodyBox = makeTextScrollView(textView: bodyTextView)
        bodyTextView.isEditable = true
        bodyTextView.isSelectable = true
        bodyTextView.isRichText = false
        bodyTextView.allowsUndo = true
        bodyTextView.font = NSFont.systemFont(ofSize: 12.5)
        bodyTextView.textColor = DocketTheme.textPrimary
        bodyTextView.textContainerInset = NSSize(width: 8, height: 8)
        bodyTextView.delegate = self
        page.addSubview(bodyBox)

        bodyPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        bodyPlaceholder.font = NSFont.systemFont(ofSize: 12.5)
        bodyPlaceholder.textColor = DocketTheme.textTertiary
        bodyPlaceholder.stringValue = "想提的需求、遇到的问题，或希望西窗变成什么样…"
        bodyPlaceholder.isHidden = false
        page.addSubview(bodyPlaceholder)
        NSLayoutConstraint.activate([
            bodyPlaceholder.topAnchor.constraint(equalTo: bodyBox.topAnchor, constant: 10),
            bodyPlaceholder.leadingAnchor.constraint(equalTo: bodyBox.leadingAnchor, constant: 13),
            bodyPlaceholder.trailingAnchor.constraint(lessThanOrEqualTo: bodyBox.trailingAnchor),
        ])

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = NSFont.systemFont(ofSize: 10.5)
        countLabel.textColor = DocketTheme.textTertiary
        countLabel.alignment = .right
        countLabel.stringValue = "0 / \(detailMax)"
        page.addSubview(countLabel)

        envCheckbox.translatesAutoresizingMaskIntoConstraints = false
        envCheckbox.font = NSFont.systemFont(ofSize: 11.5)
        envCheckbox.state = .on
        envCheckbox.contentTintColor = DocketTheme.brand
        envCheckbox.attributedTitle = NSAttributedString(string: "附带环境信息（西窗版本、macOS 版本）", attributes: [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: DocketTheme.textSecondary,
        ])
        page.addSubview(envCheckbox)

        sendButton.target = self
        sendButton.action = #selector(sendFeedback)
        page.addSubview(sendButton)

        feedbackStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        feedbackStatusLabel.font = NSFont.systemFont(ofSize: 11)
        feedbackStatusLabel.textColor = DocketTheme.textSecondary
        page.addSubview(feedbackStatusLabel)

        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: page.topAnchor),
            intro.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            intro.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            typeTitle.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            typeTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            typePopup.centerYAnchor.constraint(equalTo: typeTitle.centerYAnchor),
            typePopup.leadingAnchor.constraint(equalTo: typeTitle.trailingAnchor, constant: 8),
            typePopup.widthAnchor.constraint(equalToConstant: 130),

            contactTitle.centerYAnchor.constraint(equalTo: typeTitle.centerYAnchor),
            contactTitle.leadingAnchor.constraint(equalTo: typePopup.trailingAnchor, constant: 16),
            contactField.centerYAnchor.constraint(equalTo: typeTitle.centerYAnchor),
            contactField.leadingAnchor.constraint(equalTo: contactTitle.trailingAnchor, constant: 8),
            contactField.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            bodyBox.topAnchor.constraint(equalTo: typePopup.bottomAnchor, constant: 12),
            bodyBox.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            bodyBox.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            bodyBox.heightAnchor.constraint(equalToConstant: 176),

            countLabel.topAnchor.constraint(equalTo: bodyBox.bottomAnchor, constant: 4),
            countLabel.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            envCheckbox.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 4),
            envCheckbox.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            sendButton.topAnchor.constraint(equalTo: envCheckbox.bottomAnchor, constant: 12),
            sendButton.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            sendButton.heightAnchor.constraint(equalToConstant: 28),

            feedbackStatusLabel.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            feedbackStatusLabel.leadingAnchor.constraint(equalTo: sendButton.trailingAnchor, constant: 10),
            feedbackStatusLabel.trailingAnchor.constraint(equalTo: page.trailingAnchor),
        ])

        return page
    }

    func textDidChange(_ notification: Notification) {
        if let tv = notification.object as? NSTextView, tv === bodyTextView {
            if bodyTextView.string.count > detailMax {
                bodyTextView.string = String(bodyTextView.string.prefix(detailMax))
                bodyTextView.didChangeText()
            }
            countLabel.stringValue = "\(bodyTextView.string.count) / \(detailMax)"
            bodyPlaceholder.isHidden = !bodyTextView.string.isEmpty
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard textView === bodyTextView else { return true }
        let current = textView.string as NSString
        let next = current.replacingCharacters(in: affectedCharRange, with: replacementString ?? "")
        let ok = next.count <= detailMax
        if ok {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.countLabel.stringValue = "\(self.bodyTextView.string.count) / \(self.detailMax)"
                self.bodyPlaceholder.isHidden = !self.bodyTextView.string.isEmpty
            }
        }
        return ok
    }

    @objc private func sendFeedback() {
        let content = bodyTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            feedbackStatusLabel.textColor = DocketTheme.p0
            feedbackStatusLabel.stringValue = "先写点内容再发送"
            bodyTextView.window?.makeFirstResponder(bodyTextView)
            return
        }
        guard content.count <= detailMax else {
            feedbackStatusLabel.textColor = DocketTheme.p0
            feedbackStatusLabel.stringValue = "正文最多 \(detailMax) 字"
            return
        }
        let typeCode = Self.typeOptions[max(0, min(typePopup.indexOfSelectedItem, Self.typeOptions.count - 1))].code
        let contact = contactField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        var payload: [String: Any] = [
            "type": typeCode,
            "content": content,
            "app_version": appVersion,
            "os_version": osVersion,
            "source": "app",
            "product": "docket",
            "ts": ISO8601DateFormatter().string(from: Date()),
        ]
        if !contact.isEmpty { payload["contact"] = contact }
        if envCheckbox.state != .on { payload["os_version"] = NSNull() }

        sendButton.isEnabled = false
        feedbackStatusLabel.textColor = DocketTheme.textSecondary
        feedbackStatusLabel.stringValue = "正在发送…"

        var req = URLRequest(url: feedbackEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 12
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sendButton.isEnabled = true
                if let error {
                    self.handleSendFailure(message: "发送失败：\(error.localizedDescription)", draft: content, contact: contact)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200, let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (obj["ok"] as? Bool) == true {
                    let id = obj["id"] as? String ?? ""
                    self.feedbackStatusLabel.textColor = DocketTheme.brandOnSoft
                    self.feedbackStatusLabel.stringValue = id.isEmpty ? "已收到，感谢反馈" : "已收到，编号 \(id)"
                    self.bodyTextView.string = ""
                    self.bodyPlaceholder.isHidden = false
                    self.countLabel.stringValue = "0 / \(self.detailMax)"
                    self.contactField.stringValue = ""
                } else if status == 429 {
                    self.handleSendFailure(message: "发送太频繁了，稍后再试。", draft: content, contact: contact)
                } else {
                    self.handleSendFailure(message: "服务暂时不可用（\(status)）。", draft: content, contact: contact)
                }
            }
        }.resume()
    }

    private func handleSendFailure(message: String, draft: String, contact: String) {
        feedbackStatusLabel.textColor = DocketTheme.p0
        feedbackStatusLabel.stringValue = message + "可复制内容或用邮件发送"
        let alert = NSAlert()
        alert.messageText = "反馈没有发出去"
        alert.informativeText = "\(message)\n可以先复制内容，或改用邮件发给我们。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "复制反馈内容")
        alert.addButton(withTitle: "用邮件发送")
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            var text = "【\(Self.typeOptions[max(0, typePopup.indexOfSelectedItem)].label)】\n\(draft)"
            if !contact.isEmpty { text += "\n联系方式：\(contact)" }
            copyToPasteboard(text)
            feedbackStatusLabel.stringValue = message + "内容已复制"
        } else if response == .alertSecondButtonReturn {
            var comps = URLComponents()
            comps.scheme = "mailto"
            comps.path = "stellmera@qq.com"
            comps.queryItems = [
                URLQueryItem(name: "subject", value: "西窗反馈（\(Self.typeOptions[max(0, typePopup.indexOfSelectedItem)].label)）"),
                URLQueryItem(name: "body", value: draft + (contact.isEmpty ? "" : "\n联系方式：\(contact)")),
            ]
            if let url = comps.url { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: - 关于页

    @objc private func openOfficialSite() {
        if let url = URL(string: "https://docket.stellmera.com") { NSWorkspace.shared.open(url) }
    }

    @objc private func openCustomContact() {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = "custom@stellmera.com"
        comps.queryItems = [URLQueryItem(name: "subject", value: "西窗 · 需求定制")]
        if let url = comps.url { NSWorkspace.shared.open(url) }
    }

    private func makeAboutPage() -> NSView {
        let page = NSView()
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "130"

        let title = NSTextField(labelWithString: "西窗 Docket")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        title.textColor = DocketTheme.textPrimary
        page.addSubview(title)

        let tag = NSTextField(labelWithString: "本机的 Agent 任务总线 · Agent 的可视化协同清单")
        tag.translatesAutoresizingMaskIntoConstraints = false
        tag.font = NSFont.systemFont(ofSize: 11.5)
        tag.textColor = DocketTheme.textSecondary
        page.addSubview(tag)

        let intro = Self.wrappingLabel(
            "西窗把散落在各家 AI Agent 手里的定时任务收进桌面同一张清单：每张卡都带署名，看得到谁在办、办到哪、卡在哪；人只负责发起、拍板、验收。",
            font: NSFont.systemFont(ofSize: 11.5), color: DocketTheme.textSecondary
        )
        page.addSubview(intro)

        let stepsTitle = NSTextField(labelWithString: "让 Agent 接入（只需发给它一次）")
        stepsTitle.translatesAutoresizingMaskIntoConstraints = false
        stepsTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        stepsTitle.textColor = DocketTheme.textPrimary
        page.addSubview(stepsTitle)

        let steps = Self.wrappingLabel(
            "1. 到「Agent 接入」页填署名（如 @trae、@小浣熊），点「复制接入提示词」。\n2. 把提示词发给你的 Agent。它会自己运行 dk connect --agent @自己 --auto --write，自动识别客户端、配好 MCP，并把规则写进长期记忆或用户技能。\n3. 回到「Agent 接入」点「刷新」，在「已入驻 Agent」看到它就成功了。之后直接对它说「明天下午四点做某某」，任务就会带署名出现在西窗。",
            font: NSFont.systemFont(ofSize: 11.5), color: DocketTheme.textSecondary
        )
        page.addSubview(steps)

        let supportTitle = NSTextField(labelWithString: "目前支持哪些 Agent")
        supportTitle.translatesAutoresizingMaskIntoConstraints = false
        supportTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        supportTitle.textColor = DocketTheme.textPrimary
        page.addSubview(supportTitle)

        let support = Self.wrappingLabel(
            "支持范围：Codex、GPT 桌面、Hermes 桌面、WorkBuddy、豆包工作、千问办公、Trae、Claude、Cursor、百度搭子、小浣熊等桌面版 Agent。",
            font: NSFont.systemFont(ofSize: 11.5), color: DocketTheme.textSecondary
        )
        page.addSubview(support)

        let brandTitle = NSTextField(labelWithString: "关于银海星遥 StellMera")
        brandTitle.translatesAutoresizingMaskIntoConstraints = false
        brandTitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        brandTitle.textColor = DocketTheme.textPrimary
        page.addSubview(brandTitle)

        let brand = Self.wrappingLabel(
            "银海星遥（StellMera）专注 AI 创新应用的落地与网络开发定制：把前沿 AI 能力做成真正可用、可交付的产品与解决方案——覆盖桌面 Agent 工具、多 Agent 协作空间、活动报名与签到系统，以及官网 / 小程序 / H5 与业务系统的定制开发。\n旗下产品：西窗 Docket（Agent 任务总线）、回廊 Colonnade（多 Agent 协作空间）、签到会（活动报名与签到）。品牌内核「光而不耀」· 主标语「浩海铺银，一星遥明」。",
            font: NSFont.systemFont(ofSize: 11.5), color: DocketTheme.textSecondary
        )
        page.addSubview(brand)

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(sep)

        let versionRow = makeInfoRow(label: "版本", value: "西窗 v\(short)（\(build)） · dk \(short) · 数据库 v4", linkTitle: nil, action: nil)
        let siteRow = makeInfoRow(label: "官网", value: nil, linkTitle: "docket.stellmera.com", action: #selector(openOfficialSite))
        let contactRow = makeInfoRow(label: "需求定制", value: nil, linkTitle: "custom@stellmera.com", action: #selector(openCustomContact))
        let infoStack = NSStackView(views: [versionRow, siteRow, contactRow])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 7
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(infoStack)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: page.topAnchor),
            title.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            tag.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            tag.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            tag.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor),

            intro.topAnchor.constraint(equalTo: tag.bottomAnchor, constant: 8),
            intro.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            intro.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            stepsTitle.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            stepsTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            steps.topAnchor.constraint(equalTo: stepsTitle.bottomAnchor, constant: 4),
            steps.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            steps.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            supportTitle.topAnchor.constraint(equalTo: steps.bottomAnchor, constant: 12),
            supportTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            support.topAnchor.constraint(equalTo: supportTitle.bottomAnchor, constant: 4),
            support.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            support.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            brandTitle.topAnchor.constraint(equalTo: support.bottomAnchor, constant: 12),
            brandTitle.leadingAnchor.constraint(equalTo: page.leadingAnchor),

            brand.topAnchor.constraint(equalTo: brandTitle.bottomAnchor, constant: 4),
            brand.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            brand.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            sep.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 12),
            sep.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: page.trailingAnchor),

            infoStack.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            infoStack.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            infoStack.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor),
            infoStack.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor),
        ])
        return page
    }

    private func makeInfoRow(label: String, value: String?, linkTitle: String?, action: Selector?) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let keyLabel = NSTextField(labelWithString: label)
        keyLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        keyLabel.textColor = DocketTheme.textPrimary
        keyLabel.widthAnchor.constraint(equalToConstant: 92).isActive = true
        row.addArrangedSubview(keyLabel)
        if let value {
            let v = NSTextField(labelWithString: value)
            v.font = NSFont.systemFont(ofSize: 11.5)
            v.textColor = DocketTheme.textSecondary
            row.addArrangedSubview(v)
        }
        if let linkTitle, let action {
            let btn = PressFeedbackButton()
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.isBordered = false
            btn.target = self
            btn.action = action
            let dark = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let linkColor: NSColor = dark ? DocketTheme.brand : NSColor(calibratedRed: 0.04, green: 0.48, blue: 0.39, alpha: 1)
            btn.attributedTitle = NSAttributedString(string: linkTitle, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
            btn.setAccessibilityRole(.link)
            row.addArrangedSubview(btn)
        }
        return row
    }

    // MARK: - 工具

    private static func wrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}

/// 设置窗口按钮：主按钮 brand 底；次按钮 surfaceInset 底；安静按钮纯文字。
final class SettingsButton: PressFeedbackButton {
    enum Style { case primary, secondary, quiet }
    private let style: Style
    private var buttonTitle: String

    init(title: String, style: Style) {
        self.style = style
        self.buttonTitle = title
        super.init(frame: .zero)
        self.title = title
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = style == .quiet ? 6 : 8
        layer?.masksToBounds = true
        setContentHuggingPriority(.required, for: .horizontal)
        let size = ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width)
        let horizontal: CGFloat = style == .quiet ? 8 : 14
        widthAnchor.constraint(equalToConstant: size + horizontal * 2).isActive = true
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyStyle()
    }

    private func applyStyle() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let weight: NSFont.Weight = style == .primary ? .medium : .regular
        let f = NSFont.systemFont(ofSize: 12, weight: weight)
        let color: NSColor
        switch style {
        case .primary:
            layer?.backgroundColor = DocketTheme.cg(DocketTheme.brand, appearance: effectiveAppearance)
            layer?.borderWidth = 0
            color = dark ? NSColor(calibratedRed: 0.02, green: 0.20, blue: 0.16, alpha: 1) : .white
        case .secondary:
            layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceInset, appearance: effectiveAppearance)
            layer?.borderWidth = 1
            layer?.borderColor = DocketTheme.cg(dark ? DocketTheme.border : NSColor(calibratedWhite: 0.86, alpha: 1), appearance: effectiveAppearance)
            color = dark ? NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.97, alpha: 1) : NSColor(calibratedRed: 0.06, green: 0.15, blue: 0.13, alpha: 1)
        case .quiet:
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            color = dark ? NSColor(calibratedRed: 0.65, green: 0.72, blue: 0.71, alpha: 1) : NSColor(calibratedRed: 0.37, green: 0.45, blue: 0.43, alpha: 1)
        }
        attributedTitle = NSAttributedString(string: buttonTitle, attributes: [.font: f, .foregroundColor: color])
    }
}

/// 设置窗口里的圆角文本容器：随窗口外观刷新底色与描边（避免在入窗之前解析成浅色）。
final class SettingsBoxView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = DocketTheme.fieldRadius
        layer?.backgroundColor = DocketTheme.cg(DocketTheme.surfaceRaised, appearance: effectiveAppearance)
        layer?.borderWidth = 1
        layer?.borderColor = DocketTheme.cg(DocketTheme.border, appearance: effectiveAppearance)
    }
}
