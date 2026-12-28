import AppKit
import Carbon.HIToolbox
import DocketCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var panel: FloatingPanel!
    private var cardViewController: CardViewController!
    private var viewModel: CardViewModel!
    private var statusItem: NSStatusItem?
    private var groupMenuItem: NSMenuItem?
    private var silentMenuItem: NSMenuItem?
    private var hotKey: GlobalHotKey?
    private var snapWorkItem: DispatchWorkItem?
    private var loginItemMenuItem: NSMenuItem?
    private var settingsController: SettingsWindowController?
    private var store: TaskStore?
    private var pendingURLs: [URL] = []

    private let positionKey = "Docket.panelOrigin.v1"
    private let singleInstanceRaiseName = Notification.Name("com.pengjuan.docket.raiseRequested")

    /// 桌面图标层 +1：低于普通窗口、高于壁纸与桌面图标。
    /// 西窗常态固定在这一层，绝不遮挡用户的工作窗口。
    private var desktopLevel: NSWindow.Level {
        let level = CGWindowLevelForKey(.desktopIconWindow) + 1
        return NSWindow.Level(rawValue: Int(level))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例：launchd 的 --autostart 与用户手动 open 可能并存；发现同 bundle id 实例就退出，
        // 由已有实例抬起卡片（若本次是用户手动打开）。正常退出 exit 0，不会触发 KeepAlive。
        if let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
        ).first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            if !ProcessInfo.processInfo.arguments.contains("--autostart") {
                DistributedNotificationCenter.default().postNotificationName(
                    singleInstanceRaiseName, object: nil, userInfo: nil, deliverImmediately: true
                )
                running.activate(options: [.activateAllWindows])
            }
            NSApp.terminate(nil)
            return
        }

        let store: TaskStore
        do {
            store = try TaskStore()
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "西窗启动失败"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        self.store = store
        viewModel = CardViewModel(store: store)
        cardViewController = CardViewController(viewModel: viewModel)
        cardViewController.preferredContentSize = PanelGeometry.savedSize()
        cardViewController.onRequestDismiss = { [weak self] in
            self?.lowerToDesktop()
        }

        panel = FloatingPanel()
        panel.contentViewController = cardViewController
        panel.setContentSize(PanelGeometry.savedSize())

        restoreFrame()
        applyDesktopLevel()

        // 置底常驻：默认不抢焦点；但用户在系统已运行很久后主动打开 App 时，
        // 短暂浮起一次给出可见反馈，失焦后自动沉底。登录自启 / --autostart 静默。
        panel.orderFrontRegardless()
        if shouldRaiseOnLaunch() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.raiseForInput()
            }
        }

        Notifier.shared.start()
        migrateLegacyLoginAgentIfNeeded()

        setupStatusItem()
        setupHotKey()
        observeWindowMovement()
        observeResignKey()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSingleInstanceRaise),
            name: singleInstanceRaiseName,
            object: nil
        )

        // 调试 / 截图用：--settings 启动即打开设置窗口。
        if ProcessInfo.processInfo.arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.openSettings()
            }
        }

        // 冷启动时由 URL scheme 唤起：等 store / 卡片就绪后再落任务。
        if !pendingURLs.isEmpty {
            let queued = pendingURLs
            pendingURLs.removeAll()
            DispatchQueue.main.async { [weak self] in
                queued.forEach { self?.handleDocketURL($0) }
            }
        }
    }

    // MARK: - docket:// URL scheme（v0.8 遗留 #2）

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.store != nil else {
                self.pendingURLs.append(contentsOf: urls)
                return
            }
            urls.forEach { self.handleDocketURL($0) }
        }
    }

    @MainActor
    private func handleDocketURL(_ url: URL) {
        guard let store else { pendingURLs.append(url); return }
        do {
            let req = try DocketURL.parse(url)
            _ = try store.add(
                title: req.title,
                note: req.note,
                kind: req.kind,
                dueAt: req.dueAt,
                prompt: req.prompt,
                priority: req.priority,
                assignee: req.assignee,
                source: "cli",
                inputLinks: req.inputLinks,
                attachments: req.attachments,
                acceptance: req.acceptance,
                reviewRequired: req.reviewRequired,
                tags: req.tags,
                project: req.project
            )
            viewModel?.reload()
            raiseForInput()
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "西窗链接无法创建任务"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    @objc private func handleSingleInstanceRaise() {
        DispatchQueue.main.async { [weak self] in
            self?.raiseForInput()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        raiseForInput()
        return true
    }

    /// App 重新激活（含 ⌥⌘T 唤起）时重读数据库，让 dk / 外部写入尽快出现。
    func applicationDidBecomeActive(_ notification: Notification) {
        viewModel?.reload()
    }

    // MARK: - 启动方式判断

    /// LaunchAgent 登录自启会携带 `--autostart`，一律静默置底；旧版登录项无参数启动时，
    /// 仍用开机时长启发式兜底：开机后 90 秒内被视为登录自启，其余视为手动打开。
    /// 边缘情况：开机 90 秒内手动打开可能被当作自启，可用 ⌥⌘T 唤起。
    private func shouldRaiseOnLaunch() -> Bool {
        if ProcessInfo.processInfo.arguments.contains("--autostart") { return false }
        if let boot = Self.bootTime(), Date().timeIntervalSince(boot) < 90 { return false }
        return true
    }

    private static func bootTime() -> Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        let result = sysctl(&mib, 2, &boot, &size, nil, 0)
        guard result == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }

    // MARK: - 层级与显隐

    private func applyDesktopLevel() {
        panel.level = desktopLevel
    }

    /// 回落桌面置底层，并放弃输入焦点。
    private func lowerToDesktop() {
        panel.makeFirstResponder(nil)
        panel.level = desktopLevel
    }

    /// 临时浮起并聚焦输入（全局快捷键 / 菜单栏 / 主动打开）；失焦后自动回落。
    @objc func raiseForInput() {
        if !panel.isVisible {
            panel.orderFront(nil)
        }
        panel.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        cardViewController.focusComposer()
    }

    @objc func toggleQuickEntry() {
        raiseForInput()
    }

    /// 菜单栏「查看历史」：复用同一卡片，展开已完成区并滚到 header；不新开窗口或页面。
    @objc private func showHistory() {
        if !panel.isVisible {
            panel.orderFront(nil)
        }
        panel.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        cardViewController.revealHistory()
    }

    /// 菜单栏：把卡片放回桌面层（回到桌面即可见，不压其他窗口）。
    @objc private func showOnDesktop() {
        lowerToDesktop()
        applyDesktopLevel()
        panel.orderFrontRegardless()
    }

    @objc private func hideCard() {
        panel.orderOut(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - 登录自启（用户级 LaunchAgent，零付费路线）

    private var loginAgentLabel: String {
        LoginAgentLabel.appLabel(bundleId: Bundle.main.bundleIdentifier)
    }

    private var loginAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents")
            .appendingPathComponent("\(loginAgentLabel).plist")
    }

    private var launchdDomain: String {
        "gui/\(getuid())"
    }

    private var launchAtLoginEnabled: Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: loginAgentPlistURL.path) else { return false }
        return launchctlIsLoaded()
    }

    private func launchctlIsLoaded() -> Bool {
        let result = runLaunchctl(["print", "\(launchdDomain)/\(loginAgentLabel)"])
        return result.status == 0
    }

    @discardableResult
    private func runLaunchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (6, error.localizedDescription)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let out = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let err = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, [out, err].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private func writeLoginAgentPlist() throws -> URL {
        let fm = FileManager.default
        let logsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Docket")
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let launchDir = loginAgentPlistURL.deletingLastPathComponent()
        try fm.createDirectory(at: launchDir, withIntermediateDirectories: true)
        let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        let payload: [String: Any] = [
            "Label": loginAgentLabel,
            "ProgramArguments": [executable, "--autostart"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "StandardOutPath": logsDir.appendingPathComponent("app.log").path,
            "StandardErrorPath": logsDir.appendingPathComponent("app.err.log").path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        try data.write(to: loginAgentPlistURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loginAgentPlistURL.path)
        return loginAgentPlistURL
    }

    /// v0.4 及以前把登录自启 label 拼成了 `com.pengjuan.docket).app`（多一个右括号）。
    /// 发现旧 label 的 plist 或已加载服务时，先按新 label 写 plist 并 bootstrap 接管，
    /// 再 bootout 旧服务、删除旧 plist，保留用户原本「已开启自启」的状态。
    private func migrateLegacyLoginAgentIfNeeded() {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        for legacy in LoginAgentLabel.legacyAppLabels where legacy != loginAgentLabel {
            let legacyPlist = dir.appendingPathComponent("\(legacy).plist")
            let legacyLoaded = runLaunchctl(["print", "\(launchdDomain)/\(legacy)"]).status == 0
            guard legacyLoaded || fm.fileExists(atPath: legacyPlist.path) else { continue }
            NSLog("Docket: 迁移旧登录自启 label \(legacy) → \(loginAgentLabel)")
            do {
                let newPlist = try writeLoginAgentPlist()
                if launchctlIsLoaded() {
                    _ = runLaunchctl(["bootout", "\(launchdDomain)/\(loginAgentLabel)"])
                }
                let result = runLaunchctl(["bootstrap", launchdDomain, newPlist.path])
                if result.status != 0 && !launchctlIsLoaded() {
                    NSLog("Docket: 迁移后 bootstrap 新 label 失败：\(result.output)")
                }
            } catch {
                NSLog("Docket: 迁移写新 plist 失败：\(error.localizedDescription)")
            }
            if legacyLoaded {
                _ = runLaunchctl(["bootout", "\(launchdDomain)/\(legacy)"])
            }
            try? fm.removeItem(at: legacyPlist)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        if launchAtLoginEnabled {
            let result = runLaunchctl(["bootout", "\(launchdDomain)/\(loginAgentLabel)"])
            if result.status != 0 && launchctlIsLoaded() {
                showLoginItemAlert("登录自启停用失败", detail: result.output.isEmpty ? "launchctl bootout 失败。" : result.output)
                updateLoginItemMenuItem()
                return
            }
            try? FileManager.default.removeItem(at: loginAgentPlistURL)
        } else {
            do {
                let plistURL = try writeLoginAgentPlist()
                // 若旧服务残留，先卸载再重新加载，避免 bootstrap 报 already loaded。
                if launchctlIsLoaded() {
                    _ = runLaunchctl(["bootout", "\(launchdDomain)/\(loginAgentLabel)"])
                }
                let result = runLaunchctl(["bootstrap", launchdDomain, plistURL.path])
                if result.status != 0 && !launchctlIsLoaded() {
                    try? FileManager.default.removeItem(at: plistURL)
                    showLoginItemAlert(
                        "登录自启设置失败",
                        detail: "\(result.output.isEmpty ? "launchctl bootstrap 失败。" : result.output)\n可在「系统设置 → 通用 → 登录项」中检查，或改用 scripts/install.sh。"
                    )
                }
            } catch {
                showLoginItemAlert("登录自启设置失败", detail: "\(error.localizedDescription)\n可在「系统设置 → 通用 → 登录项」中手动添加西窗。")
            }
        }
        updateLoginItemMenuItem()
    }

    private func showLoginItemAlert(_ message: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func updateLoginItemMenuItem() {
        loginItemMenuItem?.state = launchAtLoginEnabled ? .on : .off
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateLoginItemMenuItem()
        groupMenuItem?.state = viewModel?.groupByProject == true ? .on : .off
    }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 菜单栏图标用西窗品牌四格窗（模板图，随系统菜单栏明暗自动反色），替换原系统 checklist 符号。
        item.button?.image = BrandMarkView.statusBarImage(pointSize: 18)
        item.button?.setAccessibilityLabel("西窗 Docket")

        let menu = NSMenu()

        let quickItem = NSMenuItem(
            title: "快速添加  ⌥⌘T",
            action: #selector(raiseForInput),
            keyEquivalent: ""
        )
        quickItem.target = self
        menu.addItem(quickItem)

        let quickNewItem = NSMenuItem(
            title: "快速新建…",
            action: #selector(quickNewTask),
            keyEquivalent: ""
        )
        quickNewItem.target = self
        menu.addItem(quickNewItem)

        let groupItem = NSMenuItem(
            title: "按项目分组",
            action: #selector(toggleGroupByProject),
            keyEquivalent: ""
        )
        groupItem.target = self
        menu.addItem(groupItem)
        let silentItem = NSMenuItem(title: "免打扰时段（22:00–08:00）", action: #selector(toggleSilentHours), keyEquivalent: "")
        silentItem.target = self
        menu.addItem(silentItem)
        silentMenuItem = silentItem
        groupMenuItem = groupItem

        let historyItem = NSMenuItem(
            title: "查看历史",
            action: #selector(showHistory),
            keyEquivalent: ""
        )
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(NSMenuItem.separator())

        let showItem = NSMenuItem(title: "显示在桌面层", action: #selector(showOnDesktop), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        let hideItem = NSMenuItem(title: "隐藏卡片", action: #selector(hideCard), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        let loginItem = NSMenuItem(
            title: "登录时自动启动",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = launchAtLoginEnabled ? .on : .off
        menu.addItem(loginItem)
        loginItemMenuItem = loginItem

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: "关于西窗", action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(title: "退出西窗", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// v1.3：菜单栏角标显示「等人回答 + 待验收」需要人处理的数量。
    @MainActor
    func updateMenuBarBadge(count: Int) {
        guard let button = statusItem?.button else { return }
        button.title = count > 0 ? " \(count)" : ""
        button.imagePosition = count > 0 ? .imageLeading : .imageOnly
    }

    /// v1.3：菜单栏快速新建（短输入框；支持「；」多条、#标签、project:名、/模板）。
    @MainActor
    @objc private func toggleSilentHours() {
        let key = "Docket.silentHoursEnabled.v1"
        let next = !UserDefaults.standard.bool(forKey: key)
        UserDefaults.standard.set(next, forKey: key)
        silentMenuItem?.state = next ? .on : .off
        let alert = NSAlert()
        alert.messageText = next ? "已开启免打扰 22:00–08:00" : "已关闭免打扰"
        alert.informativeText = next ? "时段内到点提醒不弹出、不积压；可在终端用 defaults 调整起止小时。" : ""
        alert.runModal()
    }

    @MainActor
    @objc private func quickNewTask() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "快速新建任务"
        alert.informativeText = "支持自然语言时间；多条用「；」分隔；可写 #标签 project:项目，或 /模板id 套用模板。"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "明天下午3点 整理周报 #运营 project:官网"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let vm = viewModel {
            let out = vm.add(title: field.stringValue)
            if let err = out.error {
                let warn = NSAlert(); warn.messageText = "未创建"; warn.informativeText = err; warn.runModal()
            }
        }
    }

    @MainActor
    @objc private func toggleGroupByProject() {
        guard let vm = viewModel else { return }
        vm.groupByProject.toggle()
        groupMenuItem?.state = vm.groupByProject ? .on : .off
    }

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(store: viewModel.store)
        }
        settingsController?.showWindow(nil)
    }

    @objc private func openAbout() {
        openSettings()
        settingsController?.showAbout()
    }

    // MARK: - 全局快捷键

    private func setupHotKey() {
        // kVK_ANSI_T = 0x11；⌥⌘T。
        hotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_T),
            modifiers: UInt32(cmdKey | optionKey)
        ) { [weak self] in
            self?.raiseForInput()
        }
        if hotKey == nil {
            NSLog("Docket: 全局快捷键 ⌥⌘T 注册失败，可能被其他 App 占用")
        }
    }

    // MARK: - 位置记忆、多屏与左右吸边

    private func observeWindowMovement() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleSnap()
        }
    }

    private func observeResignKey() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.lowerToDesktop() }
        }
    }

    private func screenAtMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSPointInRect(mouse, $0.frame) }
    }

    private func scheduleSnap() {
        snapWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.snapAndSave()
        }
        snapWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func snapAndSave() {
        // 锁定位置后不吸边、不持久化拖动结果（此时背景拖动本身也已关闭）。
        if UserDefaults.standard.bool(forKey: CardViewController.lockKey) { return }

        saveOrigin()

        guard let screen = panel.screen ?? screenAtMouse() ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = panel.frame
        let threshold: CGFloat = 28

        var targetX = frame.origin.x
        if frame.minX <= visible.minX + threshold {
            targetX = visible.minX + 8
        } else if frame.maxX >= visible.maxX - threshold {
            targetX = visible.maxX - frame.width - 8
        }

        guard abs(targetX - frame.origin.x) > 0.5 else { return }
        frame.origin.x = targetX

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            self?.saveOrigin()
        }
    }

    private func restoreFrame() {
        let size = PanelGeometry.savedSize()

        if let originString = UserDefaults.standard.string(forKey: positionKey) {
            let origin = NSPointFromString(originString)
            if let screen = NSScreen.screens.first(where: { NSPointInRect(origin, $0.visibleFrame) }) {
                let visible = screen.visibleFrame
                var frame = panel.frame
                frame.origin = origin
                frame.size = size
                if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width - 8 }
                if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height - 8 }
                if frame.minX < visible.minX { frame.origin.x = visible.minX + 8 }
                if frame.minY < visible.minY { frame.origin.y = visible.minY + 8 }
                panel.setFrame(frame, display: false)
                return
            }
        }

        let visible = (screenAtMouse() ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(
            NSRect(
                x: visible.maxX - size.width - 24,
                y: visible.maxY - size.height - 24,
                width: size.width,
                height: size.height
            ),
            display: false
        )
    }

    private func saveOrigin() {
        UserDefaults.standard.set(
            NSStringFromPoint(panel.frame.origin),
            forKey: positionKey
        )
    }
}
