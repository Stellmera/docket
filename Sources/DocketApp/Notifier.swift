import AppKit
import UserNotifications
import DocketCore

/// v0.5.0 到点提醒：App 运行期间（含登录自启；macOS 睡眠唤醒后定时器恢复的下一轮）
/// 检测「已到点且没提醒过」的 pending / due 任务，发本机系统通知（banner + 提示音）。
/// - 需要用户在系统「通知」里授权；未授权或被拒绝时静默降级，卡片状态色/相对时间照常显示。
/// - 去重与窗口规则见 `ReminderPlanner`；`dk due` / tick / MCP 不负责弹通知。
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private let notifiedKeysDefaultsKey = "Docket.notifiedDue.v1"
    private let notifiedWaitingDefaultsKey = "Docket.notifiedWaitingHuman.v1"
    private let notifiedReviewDefaultsKey = "Docket.notifiedPendingReview.v1"
    private var started = false
    private var authorized = false
    // v1.3：进度通知聚合/节流（同一任务 60 秒内只发一条最新进度）
    private var lastProgressNotified: [String: (sig: String, at: Date)] = [:]
    private var pendingProgress: [String: (sig: String, title: String, at: Date)] = [:]

    /// v1.3 免打扰时段（设置页写入 UserDefaults；默认关闭，跨零点自动处理）。
    static var silentHoursEnabled: Bool { UserDefaults.standard.bool(forKey: "Docket.silentHoursEnabled.v1") }
    static var silentStartHour: Int { UserDefaults.standard.object(forKey: "Docket.silentStartHour.v1") as? Int ?? 22 }
    static var silentEndHour: Int { UserDefaults.standard.object(forKey: "Docket.silentEndHour.v1") as? Int ?? 8 }

    static func inSilentHours(now: Date = Date()) -> Bool {
        guard silentHoursEnabled else { return false }
        let h = Calendar.current.component(.hour, from: now)
        let s = max(0, min(23, silentStartHour)), e = max(0, min(23, silentEndHour))
        if s == e { return false }
        if s < e { return h >= s && h < e }
        return h >= s || h < e   // 跨零点：22:00–08:00
    }

    private func canNotify(now: Date = Date()) -> Bool {
        guard isRunningAsAppBundle, started, authorized else { return false }
        return !Self.inSilentHours(now: now)
    }

    private var isRunningAsAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() { super.init() }

    /// App 启动时调用一次：接管通知回调并请求授权（已决策过时系统不会重复弹窗）。
    func start() {
        guard isRunningAsAppBundle, !started else { return }
        started = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                self?.authorized = granted
                if let error {
                    NSLog("Docket notify auth error: \(error.localizedDescription)")
                }
            }
        }
    }

    /// 每次任务列表刷新（约 20 秒）、界面重建或 App 激活后调用。
    func reconcile(tasks: [DocketTask], now: Date = Date()) {
        guard isRunningAsAppBundle, started, authorized else { return }
        if Self.inSilentHours(now: now) {
            // 静默时段：到点提醒不弹、也不积压到早上集中轰炸；卡片与状态照常显示。
            return
        }
        let defaults = UserDefaults.standard
        var keys = Set(defaults.stringArray(forKey: notifiedKeysDefaultsKey) ?? [])
        keys = ReminderPlanner.pruned(keys, keeping: tasks)
        let due = ReminderPlanner.dueReminders(tasks: tasks, now: now, notifiedKeys: keys)
        guard !due.isEmpty else {
            save(keys)
            return
        }
        let center = UNUserNotificationCenter.current()
        for item in due {
            let content = UNMutableNotificationContent()
            content.title = "西窗 · 到点提醒"
            let stamp = Self.timeFormatter.string(from: item.dueAt)
            let kind = item.isAgent ? "Agent 任务" : "任务"
            content.body = "\(kind)：\(item.title)\n到点时间 \(stamp)"
            content.sound = .default
            let request = UNNotificationRequest(identifier: item.key, content: content, trigger: nil)
            center.add(request) { error in
                if let error {
                    NSLog("Docket notify add error: \(error.localizedDescription)")
                }
            }
            keys.insert(item.key)
        }
        save(keys)
    }

    /// v0.9.1：等人回答通知（每个任务每次提问一次）。
    func reconcileWaitingHuman(tasks: [DocketTask], now: Date = Date()) {
        guard canNotify(now: now) else { return }
        let waiting = tasks.filter { $0.status == .waitingHuman }
        let liveKeys = Set(waiting.map { waitingKey(for: $0) })
        let defaults = UserDefaults.standard
        var keys = Set(defaults.stringArray(forKey: notifiedWaitingDefaultsKey) ?? [])
        keys = keys.intersection(liveKeys)
        for task in waiting {
            let key = waitingKey(for: task)
            guard !keys.contains(key) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "西窗 · 等人回答"
            let who = task.waitingBy ?? task.claimedBy ?? task.assignee ?? "Agent"
            var body = "\(who) 等你拍板：\(task.title)"
            if let q = task.waitingQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                body += "\n\(q)"
            }
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { NSLog("Docket waiting notify error: \(error.localizedDescription)") }
            }
            keys.insert(key)
        }
        defaults.set(Array(keys).sorted(), forKey: notifiedWaitingDefaultsKey)
    }

    private func waitingKey(for task: DocketTask) -> String {
        let stamp = Int((task.waitingAt ?? task.updatedAt).timeIntervalSince1970)
        return "docket.waiting.\(task.id).\(stamp)"
    }

    /// v1.0.1：待验收通知（每次提交一次；人 accept/reject 后自动从去重集合移除）。
    func reconcilePendingReview(tasks: [DocketTask], now: Date = Date()) {
        guard canNotify(now: now) else { return }
        let pending = tasks.filter { $0.status == .pendingReview }
        let liveKeys = Set(pending.map { reviewKey(for: $0) })
        let defaults = UserDefaults.standard
        var keys = Set(defaults.stringArray(forKey: notifiedReviewDefaultsKey) ?? [])
        keys = keys.intersection(liveKeys)
        for task in pending {
            let key = reviewKey(for: task)
            guard !keys.contains(key) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "西窗 · 待验收"
            let who = task.claimedBy ?? task.assignee ?? "Agent"
            content.body = "\(who) 已提交：\(task.title)\n右键卡片可验收或退回。"
            content.sound = .default
            let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { NSLog("Docket review notify error: \(error.localizedDescription)") }
            }
            keys.insert(key)
        }
        defaults.set(Array(keys).sorted(), forKey: notifiedReviewDefaultsKey)
    }

    private func reviewKey(for task: DocketTask) -> String {
        let stamp = Int((task.completedAt ?? task.updatedAt).timeIntervalSince1970)
        return "docket.review.\(task.id).\(stamp)"
    }

    /// v0.9 到点必达：兜底唤醒通知（到点未认领）。每任务一次，与到点提醒分开标识。
    func notifyUnclaimed(_ task: DocketTask) {
        guard canNotify() else { return }
        let content = UNMutableNotificationContent()
        content.title = "西窗 · 到点未认领 ⚠"
        let who = task.assignee ?? "@未指派"
        var body = "Agent 任务：\(task.title)\n\(who) 到点未认领。"
        if task.nativeBound {
            body += "已超过原生定时宽限期，西窗本机兜底唤醒。"
        } else {
            body += "未绑定原生定时，西窗本机兜底唤醒；请运行 dk wake --agent \(who) 或发「1」处理。"
        }
        content.body = body
        content.sound = .default
        let identifier = "docket.wake.\(task.id).\(task.wakeAttempts)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("Docket wake notify error: \(error.localizedDescription)")
            }
        }
    }

    /// v1.0.0：租约到期回池通知（任务回 due，等待重新认领）。
    func notifyLeaseReclaimed(_ task: DocketTask) {
        guard canNotify() else { return }
        let content = UNMutableNotificationContent()
        content.title = "西窗 · 租约回池 ♻️"
        let who = task.progressNote ?? "原认领"
        content.body = "Agent 任务：\(task.title)\n\(who)，已回到待认领（due），可重新 claim。"
        content.sound = .default
        let stamp = Int(Date().timeIntervalSince1970)
        let request = UNNotificationRequest(identifier: "docket.lease.\(task.id).\(stamp)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { NSLog("Docket lease notify error: \(error.localizedDescription)") }
        }
    }

    /// v1.2：等人回答超时提醒一次（由 refreshTimer 在 scan 时调用并 mark）。
    func notifyWaitingOverdue(_ task: DocketTask) {
        guard canNotify() else { return }
        let content = UNMutableNotificationContent()
        content.title = "西窗 · 等人回答已超时"
        let who = task.waitingBy ?? task.claimedBy ?? task.assignee ?? "Agent"
        content.body = "\(who) 等你拍板已超过最晚时间：\(task.title)\n\(task.waitingQuestion ?? "")"
        content.sound = .default
        let identifier = "docket.waitingOverdue.\(task.id)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            if let error { NSLog("Docket overdue waiting notify error: \(error.localizedDescription)") }
        }
    }

    /// v1.3：进度通知聚合/节流——同一任务短时间多次进度只发最新一条（60 秒节流）。
    func observeProgress(tasks: [DocketTask], now: Date = Date()) {
        guard isRunningAsAppBundle, started, authorized else { return }
        for task in tasks where task.status == .running {
            let pct = task.progressPct.map { "\($0)%" } ?? ""
            let note = task.progressNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !pct.isEmpty || !note.isEmpty else { continue }
            let sig = pct + "|" + note
            let prev = lastProgressNotified[task.id]
            if prev?.sig == sig { pendingProgress.removeValue(forKey: task.id); continue }
            pendingProgress[task.id] = (sig, task.title, now)
            if let prev, now.timeIntervalSince(prev.at) < 60 { continue } // 60 秒窗口内先攒着
            if Self.inSilentHours(now: now) { continue }
            guard let latest = pendingProgress.removeValue(forKey: task.id) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "西窗 · 进度更新"
            content.body = "\(latest.title)\n" + ([pct, note].filter { !$0.isEmpty }.joined(separator: " · "))
            content.sound = .default
            let identifier = "docket.progress.\(task.id).\(Int(now.timeIntervalSince1970))"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                if let error { NSLog("Docket progress notify error: \(error.localizedDescription)") }
            }
            lastProgressNotified[task.id] = (latest.sig, now)
        }
    }

    /// 供自检/文档引用：目前已提醒键数量。
    var notifiedCount: Int {
        (UserDefaults.standard.stringArray(forKey: notifiedKeysDefaultsKey) ?? []).count
    }

    private func save(_ keys: Set<String>) {
        UserDefaults.standard.set(Array(keys).sorted(), forKey: notifiedKeysDefaultsKey)
    }

    // App 在前台（用户刚点开卡片）时也按 banner + 声音呈现：西窗常态置底不抢焦点。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()
}