import Foundation
import CryptoKit

/// v1.0.2 唤醒适配器：受控本地模板，默认关闭。
/// - 配置：~/Library/Application Support/Docket/wake.json（可用 DOCKET_WAKE_CONFIG 覆盖）。
///   结构：{"enabled": false, "allowed_template_ids": ["id"], "templates": [{"id":"id","agent":"@x","argv":["/abs/bin","{task_id}","{prompt_file}"],"timeout_seconds":15}]}
/// - 白名单：模板 id 必须同时出现在 allowed_template_ids 且已批准（批准记录绑定模板指纹，模板改动后失效）。
/// - 只对已注册且 active 的 assignee 执行；prompt 不拼入命令，仅通过 {task_id} / {prompt_file} 传入；
///   argv 以数组直接 exec，不走 shell；执行日志不记录 argv、prompt 与子进程输出。

public struct WakeTemplate: Codable, Sendable, Equatable {
    public let id: String
    public let agent: String
    public let argv: [String]
    public let timeoutSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case id, agent, argv
        case timeoutSeconds = "timeout_seconds"
    }

    public init(id: String, agent: String, argv: [String], timeoutSeconds: Int? = nil) {
        self.id = id
        self.agent = agent
        self.argv = argv
        self.timeoutSeconds = timeoutSeconds
    }

    public var effectiveTimeout: TimeInterval {
        TimeInterval(max(1, min(300, timeoutSeconds ?? 15)))
    }

    public var normalizedAgent: String {
        (try? AgentHandle.normalize(agent)) ?? agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct WakeConfig: Codable, Sendable {
    public let enabled: Bool?
    public let allowedTemplateIds: [String]?
    public let templates: [WakeTemplate]?

    enum CodingKeys: String, CodingKey {
        case enabled, templates
        case allowedTemplateIds = "allowed_template_ids"
    }

    public var isEnabled: Bool { enabled ?? false }
}

public struct WakeTemplateState: Sendable {
    public let template: WakeTemplate
    public let valid: Bool
    public let problems: [String]
    public let whitelisted: Bool
    public let approved: Bool
    public let fingerprint: String
    public let executable: Bool
}

public struct WakeDispatchResult: Sendable {
    public let taskId: String
    public let agent: String
    public let templateId: String
    public let status: String      // launched / ok / failed / timeout / error
    public let exitCode: Int?
    public let durationMs: Int?
    public let reason: String?

    public func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "task_id": taskId,
            "agent": agent,
            "template": templateId,
            "status": status,
        ]
        if let exitCode { obj["exit_code"] = exitCode }
        if let durationMs { obj["duration_ms"] = durationMs }
        if let reason { obj["reason"] = reason }
        return obj
    }
}

public struct WakeSkipped: Sendable {
    public let taskId: String
    public let reason: String

    public func jsonObject() -> [String: Any] { ["task_id": taskId, "reason": reason] }
}

public struct WakeDispatchSummary: Sendable {
    public var dispatched: [WakeDispatchResult] = []
    public var skipped: [WakeSkipped] = []
}

public enum WakeCmdDispatcher {
    public static let defaultTimeoutSeconds = 15

    // MARK: - 路径

    public static var configURL: URL {
        if let override = ProcessInfo.processInfo.environment["DOCKET_WAKE_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return DocketPaths.applicationSupportDirectory.appendingPathComponent("wake.json")
    }

    public static var approvalsURL: URL {
        if let override = ProcessInfo.processInfo.environment["DOCKET_WAKE_APPROVALS"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: configURL.path + ".approvals.json")
    }

    public static var logURL: URL {
        if let override = ProcessInfo.processInfo.environment["DOCKET_WAKE_LOG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return configURL.deletingLastPathComponent().appendingPathComponent("wake.log")
    }

    public static var promptsDirectoryURL: URL {
        configURL.deletingLastPathComponent().appendingPathComponent("wake-prompts")
    }

    private static let allowedPlaceholders: Set<String> = ["{task_id}", "{prompt_file}"]

    // MARK: - 加载与校验

    public static func loadConfig() -> WakeConfig? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        return try? JSONDecoder().decode(WakeConfig.self, from: data)
    }

    public static func loadApprovals() -> [String: String] {
        guard let data = try? Data(contentsOf: approvalsURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    public static func fingerprint(of template: WakeTemplate) -> String {
        let canonical = [
            template.id,
            template.normalizedAgent,
            String(template.timeoutSeconds ?? defaultTimeoutSeconds),
            template.argv.joined(separator: "\u{0}"),
        ].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func placeholders(in text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inside = false
        for ch in text {
            if ch == "{" { inside = true; current = "{" }
            else if ch == "}" && inside { current.append(ch); out.append(current); inside = false; current = "" }
            else if inside { current.append(ch) }
        }
        if inside { out.append(current + "<unclosed>") }
        return out
    }

    public static func validate(_ template: WakeTemplate) -> [String] {
        var problems: [String] = []
        let id = template.id
        if id.isEmpty || id.count > 64 {
            problems.append("模板 id 必须为 1–64 字符")
        } else if id.unicodeScalars.contains(where: { !(CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_") }) {
            problems.append("模板 id 仅允许字母、数字、.、-、_")
        }
        if template.normalizedAgent.isEmpty {
            problems.append("agent 不能为空")
        } else if (try? AgentHandle.normalize(template.agent)) == nil {
            problems.append("agent 署名非法")
        }
        if template.argv.isEmpty {
            problems.append("argv 不能为空")
        } else {
            let exe = template.argv[0]
            if !exe.hasPrefix("/") {
                problems.append("argv[0] 必须是绝对路径")
            }
            if !placeholders(in: exe).isEmpty {
                problems.append("argv[0] 不允许使用占位符")
            }
            if exe.contains("\u{0}") {
                problems.append("argv 不允许包含 NUL")
            }
            for arg in template.argv.dropFirst() {
                if arg.contains("\u{0}") { problems.append("argv 不允许包含 NUL") }
                for ph in placeholders(in: arg) where !allowedPlaceholders.contains(ph) {
                    problems.append("不支持的占位符：\(ph)（仅允许 {task_id} / {prompt_file}）")
                }
            }
        }
        if let t = template.timeoutSeconds, !(1...300).contains(t) {
            problems.append("timeout_seconds 必须在 1–300 之间")
        }
        return problems
    }

    /// 列出模板与状态（供 `dk wake-templates` 与批准流程使用）。
    public static func templateStates(config: WakeConfig? = nil, approvals: [String: String]? = nil) -> [WakeTemplateState] {
        guard let cfg = config ?? loadConfig() else { return [] }
        let approvedMap = approvals ?? loadApprovals()
        let whitelist = Set(cfg.allowedTemplateIds ?? [])
        let templates = cfg.templates ?? []
        var idCounts: [String: Int] = [:]
        for t in templates { idCounts[t.id, default: 0] += 1 }
        return templates.map { t in
            var problems = validate(t)
            if (idCounts[t.id] ?? 0) > 1 { problems.append("模板 id 重复") }
            let whitelisted = whitelist.contains(t.id)
            if !whitelisted { problems.append("不在 allowed_template_ids 白名单") }
            let fp = fingerprint(of: t)
            let approved = approvedMap[t.id] == fp
            if approvedMap[t.id] != nil && !approved { problems.append("模板已变更，需重新批准") }
            if approvedMap[t.id] == nil { problems.append("未批准") }
            let executable = cfg.isEnabled && whitelisted && approved && problems.isEmpty
            return WakeTemplateState(template: t, valid: validate(t).isEmpty, problems: problems,
                                     whitelisted: whitelisted, approved: approved,
                                     fingerprint: fp, executable: executable)
        }
    }

    /// 首次/变更确认：仅在用户明确同意后写入指纹；模板任何变更都会使批准失效。
    public static func approve(templateId: String) -> (ok: Bool, message: String) {
        guard let cfg = loadConfig() else { return (false, "未找到 wake.json 配置") }
        let states = templateStates(config: cfg, approvals: loadApprovals())
        guard let state = states.first(where: { $0.template.id == templateId }) else {
            return (false, "未找到模板：\(templateId)")
        }
        let scoped = cfg.allowedTemplateIds ?? []
        guard scoped.contains(templateId) else {
            return (false, "模板 \(templateId) 不在 allowed_template_ids 白名单，先加入配置再批准")
        }
        let blocking = validate(state.template)
        if !blocking.isEmpty { return (false, "模板校验失败：" + blocking.joined(separator: "；")) }
        var map = loadApprovals()
        map[templateId] = state.fingerprint
        guard let data = try? JSONEncoder().encode(map) else { return (false, "批准记录编码失败") }
        do {
            let url = approvalsURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return (true, "已批准模板 \(templateId)（指纹 \(state.fingerprint.prefix(12))…）")
        } catch {
            return (false, "写批准记录失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 候选与执行

    private static func markAttempt(store: TaskStore, taskId: String, templateId: String, now: Date) -> Bool {
        do {
            guard let updated = try store.recordWakeCmdAttempt(id: taskId, at: now) else { return false }
            _ = try store.appendEvent(taskId: updated.id, kind: "wake", actor: "system", text: "唤醒模板 \(templateId) 已启动")
            return true
        } catch { return false }
    }

    private static func writePromptFile(task: DocketTask) throws -> URL {
        let dir = promptsDirectoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let safeId = task.id.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") ? ch : "_"
        }.reduce(into: "") { $0.append($1) }
        let url = dir.appendingPathComponent("\(safeId).md")
        var lines: [String] = []
        lines.append("# 西窗唤醒指针 · 任务 \(task.id)")
        lines.append("")
        lines.append("- 标题：\(task.title)")
        if let due = task.dueAt { lines.append("- 到期：\(ISO8601DateFormatter().string(from: due))") }
        if let assignee = task.assignee { lines.append("- 署名：\(assignee)") }
        if let acceptance = task.acceptance, !acceptance.isEmpty { lines.append("- 验收：\(acceptance)") }
        lines.append("")
        lines.append("## 给 Agent 的指令（仅文本，不参与命令拼接）")
        lines.append(task.prompt ?? "（无）")
        lines.append("")
        lines.append("## 回写方式")
        lines.append("- 查看：`dk show \(task.id) --json`")
        lines.append("- 认领：`dk claim \(task.id) --agent @你的署名`")
        lines.append("- 完成：`dk done \(task.id) --agent @你的署名 --proof /绝对路径/产出文件`")
        lines.append("- 做不了：`dk fail \(task.id) --agent @你的署名 --reason \"原因\"`")
        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private static func substitute(_ arg: String, taskId: String, promptPath: String) -> String {
        arg.replacingOccurrences(of: "{task_id}", with: taskId)
            .replacingOccurrences(of: "{prompt_file}", with: promptPath)
    }

    private static func execute(template: WakeTemplate, taskId: String, agent: String, promptURL: URL) -> WakeDispatchResult {
        let argv = template.argv.map { substitute($0, taskId: taskId, promptPath: promptURL.path) }
        let exeURL = URL(fileURLWithPath: argv[0])
        guard FileManager.default.isExecutableFile(atPath: exeURL.path) else {
            return WakeDispatchResult(taskId: taskId, agent: agent, templateId: template.id,
                                      status: "error", exitCode: nil, durationMs: nil, reason: "argv[0] 不可执行")
        }
        let process = Process()
        process.executableURL = exeURL
        process.arguments = Array(argv.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["DOCKET_TASK_ID"] = taskId
        env["DOCKET_AGENT"] = agent
        env["DOCKET_PROMPT_FILE"] = promptURL.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let started = Date()
        do {
            try process.run()
        } catch {
            return WakeDispatchResult(taskId: taskId, agent: agent, templateId: template.id,
                                      status: "error", exitCode: nil, durationMs: nil, reason: "无法启动：\(error.localizedDescription)")
        }
        let deadline = Date().addingTimeInterval(template.effectiveTimeout)
        var timedOut = false
        while process.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            timedOut = true
            process.terminate()
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace {
                usleep(20_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let code = Int(process.terminationStatus)
        if timedOut {
            return WakeDispatchResult(taskId: taskId, agent: agent, templateId: template.id,
                                      status: "timeout", exitCode: code, durationMs: elapsed, reason: nil)
        }
        return WakeDispatchResult(taskId: taskId, agent: agent, templateId: template.id,
                                  status: code == 0 ? "ok" : "failed", exitCode: code, durationMs: elapsed, reason: nil)
    }

    private static let logLock = NSLock()

    private static func appendLog(_ result: WakeDispatchResult) {
        var obj: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "event": "wake_cmd",
            "task_id": result.taskId,
            "agent": result.agent,
            "template": result.templateId,
            "status": result.status,
        ]
        if let code = result.exitCode { obj["exit_code"] = code }
        if let ms = result.durationMs { obj["duration_ms"] = ms }
        if let reason = result.reason { obj["reason"] = reason }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        logLock.lock()
        defer { logLock.unlock() }
        let url = logURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    private struct Plan {
        let task: DocketTask
        let template: WakeTemplate
        let promptURL: URL
    }

    /// 生成可执行计划并在调用线程完成标记；返回计划与跳过原因。
    private static func plan(store: TaskStore, now: Date) -> ([Plan], [WakeSkipped]) {
        guard let cfg = loadConfig(), cfg.isEnabled else { return ([], []) }
        let states = templateStates(config: cfg, approvals: loadApprovals())
        let tasks: [DocketTask]
        do { tasks = try store.tasks(includeDone: false) } catch { return ([], []) }

        // 按 id 顺序稳定挑选；重复 id 已在校验阶段判无效。
        var plans: [Plan] = []
        var skipped: [WakeSkipped] = []
        let candidates = tasks.filter { $0.kind == .agent && ($0.status == .pending || $0.status == .due) }
            .sorted {
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture)
            }
        for task in candidates {
            guard let due = task.dueAt, due <= now else { continue }
            if task.nativeBound {
                skipped.append(WakeSkipped(taskId: task.id, reason: "native_bound"))
                continue
            }
            if task.wakeMode == "wake_cmd", let last = task.lastWakeAt, last >= due {
                skipped.append(WakeSkipped(taskId: task.id, reason: "already_attempted"))
                continue
            }
            guard let assignee = task.assignee, !assignee.isEmpty else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "no_assignee"))
                continue
            }
            let normalized = (try? AgentHandle.normalize(assignee)) ?? assignee.lowercased()
            let matching = states.filter { $0.template.normalizedAgent == normalized }
            guard !matching.isEmpty else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "no_template"))
                continue
            }
            guard let chosen = matching.first(where: { $0.executable }) else {
                let reasons = matching.flatMap { $0.problems }.joined(separator: ";")
                skipped.append(WakeSkipped(taskId: task.id, reason: "template_not_ready: \(reasons)"))
                continue
            }
            let agentRecord: RegisteredAgent?
            do { agentRecord = try store.agent(handle: assignee) } catch { agentRecord = nil }
            guard let registered = agentRecord else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "agent_not_registered"))
                continue
            }
            guard registered.status == "active" else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "agent_inactive"))
                continue
            }
            guard let updated = try? store.task(id: task.id) else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "task_missing"))
                continue
            }
            // 标记成功后才执行：一次到期周期只触发一次。
            guard markAttempt(store: store, taskId: task.id, templateId: chosen.template.id, now: now) else {
                skipped.append(WakeSkipped(taskId: task.id, reason: "already_attempted"))
                continue
            }
            do {
                let promptURL = try writePromptFile(task: updated)
                plans.append(Plan(task: updated, template: chosen.template, promptURL: promptURL))
            } catch {
                let result = WakeDispatchResult(taskId: task.id, agent: assignee, templateId: chosen.template.id,
                                                status: "error", exitCode: nil, durationMs: nil,
                                                reason: "写指针文件失败：\(error.localizedDescription)")
                appendLog(result)
                skipped.append(WakeSkipped(taskId: task.id, reason: "prompt_file_error"))
            }
        }
        return (plans, skipped)
    }

    /// 同步执行一轮（CLI `dk wake-dispatch` 与测试）。
    public static func dispatchSync(store: TaskStore, now: Date = Date()) -> WakeDispatchSummary {
        let (plans, skips) = plan(store: store, now: now)
        var summary = WakeDispatchSummary(dispatched: [], skipped: skips)
        for p in plans {
            let result = execute(template: p.template, taskId: p.task.id,
                                 agent: p.task.assignee ?? p.template.agent, promptURL: p.promptURL)
            appendLog(result)
            summary.dispatched.append(result)
        }
        return summary
    }

    /// App 定时调用：主线程只做轻量计划与标记，子进程在后台队列执行并写日志。
    @discardableResult
    public static func dispatchAsync(store: TaskStore, now: Date = Date()) -> WakeDispatchSummary {
        let (plans, skips) = plan(store: store, now: now)
        guard !plans.isEmpty else { return WakeDispatchSummary(dispatched: [], skipped: skips) }
        var launched: [WakeDispatchResult] = []
        for p in plans {
            let agent = p.task.assignee ?? p.template.agent
            let pending = WakeDispatchResult(taskId: p.task.id, agent: agent, templateId: p.template.id,
                                             status: "launched", exitCode: nil, durationMs: nil, reason: nil)
            launched.append(pending)
            DispatchQueue.global(qos: .utility).async {
                let result = execute(template: p.template, taskId: p.task.id, agent: agent, promptURL: p.promptURL)
                appendLog(result)
            }
        }
        return WakeDispatchSummary(dispatched: launched, skipped: skips)
    }
}