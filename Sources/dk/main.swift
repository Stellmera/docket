import Foundation
import DocketCore

// dk —— 西窗 Docket 的命令行单一写入口（v0.3a 机器契约）。
// 文本模式保持向后兼容；--json 时 stdout 只输出一个 JSON 对象，人类错误走 stderr。
// 时间输入按本机时区解析；落库/输出统一 UTC ISO8601。

let rawArgs = Array(CommandLine.arguments.dropFirst())
let wantsJSON = rawArgs.contains("--json")
let boolFlags: Set<String> = ["json", "all", "retry", "review", "priority", "dry-run", "revert", "yes", "confirm", "mark", "merge", "replace", "archived", "include-archived", "list", "enabled", "help", "run", "quiet", "json-only", "markdown", "clear", "from-task"]

func fail(_ message: String, code: Int32 = 1, errorCode: String = "usage_error", id: String? = nil) -> Never {
    if wantsJSON {
        var obj: [String: Any] = [
            "schema_version": "v0.3",
            "error": errorCode,
            "message": message,
        ]
        if let id { obj["id"] = id }
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    } else {
        FileHandle.standardError.write(Data("错误：\(message)\n".utf8))
    }
    exit(code)
}

func handleStoreError(_ error: Error, id: String? = nil) -> Never {
    guard let e = error as? TaskStoreError else {
        fail(error.localizedDescription, code: 6, errorCode: "environment", id: id)
    }
    switch e {
    case .taskNotFound(let tid):
        fail(e.localizedDescription, code: 2, errorCode: "not_found", id: tid)
    case .conflict:
        fail(e.localizedDescription, code: 3, errorCode: "conflict", id: id)
    case .agentCompletionWithoutProof:
        fail(e.localizedDescription, code: 4, errorCode: "proof_invalid", id: id)
    case .invalidPriority, .invalidArgument:
        fail(e.localizedDescription, code: 1, errorCode: "invalid_argument", id: id)
    case .execFailed(let m):
        let lower = m.lowercased()
        if lower.contains("busy") || lower.contains("locked") {
            fail(e.localizedDescription, code: 5, errorCode: "busy", id: id)
        }
        fail(e.localizedDescription, code: 6, errorCode: "environment", id: id)
    case .openFailed, .prepareFailed, .bindFailed:
        fail(e.localizedDescription, code: 6, errorCode: "environment", id: id)
    }
}

func parseDate(_ text: String) -> Date? {
    let formatters = ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"].map { fmt -> DateFormatter in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = fmt
        return f
    }
    for f in formatters {
        if let d = f.date(from: text) { return d }
    }
    return nil
}

func parsePriority(_ text: String) -> Int? {
    let normalized = text.lowercased().trimmingCharacters(in: .whitespaces)
    if normalized.hasPrefix("p"), let n = Int(normalized.dropFirst()), (0...3).contains(n) {
        return n
    }
    if let n = Int(normalized), (0...3).contains(n) { return n }
    return nil
}

func parseDuration(_ text: String) -> TimeInterval? {
    let s = text.lowercased().trimmingCharacters(in: .whitespaces)
    let numberPart = s.prefix { $0.isNumber }
    guard let value = Double(numberPart) else { return nil }
    let unit = s.dropFirst(numberPart.count)
    switch unit {
    case "m", "min", "minute", "minutes", "分钟":
        return value * 60
    case "h", "hour", "hours", "小时":
        return value * 3600
    case "d", "day", "days", "天":
        return value * 86400
    default:
        return nil
    }
}

/// 从参数数组取 `--key value` / `--flag`（布尔）并返回位置参数。
func parseOptions(_ input: [String], flags: Set<String> = boolFlags) -> (positionals: [String], options: [String: String]) {
    var positionals: [String] = []
    var options: [String: String] = [:]
    var i = 0
    while i < input.count {
        let token = input[i]
        if token.hasPrefix("--") {
            let key = String(token.dropFirst(2))
            if let eq = key.firstIndex(of: "=") {
                let k = String(key[..<eq])
                options[k] = String(key[key.index(after: eq)...])
                i += 1
            } else if flags.contains(key) {
                options[key] = "1"
                i += 1
            } else if i + 1 < input.count {
                options[key] = input[i + 1]
                i += 2
            } else {
                fail("选项 --\(key) 缺少值")
            }
        } else {
            positionals.append(token)
            i += 1
        }
    }
    return (positionals, options)
}

let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

func dueLabel(_ date: Date?) -> String {
    guard let date else { return "" }
    let cal = Calendar.current
    let hm = DateFormatter()
    hm.locale = Locale(identifier: "zh_CN")
    hm.dateFormat = "HH:mm"

    if cal.isDateInToday(date) { return "今天 \(hm.string(from: date))" }
    if cal.isDateInTomorrow(date) { return "明天 \(hm.string(from: date))" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M月d日 HH:mm"
    return f.string(from: date)
}

func taskJSON(_ t: DocketTask) -> [String: Any] {
    func str(_ s: String?) -> Any { s ?? NSNull() }
    func date(_ d: Date?) -> Any { d.map { isoFormatter.string(from: $0) } ?? NSNull() }
    let proofExists: Any = {
        guard let p = t.outputPath, !p.isEmpty else { return NSNull() }
        let expanded = (p as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) && !isDir.boolValue
    }()
    return [
        "id": t.id,
        "title": t.title,
        "note": str(t.note),
        "kind": t.kind.rawValue,
        "due_at": date(t.dueAt),
        "status": t.status.rawValue,
        "priority": t.priority,
        "assignee": str(t.assignee),
        "claimed_by": str(t.claimedBy),
        "progress_note": str(t.progressNote),
        "progress_pct": t.progressPct.map { $0 as Any } ?? NSNull(),
        "heartbeat_at": date(t.heartbeatAt),
        "output_path": str(t.outputPath),
        "completed_by": str(t.completedBy),
        "completed_at": date(t.completedAt),
        "retry_count": t.retryCount,
        "defer_count": t.deferCount,
        "deferred_from": date(t.deferredFrom),
        "source": t.source,
        "external_ref": str(t.externalRef),
        "idempotency_key": str(t.idempotencyKey),
        "prompt": str(t.prompt),
        "recurrence": recurrenceJSONValue(t.recurrence),
        "recurrence_mode": str(t.recurrenceMode),
        "parent_id": str(t.parentId),
        "occurrence_key": str(t.occurrenceKey),
        "created_at": date(t.createdAt),
        "updated_at": date(t.updatedAt),
        "input_links": t.inputLinks,
        "attachments": t.attachments,
        "acceptance": str(t.acceptance),
        "native_bound": t.nativeBound,
        "native_ref": str(t.nativeRef),
        "native_bound_by": str(t.nativeBoundBy),
        "native_bound_at": date(t.nativeBoundAt),
        "wake_mode": str(t.wakeMode),
        "wake_attempts": t.wakeAttempts,
        "last_wake_at": date(t.lastWakeAt),
        "needs_native_sync": t.needsNativeSync,
        "needs_wake": t.isOverdueUnclaimed,
        "waiting_from": str(t.waitingFrom),
        "waiting_question": str(t.waitingQuestion),
        "waiting_by": str(t.waitingBy),
        "waiting_at": date(t.waitingAt),
        "waiting_answer": str(t.waitingAnswer),
        "lease_expires_at": date(t.leaseExpiresAt),
        "lease_seconds": t.leaseSeconds ?? NSNull(),
        "review_required": t.reviewRequired,
        "depends_on": t.dependsOn,
        "tags": t.tags,
        "project": t.project ?? NSNull(),
        "archived_at": date(t.archivedAt),
        "waiting_deadline_at": date(t.waitingDeadlineAt),
        "waiting_reminded_at": date(t.waitingRemindedAt),
        "output_exists": proofExists,
    ]
}

func eventJSON(_ e: TaskEvent) -> [String: Any] {
    [
        "id": e.id,
        "task_id": e.taskId,
        "kind": e.kind,
        "actor": e.actor ?? NSNull(),
        "text": e.text ?? NSNull(),
        "created_at": isoFormatter.string(from: e.createdAt),
    ]
}

func recurrenceJSONValue(_ raw: String?) -> Any {
    guard let raw, !raw.isEmpty else { return NSNull() }
    if let data = raw.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) {
        return obj
    }
    return raw
}

func encodeRecurrence(_ rec: NaturalRecurrence) -> String? {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    guard let data = try? enc.encode(rec) else { return nil }
    return String(data: data, encoding: .utf8)
}

func humanWarnings(_ codes: [String]) -> String {
    let map: [String: String] = [
        "assumed_period_time": "没写具体时刻，已按时段默认时间处理，可改",
        "rolled": "今天的时间已过，已顺延到明天同一时刻",
        "ambiguous": "12 点按 12:00 处理；若指晚上，请写「晚上十二点」",
    ]
    return codes.map { map[$0] ?? $0 }.joined(separator: "；")
}

func emitJSON(_ object: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    } else {
        fail("JSON 序列化失败", code: 6, errorCode: "environment")
    }
}

/// 原生定时同步语：交给客户端原生定时任务（如小浣熊 create_scheduled_task、日历/提醒事项）当内容；
/// 原生到点触发该 Agent 时，它会照着先把西窗任务认领/完成，做到双轨同步。
func nativeSyncPrompt(for task: DocketTask) -> String {
    let env = ProcessInfo.processInfo.environment
    let handle = task.assignee ?? env["DOCKET_AGENT"] ?? "@我"
    let due = task.dueAt.map { dueLabel($0) } ?? "到点"
    if task.kind == .agent {
        return """
        【西窗任务 #\(task.id) · Agent 到点执行】「\(task.title)」到点了（\(due)）。你是西窗署名 \(handle)，请按西窗规则执行并把状态回写西窗：
        1) 认领：dk claim \(task.id) --agent \(handle)（或 MCP 工具 task_claim）；
        2) 完成事情，把结果写成文件；
        3) 回写完成：dk done \(task.id) --agent \(handle) --proof "<产出文件绝对路径>"（或 MCP 工具 task_complete）；
        3.5) 做到一半需要人拍板：dk claim 后运行 dk ask \(task.id) --agent \(handle) --question "<要人拍板的问题>" 进入等人回答，人回答后用 dk show \(task.id) 查看 waiting_answer 继续；
        4) 做不了：dk fail \(task.id) --agent \(handle) --reason "<原因>"。
        若你用客户端本地定时触发本条：建好后回写绑定，让西窗知道已有人管：dk native-bind \(task.id) --ref "<定时id>" --agent \(handle)。
        不要只把本地提醒划掉而西窗没有回写。
        """
    } else {
        return """
        【西窗提醒 #\(task.id) · 人到点提醒】「\(task.title)」到点了（\(due)）。
        这条只是提醒人，不是叫醒某个 Agent。请先提醒用户；提醒完成后回写西窗：dk done \(task.id) --by manual（或 MCP 工具 task_complete 只传 id）。
        用户要改期：dk defer \(task.id) 30m|1h|1d。不要只把本地提醒划掉而西窗仍是待办。
        """
    }
}

func emitTask(_ task: DocketTask, text: String, extra: [String: Any] = [:]) {
    if wantsJSON {
        var obj: [String: Any] = [
            "schema_version": "v0.3",
            "ok": true,
            "id": task.id,
            "task": taskJSON(task),
        ]
        for (k, v) in extra { obj[k] = v }
        emitJSON(obj)
    } else {
        print(text)
    }
}

let usage = """
dk — 西窗 Docket 命令行

用法：
  dk add "任务标题" [--at "yyyy-MM-dd HH:mm"] [--kind remind|agent] [--prompt "..."] [--note "..."] [--review]
                  [--priority P0|P1|P2|P3] [--assignee @x] [--source human|cli|mcp|cron|colon]
                  [--links "url1,url2"] [--attachments "/path/a,/path/b"] [--acceptance "..."]
                  [--external-ref "..."] [--idempotency-key "..."] [--json]
  dk list [--all] [--priority] [--json]
  dk due [--json]
  dk show <id> [--json]
  dk claim <id> --agent @x [--lease 30m|off] [--json]          （原子认领；--by 兼容）
  dk ask <id> --agent @x --question "..." [--json]   （执行中卡在等人拍板 → waiting_human）
  dk answer <id> --text "..." [--by human] [--json]  （人回答 → 回到原状态，答复写入 waiting_answer）
  dk progress <id> [--agent @x] --note "..." [--pct 0-100] [--json]
  dk done <id> [--by manual|agent] [--agent @x] [--proof <路径[:行]>] [--json]
  dk accept <id> [--note "..."] [--by human] [--json]   （验收通过 → done，备注写 accept 事件）
  dk reject <id> --reason "..." [--by human] [--json]    （验收退回：done→pending / running→due，原因写 reject 事件）
  dk comment <id> --text "..." [--actor human] [--json]  （卡片/人回一句，写 comment 事件，不改状态）
  dk renew <id> --agent @x [--lease 30m] [--json]         （running 任务续租：刷新 heartbeat 与 lease_expires_at）
  dk review <id> --on|--off [--json]                      （v1.0.1 验收关：开启后 agent 提交停在 pending_review）
  dk reclaim [--json]                                    （回收租约过期的 running 任务回 due，写事件）
  dk webhook-flush [--json]                              （处理 webhook 待投递队列；有 webhooks.json 时命令会自动拉起）
  dk fail <id> [--agent @x] --reason "..." [--retry] [--json]
  dk retry <id> [--json]
  dk reopen <id> [--json]                      （重新打开已完成任务 → pending）
  dk assign <id> --to @x [--json]
  dk native-bind <id> --ref <定时id> [--agent @x] [--json]   （Agent 回写原生定时已绑定）
  dk native-unbind <id> [--json]
  dk wake-mode <id> <auto|pull|notify|native|none> [--json]
  dk wake --agent @x [--claim] [--json]        （拉取模式：取已到点且属于 @x 的 agent 任务）
  dk wake-pending [--json]                     （到点未认领的 agent 任务）
  dk inbox --agent @x [--json]                 （@x 名下未完成任务）
  dk priority <id> <P0|P1|P2|P3> [--json]
  dk defer <id> <30m|1h|1d> [--json]
  dk connect --agent @x [--runtime trae] [--name "..."] [--json]   （注册 / 刷新 Agent 身份）
  dk connect --list [--json]                   （列出已入驻 Agent 与本机探测到的客户端）
  dk connect --all [--auto] [--write] [--json] （对探测到的客户端批量幂等接入）
  dk agents [--json]                           （已入驻 Agent 列表）
  dk wake-templates [--json]                   （v1.0.2 唤醒模板：白名单 / 校验 / 批准状态）
  dk wake-approve <模板id> [--json]            （确认启用/变更后的唤醒模板，需终端输入 yes）
  dk wake-dispatch [--json]                    （执行一轮到点任务的唤醒模板；默认无配置不动作）
  dk self-check [--agent @x] [--json]          （接入自检：dk 可用 / 身份在册 / 数据库）
  dk --version
  dk mcp [--self-check]                      （stdio MCP 服务器；stdout 只走 JSON-RPC）
  dk mcp-http [--port 47321]                 （本机 127.0.0.1 HTTP MCP 网关，手动启动；POST /mcp · GET /health）

退出码：0 成功/幂等命中；1 用法/参数；2 任务不存在；3 状态/认领冲突；
        4 proof 校验失败；5 数据库忙；6 环境/依赖错误。
"""

let dkVersion = "1.4.0"
var docketMcpSuppressWrites = false
if rawArgs.first == "--version" || rawArgs.first == "-v" || rawArgs.first == "version" {
    print("dk \(dkVersion)")
    exit(0)
}

guard let command = rawArgs.first, command != "--help", command != "-h" else {
    print(usage)
    exit(0)
}

// MCP 服务器自身不打开数据库：每次工具调用都复用同一个 dk 子进程与 --json 契约。
if command == "mcp" {
    runMCPServer(args: Array(rawArgs.dropFirst()))
}

// HTTP MCP 网关：仅监听 127.0.0.1，手动启动；同样不提前打开数据库。
if command == "mcp-http" {
    runMCPHTTPServer(args: Array(rawArgs.dropFirst()))
}

let store: TaskStore
do {
    store = try TaskStore()
} catch {
    fail(error.localizedDescription, code: 6, errorCode: "environment")
}

/// 本机探测到的已知客户端（只看目录是否存在，只读不写）。
func installedClientCandidates() -> [(runtime: String, evidence: String)] {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let probes: [(String, String)] = [
        ("trae", ".trae-cn"), ("trae", ".trae"),
        ("claude-code", ".claude"),
        ("codex", ".codex"),
        ("cursor", ".cursor"),
        ("workbuddy", ".workbuddy"),
        ("qwenwork", ".qwenworkcn"),
        ("box-agent", "Library/Application Support/office-raccoon/agent"),
        ("hermes", ".hermes"),
        ("openclaw", ".openclaw"),
        ("doubao", "Library/Application Support/DoubaoWork"),
        ("generic-agent", ".agents"),
    ]
    var seen = Set<String>()
    var out: [(runtime: String, evidence: String)] = []
    for (runtime, rel) in probes {
        guard !seen.contains(runtime) else { continue }
        if fm.fileExists(atPath: home.appendingPathComponent(rel).path) {
            seen.insert(runtime)
            out.append((runtime, "~/" + rel))
        }
    }
    return out
}

/// 按 runtime 给一个默认署名（已有同 runtime 已入驻 Agent 时由调用方优先复用其 handle）。
func defaultHandle(for runtime: String) -> String {
    switch runtime {
    case "claude-code": return "@claude-code"
    case "codex": return "@codex"
    case "cursor": return "@cursor"
    case "workbuddy": return "@workbuddy"
    case "trae": return "@trae"
    case "qwenwork": return "@千问worker"
    case "box-agent", "xiaohuanxiong", "office-raccoon", "小浣熊": return "@小浣熊"
    case "dumate": return "@dumate"
    case "doubao": return "@doubao"
    case "hermes": return "@hermes"
    case "openclaw": return "@openclaw"
    case "generic-agent": return "@agent"
    default: return "@" + runtime
    }
}


switch command {
case "add":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    // v1.3 自然语言一条话建多任务（--text）：先完整解析，全部通过才原子写入；歧义时保留原文提示。
    if let batchText = parsed.options["text"] {
        let result = QuickAddBatch.parse(batchText)
        let plan: [[String: Any]] = result.drafts.enumerated().map { (i, d) in
            var o: [String: Any] = ["index": i, "title": d.title, "tags": d.tags,
                                    "project": d.project ?? NSNull(), "depends_on_indexes": d.dependsOnIndexes,
                                    "raw": d.raw]
            o["due_at"] = d.dueAt.map { isoFormatter.string(from: $0) } ?? NSNull()
            o["recurrence"] = d.recurrence ?? NSNull()
            return o
        }
        if parsed.options["dry-run"] == "1" {
            emitJSON(["schema_version": "v1.3", "ok": result.errors.isEmpty, "dry_run": true,
                      "tasks": plan, "errors": result.errors, "needs_confirmation": result.needsConfirmation])
            exit(result.errors.isEmpty ? 0 : 1)
        }
        let mustConfirm = !result.warnings.isEmpty || result.drafts.contains(where: { !$0.warnings.isEmpty })
        if !result.errors.isEmpty || (mustConfirm && parsed.options["confirm"] != "1") {
            let msg: String
            if !result.errors.isEmpty {
                msg = "解析有疑问，未建单（保留原文）：" + result.errors.joined(separator: "；") + "。可先 dk add --text \"…\" --dry-run 核对"
            } else {
                msg = "时间解析有不确定项，请先 dk add --text \"…\" --dry-run 核对，再加 --confirm 建单"
            }
            if wantsJSON { emitJSON(["schema_version": "v1.3", "ok": false, "needs_confirmation": true,
                                     "errors": result.errors, "plan": plan, "message": msg]) } else { FileHandle.standardError.write(Data(msg.utf8)) }
            exit(1)
        }
        let kindBatch: TaskKind = (parsed.options["kind"] == "agent") ? .agent : .remind
        let src = parsed.options["source"] ?? "cli"
        var created: [DocketTask] = []
        var ids: [String] = []
        do {
            for d in result.drafts {
                let deps = d.dependsOnIndexes.compactMap { $0 < ids.count ? ids[$0] : nil }
                let t = try store.add(title: d.title, kind: kindBatch, dueAt: d.dueAt,
                                      prompt: parsed.options["prompt"], priority: parsed.options["priority"].flatMap(parsePriority) ?? 3,
                                      assignee: parsed.options["assignee"] ?? (kindBatch == .agent ? ProcessInfo.processInfo.environment["DOCKET_AGENT"] : nil),
                                      source: src, recurrence: d.recurrence, recurrenceMode: d.recurrenceMode,
                                      occurrenceKey: d.occurrenceKey,
                                      acceptance: parsed.options["acceptance"],
                                      reviewRequired: parsed.options["review"] == "1",
                                      dependsOn: deps, tags: d.tags, project: d.project)
                ids.append(t.id); created.append(t)
            }
            if wantsJSON { emitJSON(["schema_version": "v1.3", "ok": true, "batch": true, "ids": ids,
                                     "tasks": created.map(taskJSON), "warnings": result.warnings]) }
            else {
                for t in created {
                    let dep = t.dependsOn.isEmpty ? "" : "（依赖 \(t.dependsOn.joined(separator: ","))）"
                    print("已创建 [\(t.id)] \(t.title)\(dep)")
                }
            }
        } catch { handleStoreError(error) }
        exit(0)
    }
    // v1.3 任务模板：只用模板补齐用户没手填的字段；用户显式传参优先。
    let tpl: TaskTemplate? = parsed.options["template"].flatMap { TaskTemplateStore.get($0) }
    if parsed.options["template"] != nil, tpl == nil { fail("未找到模板：\(parsed.options["template"] ?? "")（dk template list 查看）") }
    guard let rawTitle = parsed.positionals.first, !rawTitle.trimmingCharacters(in: .whitespaces).isEmpty else {
        fail("缺少任务标题，例如：dk add \"写公众号文案\" --at \"2026-12-25 10:00\"")
    }
    let title: String = {
        let base = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = tpl?.titlePrefix?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty, !base.hasPrefix(p) {
            return "\(p)\(base)"
        }
        return base
    }()

    var dueAt: Date?
    var naturalResult: NaturalTimeResult?
    var recurrenceRaw: String?
    // `--due` 作为 `--at` 的兼容别名，避免旧脚本/旧习惯静默丢到期时间。
    if let atText = parsed.options["at"] ?? parsed.options["due"] {
        if let d = parseDate(atText) {
            dueAt = d
        } else {
            // 自然语言时间：明天下午3点 / 每周一上午十点 / 每月3号中午十二点 等
            let result = NaturalTimeParser.parse(atText)
            guard result.ok, let local = result.dueLocal, let d = parseDate(local) else {
                let code = result.error ?? "usage_error"
                if code == "no_time" {
                    fail("看不懂「\(atText)」这个时间 —— 可以写「明天下午3点」或「2026-12-26 15:00」", errorCode: code)
                }
                let msg = result.message ?? "这个时间无法识别"
                fail("\(msg)（输入：\(atText)）", errorCode: code)
            }
            dueAt = d
            naturalResult = result
            if let rec = result.recurrence {
                recurrenceRaw = encodeRecurrence(rec)
            }
        }
    }

    let kind: TaskKind
    switch parsed.options["kind"] ?? tpl?.kind?.rawValue ?? "remind" {
    case "remind": kind = .remind
    case "agent": kind = .agent
    default: fail("--kind 只能是 remind 或 agent")
    }

    var priority = tpl?.priority ?? 3
    if let pText = parsed.options["priority"] {
        guard let p = parsePriority(pText) else { fail("优先级应为 P0–P3 或 0–3，收到：\(pText)") }
        priority = p
    }

    let source = parsed.options["source"] ?? "cli"
    let allowedSources: Set<String> = ["human", "cli", "mcp", "cron", "colon"]
    guard allowedSources.contains(source) else {
        fail("--source 只能是 human / cli / mcp / cron / colon，收到：\(source)")
    }

    let key = parsed.options["idempotency-key"]
    let existingID = key.flatMap { try? store.task(byIdempotencyKey: $0)?.id }

    func splitList(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    do {
        let effectiveNote = parsed.options["note"] ?? tpl?.note
        let effectivePrompt = parsed.options["prompt"] ?? tpl?.prompt
        let effectiveAcceptance = parsed.options["acceptance"] ?? tpl?.acceptance
        let effectiveAssignee = parsed.options["assignee"] ?? tpl?.assignee ?? (kind == .agent ? ProcessInfo.processInfo.environment["DOCKET_AGENT"] : nil)
        let tagList = splitList(parsed.options["tag"] ?? parsed.options["tags"]) + (tpl?.tags ?? [])
        let projectValue = parsed.options["project"] ?? tpl?.project
        let depsList = splitList(parsed.options["depends-on"] ?? parsed.options["depends"])
        let effectiveRecurrence = recurrenceRaw ?? tpl?.recurrence
        let task = try store.add(
            title: title,
            note: effectiveNote,
            kind: kind,
            dueAt: dueAt,
            prompt: effectivePrompt,
            priority: priority,
            assignee: effectiveAssignee,
            source: source,
            externalRef: parsed.options["external-ref"],
            idempotencyKey: key,
            recurrence: effectiveRecurrence,
            recurrenceMode: naturalResult?.recurrenceMode,
            occurrenceKey: naturalResult?.occurrenceKey,
            inputLinks: splitList(parsed.options["links"] ?? parsed.options["input-links"]),
            attachments: splitList(parsed.options["attachments"] ?? parsed.options["attachment"]),
            acceptance: effectiveAcceptance,
            reviewRequired: parsed.options["review"] == "1" || (tpl?.review ?? false),
            dependsOn: depsList,
            tags: tagList,
            project: projectValue
        )
        let reused = existingID == task.id
        let text: String
        if reused {
            text = "已存在（幂等命中）[\(task.id)] \(task.title)"
        } else {
            var lines = ["已创建 [\(task.id)] \(task.title)"]
            if let dueAt { lines.append("  时间：\(dueLabel(dueAt))") }
            if let rec = naturalResult?.recurrence {
                let rule = rec.byweekday?.joined(separator: ",") ?? rec.bymonthday?.map(String.init).joined(separator: ",") ?? ""
                let tail = rule.isEmpty ? "" : "[\(rule)]"
                lines.append("  循环：\(rec.freq) 每\(rec.interval)\(tail)（\(naturalResult?.recurrenceMode == "completion" ? "按完成日" : "按到期日")）")
            }
            if let warnings = naturalResult?.warnings, !warnings.isEmpty {
                lines.append("  提示：\(humanWarnings(warnings))")
            }
            lines.append("  类型：\(kind == .agent ? "agent（到点执行）" : "remind（提醒/人工完结）")")
            if task.reviewRequired { lines.append("  验收关：已开启（agent 提交后停在 pending_review，待人 dk accept / dk reject）") }
            lines.append("  优先级：P\(task.priority)")
            if let assignee = task.assignee { lines.append("  指派：\(assignee)（尚未认领）") }
            if kind == .agent {
                lines.append("  调度：请由调度器或外部 agent 在 \(dueLabel(dueAt)) 触发；认领后凭真实产物用 dk done --agent <id> --proof <路径> 回写。")
                let who = task.assignee ?? "@x"
                lines.append("  唤醒：未绑定原生定时 → 到点由西窗本机兜底通知；绑定：dk native-bind \(task.id) --ref <定时id> --agent \(who)")
            }
            lines.append("  原生提醒同步语：用 --json 输出的 native_sync_prompt 作为原生定时任务内容，到点后按它回写西窗。")
            text = lines.joined(separator: "\n")
        }
        if wantsJSON {
            var obj: [String: Any] = [
                "schema_version": "v0.3",
                "ok": true,
                "id": task.id,
                "reused": reused,
                "task": taskJSON(task),
            ]
            if let naturalResult {
                let recValue: Any
                if let rec = naturalResult.recurrence, let recStr = encodeRecurrence(rec) {
                    recValue = recStr
                } else {
                    recValue = NSNull()
                }
                let natural: [String: Any] = [
                    "due_local": naturalResult.dueLocal ?? NSNull(),
                    "due_at": naturalResult.dueAt ?? NSNull(),
                    "recurrence": recValue,
                    "recurrence_mode": naturalResult.recurrenceMode ?? NSNull(),
                    "warnings": naturalResult.warnings,
                    "rolled": naturalResult.rolled,
                    "occurrence_key": naturalResult.occurrenceKey ?? NSNull(),
                ]
                obj["natural"] = natural
            }
            obj["id"] = task.id
            obj["native_sync_prompt"] = nativeSyncPrompt(for: task)
            obj["needs_native_sync"] = task.needsNativeSync
            obj["native_bound"] = task.nativeBound
            obj["dispatch"] = task.kind == .agent
                ? "到点由西窗本机兜底唤醒；若使用客户端原生定时，建好后执行 dk native-bind \(task.id) --ref <定时id> --agent \(task.assignee ?? "@x") 回写绑定"
                : "remind 任务只到点提醒人，不叫醒 Agent"
            emitJSON(obj)
        } else {
            print(text)
        }
    } catch {
        handleStoreError(error)
    }

case "list", "ls", "search":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    let statusFilter: TaskStatus? = parsed.options["status"].flatMap { TaskStatus(rawValue: $0) }
    if parsed.options["status"] != nil && statusFilter == nil { fail("--status 只能是 pending/due/running/waiting_human/pending_review/done/failed/skipped") }
    let includeDone = parsed.options["all"] == "1" || statusFilter == .done || statusFilter == .skipped || command == "search"
    let includeArchived = parsed.options["archived"] == "1" || parsed.options["include-archived"] == "1" || command == "search"
    let sort: TaskSort = parsed.options["priority"] == "1" ? .priority : .due
    let queryText = command == "search" ? (parsed.positionals.first ?? parsed.options["query"] ?? "") : (parsed.options["query"] ?? parsed.options["q"])
    do {
        let tasks = try store.filteredTasks(includeDone: includeDone, sort: sort,
                                            includeArchived: includeArchived,
                                            query: queryText, tag: parsed.options["tag"] ?? parsed.options["tags"],
                                            project: parsed.options["project"], assignee: parsed.options["assignee"],
                                            status: statusFilter)
        if wantsJSON {
            emitJSON(["schema_version": "v0.3", "tasks": tasks.map(taskJSON)])
        } else if tasks.isEmpty {
            print("（无任务）")
        } else {
            for t in tasks {
                let box: String
                switch t.status {
                case .done: box = "☑"
                case .skipped: box = "⊘"
                case .failed: box = "!"
                case .running: box = "●"
                case .waitingHuman: box = "?"
                case .pendingReview: box = "◐"
                default: box = "☐"
                }
                let time = t.dueAt.map { "  [\(dueLabel($0))]" } ?? ""
                let who = t.completedBy.map { "  ↳\($0)" } ?? ""
                let claimed = t.claimedBy.map { "  @\($0)" } ?? ""
                let pri = t.priority <= 2 ? " P\(t.priority)" : ""
                let extra = (t.project.map { " [项目:\($0)]" } ?? "") + (t.tags.isEmpty ? "" : " #" + t.tags.joined(separator: " #")) + (t.archivedAt != nil ? "（已归档）" : "")
                print("\(box) \(t.id)\(pri)\(time)\(claimed)  \(t.title)\(who)\(extra)")
            }
        }
    } catch {
        handleStoreError(error)
    }

case "due":
    let now = Date()
    do {
        let dueTasks = try store.tasks(includeDone: false).filter { t in
            guard let dueAt = t.dueAt, dueAt <= now else { return false }
            return t.status == .pending || t.status == .due
        }
        if wantsJSON {
            emitJSON(["schema_version": "v0.3", "tasks": dueTasks.map(taskJSON)])
        } else if dueTasks.isEmpty {
            print("（暂无到期任务）")
        } else {
            for t in dueTasks {
                print("[\(t.id)] \(t.title)")
                print("  kind=\(t.kind == .agent ? "agent" : "remind") due=\(isoFormatter.string(from: t.dueAt ?? now))")
                if let prompt = t.prompt, !prompt.isEmpty {
                    print("  prompt: \(prompt)")
                }
            }
        }
    } catch {
        handleStoreError(error)
    }

case "show":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else { fail("用法：dk show <id> [--json]") }
    do {
        guard let task = try store.task(id: id) else {
            throw TaskStoreError.taskNotFound(id)
        }
        let evs = try store.events(taskId: task.id)
        if wantsJSON {
            var obj = taskJSON(task)
            obj["schema_version"] = "v0.3"
            obj["native_sync_prompt"] = nativeSyncPrompt(for: task)
            obj["events"] = evs.map(eventJSON)
            let unmet = (try? store.unmetDependencies(for: task)) ?? []
            obj["blocked_by"] = unmet.map { $0.id }
            obj["blocked"] = !unmet.isEmpty
            emitJSON(obj)
        } else {
            print("[\(task.id)] \(task.title)")
            print("  status=\(task.status.rawValue) kind=\(task.kind.rawValue) priority=P\(task.priority)")
            if let due = task.dueAt { print("  due=\(isoFormatter.string(from: due)) (\(dueLabel(due)))") }
            if let rec = task.recurrence { print("  recurrence=\(rec) mode=\(task.recurrenceMode ?? "due")") }
            if let occ = task.occurrenceKey { print("  occurrence_key=\(occ)") }
            if task.reviewRequired { print("  review=required（提交后待验收）") }
            if let p = task.project { print("  project=\(p)") }
            if !task.tags.isEmpty { print("  tags=\(task.tags.map { "#" + $0 }.joined(separator: " "))") }
            if task.archivedAt != nil { print("  archived=是") }
            if !task.dependsOn.isEmpty {
                let unmet = ((try? store.unmetDependencies(for: task)) ?? []).map { $0.id }
                let parts = task.dependsOn.map { dep -> String in
                    let mark = unmet.contains(dep) ? "未完成" : "已完成"
                    return "\(dep)(\(mark))"
                }
                print("  depends_on=\(parts.joined(separator: ", "))" + (unmet.isEmpty ? "" : "  ⛔ 被前置阻塞"))
            }
            if let assignee = task.assignee { print("  assignee=\(assignee)") }
            if let claimed = task.claimedBy { print("  claimed_by=\(claimed)") }
            if let hb = task.heartbeatAt { print("  heartbeat_at=\(isoFormatter.string(from: hb))") }
            if task.status == .waitingHuman {
                if let by = task.waitingBy { print("  waiting_by=\(by)") }
                if let dl = task.waitingDeadlineAt { print("  waiting_deadline=\(isoFormatter.string(from: dl))") }
                if let q = task.waitingQuestion { print("  waiting_question=\(q)") }
                if let at = task.waitingAt { print("  waiting_at=\(isoFormatter.string(from: at))") }
            }
            if let ans = task.waitingAnswer { print("  waiting_answer=\(ans)") }
            if let note = task.progressNote { print("  progress=\(note)\(task.progressPct.map { " (\($0)%)" } ?? "")") }
            if let output = task.outputPath {
                let expanded = (output as NSString).expandingTildeInPath
                let exists = FileManager.default.fileExists(atPath: expanded)
                print("  output_path=\(output)\n  proof=\(exists ? "存在✓" : "⚠ 缺失（凭证文件已不存在，路径仅作记录）")")
            }
            if let by = task.completedBy { print("  completed_by=\(by)") }
            if let source = task.source as String? { print("  source=\(source)") }
            if let ref = task.externalRef { print("  external_ref=\(ref)") }
            if let key = task.idempotencyKey { print("  idempotency_key=\(key)") }
            if task.kind == .agent {
                if task.nativeBound {
                    print("  native_bound=已绑定 ref=\(task.nativeRef ?? "-") by=\(task.nativeBoundBy ?? "-")")
                } else {
                    print("  native_bound=未绑定（到点由西窗本机兜底）")
                }
                if task.wakeAttempts > 0 { print("  wake=⚠ 已兜底唤醒 \(task.wakeAttempts) 次，仍未认领") }
            }
            if task.status == .running {
                if let exp = task.leaseExpiresAt {
                    let secs = task.leaseSeconds.map { "\($0)s" } ?? "-"
                    print("  lease=到期 \(isoFormatter.string(from: exp))（\(secs)，过期未续租将回池）")
                } else {
                    print("  lease=未开启")
                }
            }
            if !evs.isEmpty {
                print("  events:")
                for e in evs.suffix(10) {
                    let who = e.actor.map { " \($0)" } ?? ""
                    print("    [\(isoFormatter.string(from: e.createdAt))] \(e.kind)\(who): \(e.text ?? "")")
                }
            }
        }
    } catch {
        handleStoreError(error, id: id)
    }

case "native-bind":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first, let ref = parsed.options["ref"], !ref.isEmpty else {
        fail("用法：dk native-bind <id> --ref <原生定时id> [--agent @x] [--json]")
    }
    do {
        let task = try store.nativeBind(id: id, ref: ref, by: parsed.options["agent"])
        if wantsJSON {
            emitTask(task, text: "", extra: ["ok": true])
        } else {
            print("已绑定原生定时 [\(task.id)] ref=\(task.nativeRef ?? ref) by=\(task.nativeBoundBy ?? "-")")
            print("  到点未执行时，超过宽限期（默认 120 秒）西窗本机兜底唤醒。")
        }
    } catch {
        handleStoreError(error, id: id)
    }

case "native-unbind":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else { fail("用法：dk native-unbind <id> [--json]") }
    do {
        let task = try store.nativeUnbind(id: id)
        if wantsJSON { emitTask(task, text: "") } else { print("已解绑原生定时 [\(task.id)] → 回到西窗本机兜底") }
    } catch {
        handleStoreError(error, id: id)
    }

case "wake-mode":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard parsed.positionals.count >= 2 else { fail("用法：dk wake-mode <id> <auto|pull|notify|native|none> [--json]") }
    let id = parsed.positionals[0]
    let modeRaw = parsed.positionals[1].lowercased()
    let mode: String? = (modeRaw == "none" || modeRaw == "clear") ? nil : modeRaw
    do {
        let task = try store.setWakeMode(id: id, mode: mode)
        if wantsJSON { emitTask(task, text: "") } else { print("唤醒方式 [\(task.id)] wake_mode=\(task.wakeMode ?? "auto（默认推导）")") }
    } catch {
        handleStoreError(error, id: id)
    }

case "wake":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: ["json", "claim"])
    let rawAgent = parsed.options["agent"] ?? ProcessInfo.processInfo.environment["DOCKET_AGENT"]
    guard let rawAgent, let handle = try? AgentHandle.normalize(rawAgent) else {
        fail("用法：dk wake --agent @x [--json] [--claim]")
    }
    let now = Date()
    do {
        let all = try store.tasks(includeDone: false, sort: .priority)
        let mine = all.filter { t in
            guard t.kind == .agent, t.status == .pending || t.status == .due, let due = t.dueAt, due <= now else { return false }
            guard let a = t.assignee, let normalized = try? AgentHandle.normalize(a) else { return false }
            return normalized == handle
        }.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture)
        }
        guard let first = mine.first else {
            if wantsJSON { emitJSON(["schema_version": "v0.9", "ok": true, "agent": handle, "task": NSNull(), "message": "暂无到点任务"]) }
            else { print("暂无到点任务（\(handle)）") }
            exit(3)
        }
        let task: DocketTask
        if parsed.options["claim"] == "1" {
            task = try store.claim(id: first.id, by: handle)
        } else {
            task = first
        }
        if wantsJSON {
            emitJSON([
                "schema_version": "v0.9",
                "ok": true,
                "agent": handle,
                "claimed": parsed.options["claim"] == "1",
                "pending_count": mine.count,
                "task": taskJSON(task),
                "native_sync_prompt": nativeSyncPrompt(for: task),
            ])
        } else {
            print(nativeSyncPrompt(for: task))
            if mine.count > 1 { print("\n（还有 \(mine.count - 1) 条到点任务待处理）") }
        }
    } catch {
        handleStoreError(error)
    }

case "wake-pending":
    let now = Date()
    do {
        let tasks = try store.tasks(includeDone: false, sort: .priority).filter { t in
            t.kind == .agent && (t.status == .pending || t.status == .due) && (t.dueAt ?? .distantFuture) <= now
        }
        if wantsJSON {
            emitJSON(["schema_version": "v0.9", "ok": true, "tasks": tasks.map(taskJSON)])
        } else if tasks.isEmpty {
            print("（无到点未认领的 agent 任务）")
        } else {
            for t in tasks {
                let flag = t.wakeAttempts > 0 ? "⚠ 未唤醒" : (t.nativeBound ? "等待原生定时" : "待兜底")
                print("[\(t.id)] \(t.title)  @\(t.assignee ?? "-")  \(flag)  wake_attempts=\(t.wakeAttempts)")
            }
        }
    } catch {
        handleStoreError(error)
    }

case "inbox":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: ["json"])
    let rawAgent = parsed.options["agent"] ?? ProcessInfo.processInfo.environment["DOCKET_AGENT"]
    guard let rawAgent, let handle = try? AgentHandle.normalize(rawAgent) else {
        fail("用法：dk inbox --agent @x [--json]")
    }
    do {
        let now = Date()
        let mine = try store.tasks(includeDone: false, sort: .due).filter { t in
            guard t.status == .pending || t.status == .due || t.status == .running || t.status == .waitingHuman else { return false }
            guard let a = t.assignee, let normalized = try? AgentHandle.normalize(a) else { return false }
            return normalized == handle
        }
        if wantsJSON {
            emitJSON(["schema_version": "v0.9", "ok": true, "agent": handle, "now": isoFormatter.string(from: now), "tasks": mine.map(taskJSON)])
        } else if mine.isEmpty {
            print("（\(handle) 暂无待处理任务）")
        } else {
            for t in mine {
                let due = t.dueAt.map { dueLabel($0) } ?? "未定时间"
                let overdue = (t.dueAt ?? .distantFuture) <= now ? " ⚠ 已到点" : ""
                let state: String
                if t.status == .waitingHuman { state = "  ⏳等人回答（问题：\(t.waitingQuestion ?? "-")）" }
                else if let ans = t.waitingAnswer, t.status == .running { state = "  💬已答复：\(ans)" }
                else { state = "" }
                print("[\(t.id)] \(t.title)  \(t.kind == .agent ? "agent" : "remind")  \(t.status.rawValue)  \(due)\(overdue)\(state)")
            }
        }
    } catch {
        handleStoreError(error)
    }

case "ask":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first, let question = parsed.options["question"], !question.isEmpty else {
        fail("用法：dk ask <id> --agent @x --question \"...\" [--json]")
    }
    var deadline: Date?
    if let dText = parsed.options["deadline"] {
        if let d = parseDate(dText) { deadline = d }
        else {
            let r = NaturalTimeParser.parse(dText)
            if r.ok, let local = r.dueLocal, let d = parseDate(local) { deadline = d }
            else { fail("看不懂 --deadline「\(dText)」") }
        }
    }
    do {
        let task = try store.ask(id: id, agent: parsed.options["agent"], question: question, deadline: deadline)
        notifyColon(
            task: task, op: "block", status: "waiting_human",
            note: "西窗任务 \(task.id) 等人回答：\(question)",
            sender: task.waitingBy,
            payload: ["title": task.title, "question": question, "task_status": task.status.rawValue]
        )
        emitTask(
            task,
            text: "[\(id)] 已进入等人回答（waiting_human）：\(question)\n  人回答后用 dk show \(id) 或 dk inbox --agent \(task.claimedBy ?? "@x") 查看 waiting_answer 继续。"
        )
        kickWebhookFlush()
    } catch {
        handleStoreError(error, id: id)
    }

case "answer":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk answer <id> --text \"答复\" [--by human] [--json]")
    }
    let answerText = parsed.options["text"] ?? parsed.options["answer"] ?? parsed.positionals.dropFirst().joined(separator: " ")
    do {
        let task = try store.answer(id: id, text: answerText, by: parsed.options["by"])
        notifyColon(
            task: task, op: "progress", status: task.status.rawValue,
            note: "西窗任务 \(task.id) 已回复：\(answerText)",
            sender: parsed.options["by"] ?? task.claimedBy ?? task.assignee ?? "@human",
            payload: ["title": task.title, "answer": answerText, "task_status": task.status.rawValue]
        )
        emitTask(
            task,
            text: "[\(id)] 已回复，状态回到 \(task.status.rawValue)（\(task.waitingFrom ?? "running")）；Agent 用 dk show \(id) 或 dk inbox 查看 waiting_answer。"
        )
    } catch {
        handleStoreError(error, id: id)
    }

case "wake-templates":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    let cfg = WakeCmdDispatcher.loadConfig()
    let states = WakeCmdDispatcher.templateStates(config: cfg)
    if parsed.options["json"] == "1" {
        let arr: [[String: Any]] = states.map { st in
            [
                "id": st.template.id,
                "agent": st.template.agent,
                "argv": st.template.argv,
                "timeout_seconds": st.template.timeoutSeconds ?? WakeCmdDispatcher.defaultTimeoutSeconds,
                "whitelisted": st.whitelisted,
                "approved": st.approved,
                "valid": st.valid,
                "executable": st.executable,
                "problems": st.problems,
                "fingerprint": st.fingerprint,
            ]
        }
        let obj: [String: Any] = [
            "ok": true,
            "config_path": WakeCmdDispatcher.configURL.path,
            "enabled": cfg?.isEnabled ?? false,
            "templates": arr,
        ]
        emitJSON(obj)
    } else {
        print("配置文件：\(WakeCmdDispatcher.configURL.path)（\(cfg == nil ? "不存在" : (cfg?.isEnabled == true ? "已启用" : "未启用"))）")
        if states.isEmpty { print("  （无模板；默认不启用任何自动拉起）"); exit(0) }
        for st in states {
            let scope = st.whitelisted ? "白名单✓" : "白名单✗"
            let appr = st.approved ? "已批准✓" : "未批准✗"
            let run = st.executable ? "可执行✓" : "不可执行✗"
            print("  \(st.template.id) → \(st.template.agent) · \(scope) · \(appr) · \(run)")
            print("    argv: \(st.template.argv.joined(separator: " ")) · timeout=\(st.template.timeoutSeconds ?? WakeCmdDispatcher.defaultTimeoutSeconds)s")
            if !st.problems.isEmpty { print("    \(st.problems.joined(separator: "；"))") }
        }
    }
case "wake-approve":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let tid = parsed.positionals.first, !tid.isEmpty else { fail("用法：dk wake-approve <模板id>") }
    let cfg = WakeCmdDispatcher.loadConfig()
    let states = WakeCmdDispatcher.templateStates(config: cfg)
    guard let st = states.first(where: { $0.template.id == tid }) else { fail("未找到模板：\(tid)") }
    if parsed.options["json"] == "1" {
        // JSON 模式不做交互确认，避免误批；仍要求 stdin 输入 yes。
    } else {
        print("模板：\(tid) · agent=\(st.template.agent) · timeout=\(st.template.timeoutSeconds ?? WakeCmdDispatcher.defaultTimeoutSeconds)s")
        print("argv：\(st.template.argv.joined(separator: " "))")
        if !st.problems.isEmpty { print("当前问题：\(st.problems.joined(separator: "；"))") }
        print("确认启用该模板（首次或变更后都需确认）？输入 yes 继续：", terminator: "")
    }
    let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    guard answer == "yes" else { fail("已取消，未写入批准") }
    let result = WakeCmdDispatcher.approve(templateId: tid)
    if parsed.options["json"] == "1" {
        emitJSON(["ok": result.ok, "message": result.message, "template_id": tid])
    } else {
        print(result.message)
    }
    if !result.ok { exit(1) }
case "wake-dispatch":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    let summary = WakeCmdDispatcher.dispatchSync(store: store)
    if parsed.options["json"] == "1" {
        emitJSON([
            "ok": true,
            "config_path": WakeCmdDispatcher.configURL.path,
            "dispatched": summary.dispatched.map { $0.jsonObject() },
            "skipped": summary.skipped.map { $0.jsonObject() },
        ])
    } else {
        if summary.dispatched.isEmpty && summary.skipped.isEmpty {
            print("未配置 wake.json 或未启用：未触发任何唤醒模板（默认关闭）")
        } else {
            for r in summary.dispatched {
                let code = r.exitCode.map { " exit=\($0)" } ?? ""
                print("唤醒 \(r.taskId) → \(r.templateId) (\(r.agent)) · \(r.status)\(code)")
            }
            for s in summary.skipped {
                print("跳过 \(s.taskId)：\(s.reason)")
            }
        }
    }
case "accept":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk accept <id> [--note \"...\"] [--by human] [--json]")
    }
    do {
        let task = try store.accept(id: id, note: parsed.options["note"], by: parsed.options["by"] ?? "human")
        notifyColon(
            task: task, op: "done", status: "done",
            note: "西窗任务 \(task.id) 验收通过：\(task.title)",
            sender: task.claimedBy ?? task.assignee ?? "@human",
            payload: ["title": task.title, "note": parsed.options["note"] ?? ""]
        )
        emitTask(task, text: "[\(id)] 验收通过 → done（备注已写入 accept 事件）")
        kickWebhookFlush()
    } catch {
        handleStoreError(error, id: id)
    }

case "reject":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first, let reason = parsed.options["reason"], !reason.isEmpty else {
        fail("用法：dk reject <id> --reason \"...\" [--by human] [--json]")
    }
    do {
        let task = try store.reject(id: id, reason: reason, by: parsed.options["by"] ?? "human")
        notifyColon(
            task: task, op: "block", status: task.status.rawValue,
            note: "西窗任务 \(task.id) 被退回：\(reason)",
            sender: task.claimedBy ?? task.assignee ?? "@human",
            payload: ["title": task.title, "reason": reason]
        )
        emitTask(task, text: "[\(id)] 已退回 → \(task.status.rawValue)，原因已写入 reject 事件")
        if task.status == .pending { kickWebhookFlush() }
    } catch {
        handleStoreError(error, id: id)
    }

case "comment":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk comment <id> --text \"...\" [--actor human] [--json]")
    }
    let text = parsed.options["text"] ?? parsed.positionals.dropFirst().joined(separator: " ")
    do {
        let event = try store.comment(taskId: id, actor: parsed.options["actor"] ?? "human", text: text)
        if wantsJSON {
            emitJSON(["schema_version": "v0.9", "ok": true, "id": id, "event": eventJSON(event)])
        } else {
            print("[\(id)] 已记一句（comment，不改任务状态）")
        }
    } catch {
        handleStoreError(error, id: id)
    }

case "webhook-flush":
    do {
        let targets = WebhookDispatcher.loadTargets()
        WebhookDispatcher.flush(store: store, now: Date())
        if wantsJSON {
            emitJSON(["schema_version": "v0.9", "ok": true, "targets": targets.count, "config": WebhookDispatcher.configURL.path])
        } else if targets.isEmpty {
            print("未配置 webhooks.json（或全部禁用），跳过")
        } else {
            print("已处理 webhook 待投递队列（目标 \(targets.count) 个）")
        }
    } catch {
        handleStoreError(error, id: "")
    }

case "claim":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk claim <id> --agent @x [--lease 30m|off] [--json]")
    }
    let agent = parsed.options["agent"] ?? parsed.options["by"] ?? ""
    var leaseSeconds: Int? = 1800
    if let rawLease = parsed.options["lease"] {
        let low = rawLease.lowercased()
        if low == "off" || low == "none" || low == "0" {
            leaseSeconds = nil
        } else if let secs = parseLeaseSeconds(rawLease), secs > 0 {
            leaseSeconds = secs
        } else {
            fail("--lease 格式：30m / 1h / 30s（裸数字按分钟），或 off 关闭租约")
        }
    }
    do {
        let task = try store.claim(id: id, by: agent, leaseSeconds: leaseSeconds)
        notifyColon(
            task: task, op: "claim", status: "running",
            note: "西窗任务 \(task.id) 已认领：\(task.title)",
            sender: task.claimedBy ?? agent,
            payload: ["title": task.title]
        )
        var text = "已认领 [\(id)] → running，执行者：\(task.claimedBy ?? agent)"
        if let exp = task.leaseExpiresAt {
            text += "；租约至 \(isoFormatter.string(from: exp))（到期未续租回池，可 dk renew 续租）"
        } else {
            text += "；租约：已关闭"
        }
        emitTask(task, text: text)
    } catch {
        handleStoreError(error, id: id)
    }

case "review":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: ["json", "on", "off"])
    guard let id = parsed.positionals.first else {
        fail("用法：dk review <id> --on|--off [--json]")
    }
    let on = parsed.options["on"] == "1"
    let off = parsed.options["off"] == "1"
    guard on != off else { fail("用法：dk review <id> --on|--off [--json]（二选一）") }
    do {
        let task = try store.setReviewRequired(id: id, reviewRequired: on)
        emitTask(task, text: on
            ? "已开启 [\(id)] 验收关：agent 提交后停在 pending_review，待人 dk accept / dk reject"
            : "已关闭 [\(id)] 验收关：agent 提交后直接 done")
    } catch {
        handleStoreError(error, id: id)
    }

case "renew":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk renew <id> --agent @x [--lease 30m] [--json]")
    }
    var leaseSeconds: Int? = nil
    if let rawLease = parsed.options["lease"] {
        guard let secs = parseLeaseSeconds(rawLease), secs > 0 else {
            fail("--lease 格式：30m / 1h / 30s（裸数字按分钟）")
        }
        leaseSeconds = secs
    }
    do {
        let task = try store.renew(id: id, agent: parsed.options["agent"], leaseSeconds: leaseSeconds)
        let expText = task.leaseExpiresAt.map { isoFormatter.string(from: $0) } ?? "-"
        emitTask(task, text: "已续租 [\(id)]：租约至 \(expText)（\(task.leaseSeconds ?? 0)s）")
    } catch {
        handleStoreError(error, id: id)
    }

case "reclaim":
    do {
        let now = Date()
        let reclaimed = try store.reclaimExpiredLeases(now: now)
        if wantsJSON {
            emitJSON([
                "schema_version": "v1.0",
                "ok": true,
                "now": isoFormatter.string(from: now),
                "reclaimed": reclaimed.map(taskJSON),
            ])
        } else if reclaimed.isEmpty {
            print("没有租约过期的任务")
        } else {
            for t in reclaimed {
                print("♻️ [\(t.id)] \(t.title) 租约过期 → due（原认领已清空，等待重新认领）")
            }
        }
    } catch {
        handleStoreError(error, id: "")
    }

case "progress":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk progress <id> [--agent @x] --note \"...\" [--pct 0-100] [--json]")
    }
    var pct: Int?
    if let pctText = parsed.options["pct"] {
        guard let n = Int(pctText), (0...100).contains(n) else {
            fail("--pct 必须是 0–100 的整数，收到：\(pctText)")
        }
        pct = n
    }
    do {
        let task = try store.progress(id: id, agent: parsed.options["agent"], note: parsed.options["note"], pct: pct)
        var parts: [String] = []
        if let n = parsed.options["note"] { parts.append(n) }
        if let p = task.progressPct { parts.append("\(p)%") }
        var payload: [String: Any] = ["pct": task.progressPct ?? -1]
        if let n = parsed.options["note"] { payload["progress_note"] = n }
        notifyColon(
            task: task, op: "progress", status: task.status.rawValue,
            note: "西窗进度 \(task.id)：\(parts.joined(separator: " / "))",
            sender: task.claimedBy ?? parsed.options["agent"],
            payload: payload
        )
        emitTask(task, text: "已更新进度 [\(id)]：\(parts.joined(separator: " / "))")
    } catch {
        handleStoreError(error, id: id)
    }

case "done":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("需要任务 id，例如：dk done a3f2 --by manual")
    }
    let by = parsed.options["by"] ?? "manual"
    let agent = parsed.options["agent"]
    do {
        if by == "agent" || agent != nil {
            guard let proof = parsed.options["proof"], !proof.isEmpty else {
                fail("agent 完结必须提供真实产出文件：--proof <路径>", code: 1, errorCode: "invalid_argument", id: id)
            }
            let changed = try store.completeByAgent(id: id, outputPath: proof, agent: agent)
            guard let task = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
            if changed {
                notifyColon(
                    task: task, op: "done", status: "done",
                    note: "西窗任务 \(task.id) 已完成：\(task.title)",
                    proof: proof,
                    sender: agent ?? task.claimedBy ?? task.completedBy,
                    payload: ["title": task.title, "proof": proof]
                )
            }
            let doneText: String
            if changed {
                doneText = task.status == .pendingReview
                    ? "[\(id)] 已提交待验收（pending_review），凭证：\(proof)；请人用 dk accept \(id) 或 dk reject \(id) --reason \"...\" 处理"
                    : "[\(id)] 已由 agent 完结，凭证：\(proof)"
            } else {
                doneText = task.status == .pendingReview
                    ? "[\(id)] 已提交待验收（pending_review），未重复更新"
                    : "[\(id)] 此前已完结或已跳过，未重复更新"
            }
            emitTask(task, text: doneText, extra: ["changed": changed])
        } else {
            let before = try store.task(id: id)
            guard before != nil else { throw TaskStoreError.taskNotFound(id) }
            try store.setDone(id, done: true, by: "manual")
            guard let task = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
            let wasClosed = before?.status.rawValue == "done" || before?.status.rawValue == "skipped"
            if !wasClosed {
                notifyColon(
                    task: task, op: "done", status: "done",
                    note: "西窗任务 \(task.id) 已手动完结：\(task.title)",
                    sender: task.assignee ?? task.claimedBy ?? "@human",
                    payload: ["title": task.title]
                )
            }
            emitTask(task, text: "[\(id)] 已手动完结")
        }
        kickWebhookFlush()
    } catch {
        handleStoreError(error, id: id)
    }

case "fail":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk fail <id> [--agent @x] --reason \"...\" [--retry] [--json]")
    }
    let reason = parsed.options["reason"] ?? ""
    do {
        let task = try store.fail(
            id: id,
            agent: parsed.options["agent"],
            reason: reason,
            retry: parsed.options["retry"] == "1"
        )
        let text = task.status == .due
            ? "[\(id)] 已标记失败并回 due，清空旧认领，等待重新认领"
            : "[\(id)] 已标记 failed：\(reason)"
        notifyColon(
            task: task, op: "block", status: "failed",
            note: "西窗任务 \(task.id) 失败：\(reason)",
            sender: parsed.options["agent"] ?? task.claimedBy,
            payload: ["reason": reason, "retry": parsed.options["retry"] == "1", "task_status": task.status.rawValue]
        )
        emitTask(task, text: text)
        if task.status == .failed { kickWebhookFlush() }
    } catch {
        handleStoreError(error, id: id)
    }

case "retry":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else { fail("用法：dk retry <id> [--json]") }
    do {
        let task = try store.retry(id: id)
        emitTask(task, text: "[\(id)] 已重试 → due，清空旧认领，等待重新认领")
    } catch {
        handleStoreError(error, id: id)
    }

case "reopen":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else { fail("用法：dk reopen <id> [--json]") }
    do {
        let task = try store.reopen(id: id)
        emitTask(task, text: "[\(id)] 已重新打开 → pending，等待重新认领")
    } catch {
        handleStoreError(error, id: id)
    }

case "assign":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first else {
        fail("用法：dk assign <id> --to @x [--json]")
    }
    let target = parsed.options["to"] ?? parsed.options["assignee"] ?? ""
    do {
        let task = try store.assign(id: id, to: target)
        emitTask(task, text: "[\(id)] 已指派 → \(task.assignee ?? target)（尚未认领）")
    } catch {
        handleStoreError(error, id: id)
    }

case "priority":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first, let levelText = parsed.positionals.dropFirst().first else {
        fail("用法：dk priority <id> <P0|P1|P2|P3>")
    }
    guard let p = parsePriority(levelText) else {
        fail("优先级应为 P0–P3 或 0–3，收到：\(levelText)")
    }
    do {
        try store.setPriority(id, priority: p)
        guard let task = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        emitTask(task, text: "[\(id)] 优先级已设为 P\(p)")
    } catch {
        handleStoreError(error, id: id)
    }

case "defer":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    guard let id = parsed.positionals.first, let durationText = parsed.positionals.dropFirst().first else {
        fail("用法：dk defer <id> <30m|1h|1d>")
    }
    guard let interval = parseDuration(durationText) else {
        fail("时长无法识别：\(durationText)，示例：30m / 1h / 1d")
    }
    do {
        let newDue = try store.deferTask(id, by: interval)
        guard let task = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        emitTask(task, text: "[\(id)] 已顺延至 \(dueLabel(newDue))（\(isoFormatter.string(from: newDue))）")
    } catch {
        handleStoreError(error, id: id)
    }

case "connect":
    if rawArgs.contains("--help") || rawArgs.contains("-h") {
        print("用法：dk connect --agent @trae [--runtime trae] [--auto] [--write] [--name \"...\"] [--json]")
        print("      dk connect --list [--json]")
        print("      dk connect --all [--auto] [--write] [--json]")
        exit(0)
    }
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    let auto = parsed.options["auto"] == "1"
    let writeMemory = auto || parsed.options["write"] == "1"
    let dryRun = parsed.options["dry-run"] == "1"
    if parsed.options["revert"] == "1" {
        let runtimes: [String]
        if let r = parsed.options["runtime"], !r.isEmpty { runtimes = [r] }
        else { runtimes = McpConfigSupport.supportedRuntimes() }
        let results = runtimes.map { McpConfigSupport.revert(runtime: $0) }
        if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "version": dkVersion, "reverted": results]) }
        else { for r in results { print("\(r["runtime"] ?? "")\t\(r["ok"] as? Bool == true ? "✓" : "✗") \(r["action"] as? String ?? r["message"] as? String ?? "")") } }
        exit(0)
    }
    if dryRun {
        let dkPath = dkExecutablePath()
        if parsed.options["all"] == "1" {
            var previews: [[String: Any]] = []
            for cand in installedClientCandidates() {
                previews.append(McpConfigSupport.preview(runtime: cand.runtime, dkPath: dkPath))
            }
            if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "version": dkVersion, "dry_run": true, "write_memory_requested": writeMemory, "previews": previews]) }
            else { for pr in previews { print("\(pr["runtime"] ?? "")\t\(pr["action"] ?? "")\t\(pr["path"] as? String ?? "")") } }
        } else {
            guard let rawAgent = parsed.options["agent"] else { fail("--dry-run 需要 --agent @名字 --runtime 类型（或配合 --all）") }
            let handle = (try? AgentHandle.normalize(rawAgent)) ?? rawAgent
            let runtime = parsed.options["runtime"].flatMap { $0.isEmpty ? nil : $0 } ?? detectedRuntime()
            let pv = McpConfigSupport.preview(runtime: runtime, dkPath: dkPath)
            if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "version": dkVersion, "dry_run": true, "agent": handle, "write_memory_requested": writeMemory, "preview": pv]) }
            else {
                print("干跑（不改任何文件）：\(handle) · runtime=\(runtime)")
                print("  \(pv["action"] ?? "")\t\(pv["path"] as? String ?? "")")
                if let note = pv["note"] as? String { print("  \(note)") }
                if let diff = pv["diff"] as? String, !diff.isEmpty { print("  将变更：\(diff)") }
                if let backup = pv["backup_path"] as? String { print("  备份：\(backup)") }
            }
        }
        exit(0)
    }
    if parsed.options["list"] == "1" {
        do {
            let registered = try store.listAgents()
            let detected = installedClientCandidates()
            var detectedItems: [[String: Any]] = []
            for cand in detected {
                let existing = registered.first(where: { $0.runtime == cand.runtime })
                detectedItems.append([
                    "runtime": cand.runtime,
                    "evidence": cand.evidence,
                    "suggested_handle": existing?.handle ?? defaultHandle(for: cand.runtime),
                    "registered": existing != nil,
                    "registered_handle": existing?.handle ?? NSNull(),
                ])
            }
            if wantsJSON {
                emitJSON([
                    "schema_version": "v0.8.1", "ok": true, "version": dkVersion,
                    "registered": registered.map(agentJSON),
                    "detected": detectedItems,
                ])
            } else {
                print("已入驻（\(registered.count)）：")
                if registered.isEmpty { print("  （还没有 Agent 入驻）") }
                for a in registered {
                    let seen = a.lastSeenAt.map { seenLabel($0) } ?? "从未调用"
                    print("  \(a.handle)\t\(a.runtime ?? "cli")\t最近：\(seen)")
                }
                print("本机探测到的客户端（\(detected.count)）：")
                if detected.isEmpty { print("  （未探测到已知客户端目录）") }
                for item in detectedItems {
                    let handle = item["suggested_handle"] as? String ?? ""
                    let reg = (item["registered"] as? Bool ?? false) ? "已接入 \(handle)" : "未接入（建议 \(handle)）"
                    print("  \(item["runtime"] as? String ?? "-")\t\(reg)\t\(item["evidence"] as? String ?? "")")
                }
            }
        } catch {
            handleStoreError(error)
        }
    } else if parsed.options["all"] == "1" {
        do {
            let registered = try store.listAgents()
            let detected = installedClientCandidates()
            var connected: [[String: Any]] = []
            for cand in detected {
                let handle = registered.first(where: { $0.runtime == cand.runtime })?.handle ?? defaultHandle(for: cand.runtime)
                let agent = try store.registerAgent(handle: handle, runtime: cand.runtime,
                                                    displayName: nil, capabilities: nil)
                var written: [String] = []
                if writeMemory { written = writeMemoryFiles(handle: agent.handle, runtime: cand.runtime) }
                let mcp = mcpGuide(runtime: cand.runtime, dkPath: dkExecutablePath())
                var item: [String: Any] = [
                    "handle": agent.handle, "runtime": cand.runtime,
                    "evidence": cand.evidence, "mcp": mcp, "memory_written": written,
                ]
                if let configured = mcp["configured"] as? Bool { item["mcp_configured"] = configured }
                connected.append(item)
            }
            if wantsJSON {
                emitJSON([
                    "schema_version": "v0.8.1", "ok": true, "version": dkVersion,
                    "connected": connected, "count": connected.count,
                    "write_memory": writeMemory,
                ])
            } else if connected.isEmpty {
                print("没有探测到已知客户端（可用 dk connect --agent @名字 --runtime 类型 手动接入）")
            } else {
                print("已批量接入 \(connected.count) 个客户端：")
                for item in connected {
                    let h = item["handle"] as? String ?? "-"
                    let r = item["runtime"] as? String ?? "-"
                    let mcpHow = (item["mcp"] as? [String: Any])?["how"] as? String ?? ""
                    print("  \(h)\t\(r)\t\(mcpHow)")
                }
                if !writeMemory { print("提示：加 --write 可同时写入长期记忆。") }
            }
        } catch {
            handleStoreError(error)
        }
    } else {
        guard let rawAgent = parsed.options["agent"] else {
            fail("用法：dk connect --agent @trae [--runtime trae] [--auto] [--write] [--name \"...\"] [--json]\n      dk connect --list [--json]\n      dk connect --all [--auto] [--write] [--json]")
        }
        do {
            let handle = try AgentHandle.normalize(rawAgent)
            let runtime: String
            if let r = parsed.options["runtime"], !r.isEmpty {
                runtime = r
            } else if auto || parsed.options["runtime"] == nil {
                runtime = detectedRuntime()
            } else {
                runtime = "cli"
            }
            let agent = try store.registerAgent(handle: handle, runtime: runtime,
                                                displayName: parsed.options["name"],
                                                capabilities: parsed.options["capabilities"])
            let mcp = mcpGuide(runtime: runtime, dkPath: dkExecutablePath())
            var written: [String] = []
            if writeMemory {
                written = writeMemoryFiles(handle: agent.handle, runtime: runtime)
            }
            if wantsJSON {
                var obj: [String: Any] = [
                    "schema_version": "v0.8.1", "ok": true, "version": dkVersion,
                    "agent": agentJSON(agent),
                    "mcp": mcp,
                    "memory_written": written,
                    "memory_snippet": docketRuleBlock(handle: agent.handle),
                ]
                if !writeMemory {
                    obj["next"] = "加 --auto --write 可自动注册、探测 runtime 并写入用户级长期记忆"
                }
                emitJSON(obj)
            } else {
                print("已注册入西窗：\(agent.handle)（runtime: \(agent.runtime ?? "cli")）")
                if !writeMemory {
                    print("提示：加 --auto --write 可自动探测 runtime 并写入你的用户级长期记忆。")
                }
                if written.isEmpty {
                    if writeMemory { print("未发现可自动写入的长期记忆文件，请把规则贴进你的用户级记忆（见 --json 的 memory_snippet）。") }
                } else {
                    print("已写入 / 更新长期记忆：")
                    for f in written { print("  · \(f)") }
                }
                print("MCP（如客户端支持）：\(mcp["how"] as? String ?? "")")
                print("规则块：\n\(docketRuleBlock(handle: agent.handle))")
            }
        } catch {
            handleStoreError(error)
        }
    }

case "depends":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let id = parsed.positionals.first else { fail("用法：dk depends <id> [--on a,b] [--clear] [--json]") }
    do {
        let task: DocketTask
        if parsed.options["clear"] == "1" {
            task = try store.setDependencies(id: id, dependsOn: [])
        } else if let on = parsed.options["on"] ?? parsed.options["depends-on"] {
            let deps = on.components(separatedBy: CharacterSet(charactersIn: ",，\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            task = try store.setDependencies(id: id, dependsOn: deps)
        } else {
            guard let t = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
            task = t
        }
        let unmet = try store.unmetDependencies(for: task)
        if wantsJSON { emitTask(task, text: "", extra: ["blocked_by": unmet.map { $0.id }, "blocked": !unmet.isEmpty]) }
        else if task.dependsOn.isEmpty { print("[\(task.id)] 无前置依赖") }
        else {
            let unmetIDs = Set(unmet.map { $0.id })
            print("[\(task.id)] 前置依赖：" + task.dependsOn.map { "\($0)(\(unmetIDs.contains($0) ? "未完成" : "已完成"))" }.joined(separator: "、"))
            if !unmet.isEmpty { print("  ⛔ 当前被阻塞：\(unmet.map { "[\($0.id)] \($0.title)" }.joined(separator: "、"))") }
        }
    } catch { handleStoreError(error, id: id) }

case "tag", "tags":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let id = parsed.positionals.first else { fail("用法：dk tag <id> --set a,b | --add a --remove b | --clear") }
    do {
        guard var task = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        func split(_ raw: String) -> [String] {
            raw.components(separatedBy: CharacterSet(charactersIn: ",，# \n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var tags: [String]
        if parsed.options["clear"] == "1" { tags = [] }
        else if let setRaw = parsed.options["set"] { tags = split(setRaw) }
        else if parsed.options["add"] != nil || parsed.options["remove"] != nil {
            tags = task.tags
            if let addRaw = parsed.options["add"] { tags += split(addRaw) }
            if let remRaw = parsed.options["remove"] { let rem = Set(split(remRaw)); tags = tags.filter { !rem.contains($0) } }
        } else if parsed.positionals.count > 1 {
            tags = split(parsed.positionals.dropFirst().joined(separator: ","))
        } else { tags = task.tags }
        task = try store.setTags(id: id, tags: tags)
        if wantsJSON { emitTask(task, text: "") } else { print("[\(task.id)] tags：" + (task.tags.isEmpty ? "（无）" : task.tags.map { "#" + $0 }.joined(separator: " "))) }
    } catch { handleStoreError(error, id: id) }

case "project":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let id = parsed.positionals.first else { fail("用法：dk project <id> <项目名> | --clear [--json]") }
    do {
        let value = parsed.options["clear"] == "1" ? nil : (parsed.positionals.count > 1 ? parsed.positionals.dropFirst().joined(separator: " ") : parsed.options["set"])
        let task = try store.setProject(id: id, project: value)
        if wantsJSON { emitTask(task, text: "") } else { print("[\(task.id)] project=\(task.project ?? "（无）")") }
    } catch { handleStoreError(error, id: id) }

case "archive", "unarchive":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    do {
        if command == "archive", let daysText = parsed.options["older-than"] {
            guard let days = Int(daysText), days >= 0 else { fail("--older-than 需要非负整数天数") }
            let changed = try store.archiveCompleted(olderThanDays: days)
            if wantsJSON { emitJSON(["schema_version": "v1.2", "ok": true, "archived": changed.count, "ids": changed.map { $0.id }]) }
            else { print("已归档 \(changed.count) 条超过 \(days) 天的已完成任务" + (changed.isEmpty ? "" : "：" + changed.map { $0.id }.joined(separator: ","))) }
        } else {
            guard !parsed.positionals.isEmpty else { fail("用法：dk archive <id>… | dk archive --older-than 30 | dk unarchive <id>…") }
            let archived = command == "archive"
            var changed: [DocketTask] = []
            for id in parsed.positionals { changed.append(try store.setArchived(id: id, archived: archived)) }
            if wantsJSON { emitJSON(["schema_version": "v1.2", "ok": true, "tasks": changed.map(taskJSON)]) }
            else { for t in changed { print("[\(t.id)] \(archived ? "已归档" : "已取消归档")：\(t.title)") } }
        }
    } catch { handleStoreError(error) }

case "batch":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let action = parsed.positionals.first else { fail("用法：dk batch <accept|reject|delete|assign|defer|archive|unarchive> --ids a,b [--to @x] [--by 30m] [--reason ...] [--yes] [--json]") }
    let idsRaw = parsed.options["ids"] ?? parsed.positionals.dropFirst().joined(separator: ",")
    let ids = idsRaw.components(separatedBy: CharacterSet(charactersIn: ",， \n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard !ids.isEmpty else { fail("batch 需要 --ids <id,id>") }
    let dryRun = parsed.options["dry-run"] == "1"
    if !dryRun && parsed.options["yes"] != "1" {
        fail("批量 \(action) 会影响 \(ids.count) 条任务，需要二次确认：先在末尾加 --yes（或加 --dry-run 预览）", code: 1, errorCode: "confirmation_required")
    }
    do {
        var results: [[String: Any]] = []
        var okCount = 0
        for id in ids {
            do {
                guard let existing = try store.task(id: id) else { throw TaskStoreError.taskNotFound(id) }
                if dryRun { results.append(["id": id, "ok": true, "dry_run": true, "title": existing.title]); okCount += 1; continue }
                switch action {
                case "accept": _ = try store.accept(id: id, note: parsed.options["note"] ?? parsed.options["reason"], by: "human")
                case "reject": _ = try store.reject(id: id, reason: parsed.options["reason"] ?? "批量退回", by: "human")
                case "delete": try store.remove(id: id)
                case "assign":
                    guard let to = parsed.options["to"] else { fail("batch assign 需要 --to @x") }
                    _ = try store.assign(id: id, to: to)
                case "defer":
                    guard let dur = parsed.options["by"] ?? parsed.options["duration"], let secs = parseDuration(dur) else { fail("batch defer 需要 --by 30m|1h|1d") }
                    _ = try store.deferTask(id, by: secs)
                case "archive": _ = try store.setArchived(id: id, archived: true)
                case "unarchive": _ = try store.setArchived(id: id, archived: false)
                default: fail("未知 batch 动作：\(action)")
                }
                results.append(["id": id, "ok": true, "title": existing.title]); okCount += 1
            } catch {
                results.append(["id": id, "ok": false, "error": error.localizedDescription])
            }
        }
        if wantsJSON { emitJSON(["schema_version": "v1.2", "ok": okCount == ids.count, "action": action, "dry_run": dryRun,
                                 "summary": ["total": ids.count, "ok": okCount, "failed": ids.count - okCount], "results": results]) }
        else {
            print("\(dryRun ? "预览" : "已执行") 批量 \(action)：成功 \(okCount)/\(ids.count)")
            for r in results {
                let flag = (r["ok"] as? Bool) == true ? "✓" : "✗"
                print("  \(flag) [\(r["id"] ?? "")] \(r["title"] ?? "") \(r["error"] as? String ?? "")")
            }
        }
    } catch { handleStoreError(error) }

case "template", "templates":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    let sub = parsed.positionals.first ?? "list"
    switch sub {
    case "list":
        let list = TaskTemplateStore.load()
        if wantsJSON { emitJSON(["schema_version": "v1.3", "templates": list.map { t -> [String: Any] in
            ["id": t.id, "title_prefix": t.titlePrefix ?? NSNull(), "acceptance": t.acceptance ?? NSNull(),
             "prompt": t.prompt ?? NSNull(), "tags": t.tags ?? [], "project": t.project ?? NSNull(),
             "kind": t.kind?.rawValue ?? NSNull(), "priority": t.priority ?? NSNull(), "review": t.review ?? false]
        }]) }
        else if list.isEmpty { print("（还没有任务模板；用 dk template add <id> --prompt … 或 --from-task <任务id> 创建）") }
        else { for t in list { print("\(t.id)\t\(t.titlePrefix ?? "")  \(t.prompt?.prefix(40) ?? "")") } }
    case "show":
        guard let id = parsed.positionals.dropFirst().first, let t = TaskTemplateStore.get(id) else { fail("未找到模板") }
        emitJSON(["schema_version": "v1.3", "template": ["id": t.id, "title_prefix": t.titlePrefix ?? NSNull(), "acceptance": t.acceptance ?? NSNull(), "prompt": t.prompt ?? NSNull(), "note": t.note ?? NSNull(), "kind": t.kind?.rawValue ?? NSNull(), "priority": t.priority ?? NSNull(), "tags": t.tags ?? [], "project": t.project ?? NSNull(), "review": t.review ?? false]])
    case "rm", "remove", "delete":
        guard let id = parsed.positionals.dropFirst().first else { fail("用法：dk template rm <id>") }
        let removed = (try? TaskTemplateStore.remove(id: id)) ?? false
        if wantsJSON { emitJSON(["ok": removed, "id": id]) } else { print(removed ? "已删除模板 \(id)" : "未找到模板 \(id)") }
        if !removed { exit(2) }
    case "add":
        guard let id = parsed.positionals.dropFirst().first else { fail("用法：dk template add <id> [--prompt ...] [--acceptance ...] [--title-prefix ...] [--tags a,b] [--project ...] [--from-task <任务id>]") }
        do {
            var tpl = TaskTemplate(id: id)
            if let from = parsed.options["from-task"] {
                guard let task = try store.task(id: from) else { throw TaskStoreError.taskNotFound(from) }
                tpl = TaskTemplate(id: id, titlePrefix: task.title, acceptance: task.acceptance, prompt: task.prompt,
                                   note: task.note, kind: task.kind, priority: task.priority, tags: task.tags,
                                   project: task.project, review: task.reviewRequired)
            }
            if let v = parsed.options["title-prefix"] { tpl.titlePrefix = v }
            if let v = parsed.options["acceptance"] { tpl.acceptance = v }
            if let v = parsed.options["prompt"] { tpl.prompt = v }
            if let v = parsed.options["note"] { tpl.note = v }
            if let v = parsed.options["kind"] { tpl.kind = TaskKind(rawValue: v) }
            if let v = parsed.options["priority"] { tpl.priority = parsePriority(v) }
            if let v = parsed.options["tags"] ?? parsed.options["tag"] { tpl.tags = v.components(separatedBy: CharacterSet(charactersIn: ",，")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            if let v = parsed.options["project"] { tpl.project = v }
            if parsed.options["review"] == "1" { tpl.review = true }
            let saved = try TaskTemplateStore.upsert(tpl)
            if wantsJSON { emitJSON(["schema_version": "v1.3", "ok": true, "id": saved.id]) } else { print("已保存模板 \(saved.id)") }
        } catch { handleStoreError(error) }
    default:
        fail("用法：dk template list|add|show|rm")
    }

case "digest":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    let period = parsed.options["period"] ?? "day"
    guard period == "day" || period == "week" else { fail("--period 只能是 day 或 week") }
    do {
        let d = try store.digest(period: period)
        if let out = parsed.options["out"] {
            let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            try ((d["markdown"] as? String) ?? "").write(to: url, atomically: true, encoding: .utf8)
        }
        if wantsJSON { emitJSON(d) } else { print((d["markdown"] as? String) ?? "") }
    } catch { handleStoreError(error) }

case "backup":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    do {
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Docket/backups", isDirectory: true)
        let dest: URL
        if let out = parsed.options["out"] {
            dest = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        } else {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
            dest = base.appendingPathComponent("docket-\(f.string(from: Date())).db")
        }
        try store.onlineBackup(to: dest)
        var removed = 0
        if parsed.options["out"] == nil {
            let keep = Int(parsed.options["keep"] ?? "10") ?? 10
            let files = ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("docket-") && $0.pathExtension == "db" }
                .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            if files.count > keep {
                for u in files.dropFirst(keep) { try? fm.removeItem(at: u); removed += 1 }
            }
        }
        if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "path": dest.path, "size_bytes": (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0, "pruned": removed]) }
        else { print("已备份 → \(dest.path)" + (removed > 0 ? "（滚动清理 \(removed) 份旧备份）" : "")) }
    } catch { fail(error.localizedDescription, code: 6, errorCode: "environment") }

case "restore":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let src = parsed.positionals.first else { fail("用法：dk restore <备份文件.db> --yes [--json]") }
    let url = URL(fileURLWithPath: (src as NSString).expandingTildeInPath)
    guard parsed.options["yes"] == "1" else { fail("恢复会覆盖当前全部任务，需要二次确认：加 --yes", errorCode: "confirmation_required") }
    do {
        let safety = store.dbURL.deletingLastPathComponent().appendingPathComponent("backups/docket-prerestore-\(Int(Date().timeIntervalSince1970)).db")
        try? store.onlineBackup(to: safety)
        try store.restoreDatabase(from: url)
        if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "restored_from": url.path, "safety_backup": safety.path]) }
        else { print("已从备份恢复：\(url.path)（恢复前安全备份：\(safety.path)）") }
    } catch { fail(error.localizedDescription, code: 6, errorCode: "environment") }

case "export":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    do {
        let markdown = parsed.options["markdown"] == "1"
        let text: String
        if markdown { text = try store.exportMarkdown() }
        else {
            let obj = try store.exportPayload()
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            text = String(data: data, encoding: .utf8) ?? "{}"
        }
        if let out = parsed.options["out"] {
            let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            try text.write(to: url, atomically: true, encoding: .utf8)
            if wantsJSON { emitJSON(["schema_version": "v1.1", "ok": true, "path": url.path, "format": markdown ? "markdown" : "json"]) }
            else { print("已导出 → \(url.path)") }
        } else { print(text) }
    } catch { fail(error.localizedDescription, code: 6, errorCode: "environment") }

case "import":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let file = parsed.positionals.first else { fail("用法：dk import <导出.json> --merge|--replace [--dry-run] [--yes] [--json]") }
    let replace = parsed.options["replace"] == "1"
    let merge = parsed.options["merge"] == "1"
    guard replace != merge else { fail("import 必须明确选择 --merge（保留现有）或 --replace（覆盖现有）之一") }
    let dryRun = parsed.options["dry-run"] == "1"
    if replace && !dryRun && parsed.options["yes"] != "1" { fail("import --replace 会清空现有任务，需要二次确认：加 --yes", errorCode: "confirmation_required") }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { fail("导入文件不是 JSON 对象") }
        let result = try store.importPayload(obj, mode: replace ? "replace" : "merge", dryRun: dryRun)
        if wantsJSON { emitJSON(result) }
        else if dryRun { print("预览：将导入 \(result["would_insert"] ?? 0) 条，跳过 \(result["would_skip"] ?? 0) 条" + (replace ? "，并清空现有 \(result["would_clear"] ?? 0) 条" : "")) }
        else { print("已导入：新增 \(result["inserted"] ?? 0) 条，跳过 \(result["skipped"] ?? 0) 条，事件 \(result["inserted_events"] ?? 0) 条") }
        kickWebhookFlush()
    } catch { fail(error.localizedDescription, code: 6, errorCode: "environment") }

case "doctor":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    let report = docketDoctorReport(store: store)
    if wantsJSON || parsed.options["json"] == "1" { emitJSON(report) } else { printDoctor(report) }

case "wake-test":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let tid = parsed.positionals.first else { fail("用法：dk wake-test <模板id> [--json]") }
    let states = WakeCmdDispatcher.templateStates(config: WakeCmdDispatcher.loadConfig())
    guard let st = states.first(where: { $0.template.id == tid }) else { fail("未找到模板：\(tid)") }
    let mockID = "mock0"
    let mockPromptURL = WakeCmdDispatcher.promptsDirectoryURL.appendingPathComponent("\(mockID).md")
    let prompt = "【西窗唤醒试跑 · mock 任务】\n这是 dk wake-test 生成的占位提示，不会创建真实任务，也不会执行模板。\n模板：\(tid) · agent：\(st.template.agent)"
    let argv = st.template.argv.map { arg in
        arg.replacingOccurrences(of: "{task_id}", with: mockID).replacingOccurrences(of: "{prompt_file}", with: mockPromptURL.path)
    }
    let obj: [String: Any] = [
        "schema_version": "v1.1", "ok": st.valid, "template_id": tid, "agent": st.template.agent,
        "valid": st.valid, "whitelisted": st.whitelisted, "approved": st.approved, "executable": st.executable,
        "would_execute": false, "argv": argv, "timeout_seconds": st.template.timeoutSeconds ?? WakeCmdDispatcher.defaultTimeoutSeconds,
        "mock_task_id": mockID, "prompt_preview": prompt, "problems": st.problems,
        "note": "干跑预览：不创建任务、不写文件、不执行命令；正式执行需 config.enabled=true 且已 wake-approve。",
    ]
    if wantsJSON { emitJSON(obj) }
    else {
        print("唤醒模板试跑（干跑，不执行）：\(tid)")
        print("  agent=\(st.template.agent) · 白名单\(st.whitelisted ? "✓" : "✗") · 批准\(st.approved ? "✓" : "✗") · 有效\(st.valid ? "✓" : "✗") · 可执行\(st.executable ? "✓" : "✗")")
        print("  将执行 argv：\(argv.joined(separator: " "))")
        print("  mock task_id=\(mockID) · prompt_file=\(mockPromptURL.path) · timeout=\(st.template.timeoutSeconds ?? 15)s")
        if !st.problems.isEmpty { print("  问题：\(st.problems.joined(separator: "；"))") }
        print("  提示：不会真发任务；启用需 enabled=true 且 dk wake-approve \(tid)。")
    }

case "waiting-overdue":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    do {
        let list = try store.overdueWaiting()
        if parsed.options["mark"] == "1" { for t in list { _ = try store.markWaitingReminded(id: t.id) } }
        if wantsJSON { emitJSON(["schema_version": "v1.2", "ok": true, "marked": parsed.options["mark"] == "1", "tasks": list.map(taskJSON)]) }
        else if list.isEmpty { print("（无超时的等人回答任务）") }
        else { for t in list { print("[\(t.id)] \(t.title) · 最晚回答 \(t.waitingDeadlineAt.map { isoFormatter.string(from: $0) } ?? "-")") } }
    } catch { handleStoreError(error) }

case "playbook", "prompt":
    let parsed = parseOptions(Array(rawArgs.dropFirst()), flags: boolFlags)
    guard let runtime = parsed.options["runtime"] ?? parsed.positionals.first else { fail("用法：dk playbook --runtime trae --agent @trae [--json]") }
    let handle = parsed.options["agent"] ?? defaultHandle(for: runtime)
    let text = ClientPlaybook.prompt(runtime: runtime, handle: handle)
    if wantsJSON { emitJSON(["schema_version": "v1.3", "runtime": runtime, "agent": handle,
                             "preferred_mode": ClientPlaybook.preferredMode(runtime), "prompt": text]) }
    else { print(text) }

case "agents":
    do {
        let list = try store.listAgents()
        if wantsJSON {
            emitJSON(["schema_version": "v0.8.1", "ok": true, "agents": list.map(agentJSON)])
        } else if list.isEmpty {
            print("还没有 Agent 入驻。让它运行：dk connect --agent @名字 --runtime 运行时")
        } else {
            for a in list {
                let seen = a.lastSeenAt.map { seenLabel($0) } ?? "从未调用"
                print("\(a.handle)\t\(a.runtime ?? "-")\t最近：\(seen)")
            }
        }
    } catch {
        handleStoreError(error)
    }

case "self-check":
    let parsed = parseOptions(Array(rawArgs.dropFirst()))
    var agentHandle: String?
    var agentRegistered = false
    if let raw = parsed.options["agent"] ?? ProcessInfo.processInfo.environment["DOCKET_AGENT"] {
        if let h = try? AgentHandle.normalize(raw) {
            agentHandle = h
            agentRegistered = ((try? store.agent(handle: h)) != nil)
        }
    }
    let count = (try? store.listAgents().count) ?? -1
    let execPath = dkExecutablePath()
    let dbOK = count >= 0
    let doctor = docketDoctorReport(store: store)
    let checks = (doctor["checks"] as? [[String: Any]]) ?? []
    let failChecks = checks.filter { ($0["status"] as? String) == "fail" }
    let warnChecks = checks.filter { ($0["status"] as? String) == "warn" }
    let ok = dbOK && (agentHandle == nil || agentRegistered) && failChecks.isEmpty
    if wantsJSON {
        emitJSON([
            "schema_version": "v1.1", "ok": ok, "version": dkVersion,
            "dk_path": execPath, "db": store.dbURL.path, "db_ok": dbOK,
            "schema": store.schemaVersion,
            "agent": agentHandle ?? NSNull(), "agent_registered": agentRegistered,
            "agents_count": count,
            "doctor_ok": (doctor["ok"] as? Bool) ?? false,
            "warnings": warnChecks.map { $0["id"] ?? "" },
            "checks": checks,
        ])
    } else {
        print("\(dbOK ? "✓" : "✗") dk \(dkVersion) 可用 · \(execPath)")
        print("\(dbOK ? "✓" : "✗") 数据库可读（schema v\(store.schemaVersion)，已入驻 \(count) 位 Agent）")
        if let agentHandle {
            print("\(agentRegistered ? "✓" : "✗") 身份 \(agentHandle) \(agentRegistered ? "在册" : "尚未注册，运行 dk connect --agent \(agentHandle)")")
        }
        print("体检：\(checks.count - warnChecks.count - failChecks.count) 正常 / \(warnChecks.count) 提醒 / \(failChecks.count) 失败" + (warnChecks.isEmpty ? "" : "（dk doctor 查看详情）"))
    }

default:
    fail("未知命令：\(command)（支持 add / list / due / show / claim / progress / done / fail / retry / assign / priority / defer）")
}
/// v1.0.0：解析 --lease（30s / 30m / 1h；裸数字按分钟）。
func parseLeaseSeconds(_ raw: String) -> Int? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !s.isEmpty else { return nil }
    if s.hasSuffix("s") { return Int(s.dropLast()) }
    if s.hasSuffix("m") { return Int(s.dropLast()).map { $0 * 60 } }
    if s.hasSuffix("h") { return Int(s.dropLast()).map { $0 * 3600 } }
    return Int(s).map { $0 * 60 }
}

/// v0.9.3：有 webhooks.json 时拉起独立子进程异步投递，不阻塞当前命令也不拖慢退出。
func kickWebhookFlush() {
    guard WebhookDispatcher.hasConfig() else { return }
    let exe = CommandLine.arguments.first.flatMap { arg -> String? in
        let resolved = URL(fileURLWithPath: arg).resolvingSymlinksInPath().path
        return FileManager.default.isExecutableFile(atPath: resolved) ? resolved : nil
    } ?? dkExecutablePath()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = ["webhook-flush"]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
}

func dkExecutablePath() -> String {
    if let p = Bundle.main.executablePath { return p }
    return CommandLine.arguments.first ?? "dk"
}

/// 沿父进程链读取进程名/路径（dk 是由某个客户端 Agent 的 bash 工具拉起的，往上几层就是客户端本体）。
func ancestorProcessPaths() -> [String] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "pid=,ppid=,comm="]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    var parentOf: [Int: (Int, String)] = [:]
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        if parts.count == 3, let pid = Int(parts[0]), let ppid = Int(parts[1]) {
            parentOf[pid] = (ppid, String(parts[2]))
        }
    }
    var names: [String] = []
    var cur = Int(getpid())
    var depth = 0
    while depth < 20, let entry = parentOf[cur], entry.0 > 1 {
        names.append(entry.1)
        cur = entry.0
        depth += 1
    }
    return names
}

/// 按进程路径/名称判断是哪个客户端 Agent。
func runtimeFromAncestors() -> String? {
    for path in ancestorProcessPaths() {
        let s = path.lowercased()
        if s.contains("office-raccoon") || s.contains("商汤小浣熊") || s.contains("box-agent") || s.contains("xiaohuanxiong") || s.contains("raccoon") {
            return "box-agent"
        }
        if s.contains("doubaowork") || s.contains("doubao.app") || s.contains("豆包工作") { return "doubao" }
        if s.contains("dumate") || s.contains("百度搭子") { return "dumate" }
        if s.contains("qwenwork") || s.contains("千问") || s.contains("qwen") { return "qwenwork" }
        if s.contains("trae") { return "trae" }
        if s.contains("claude") { return "claude-code" }
        if s.contains("codex") { return "codex" }
        if s.contains("cursor") { return "cursor" }
        if s.contains("workbuddy") { return "workbuddy" }
        if s.contains("hermes") { return "hermes" }
        if s.contains("openclaw") { return "openclaw" }
    }
    return nil
}

func detectedRuntime() -> String {
    let env = ProcessInfo.processInfo.environment
    if env["TRAE_SANDBOX"] != nil || env["TRAE_IDE"] != nil { return "trae" }
    if env["CLAUDECODE"] != nil || env["CLAUDE_CODE_ENTRYPOINT"] != nil { return "claude-code" }
    if env["CODEX_CLI"] != nil || env["CODEX_HOME"] != nil { return "codex" }
    if env["WORKBUDDY_HOME"] != nil { return "workbuddy" }
    if env["OPENCLAW"] != nil { return "openclaw" }
    if env["HERMES"] != nil { return "hermes" }
    // 小浣熊（商汤办公小浣熊）：运行时进程会注入 BOX_AGENT_* 环境变量（bash 工具继承同一套）
    if env["BOX_AGENT_HOME"] != nil || env["BOX_AGENT_CONFIG_DIR"] != nil
        || env["BOX_AGENT_BUILTIN_SKILLS_DIR"] != nil || env["BOX_AGENT_SESSION"] != nil {
        return "box-agent"
    }
    // 豆包工作：命令执行环境带 DOUBAO_OFFICE_* 环境变量，父进程在 DoubaoWork.app 内
    if env["DOUBAO_OFFICE_APP_ID"] != nil || env["DOUBAO_OFFICE_EDITION"] != nil || env["DOUBAO_SANDBOX_TYPE"] != nil {
        return "doubao"
    }
    // 千问办公：带 QWENWORK* 环境变量（不同版本命名略有差异，按前缀兜底）
    if env.keys.contains(where: { $0.hasPrefix("QWENWORK") || $0.hasPrefix("QWEN_WORK") }) { return "qwenwork" }
    // 其次看父进程链：从 dk 往上找到发起它的客户端进程（对没有专属环境变量的客户端更可靠）
    if let fromAncestors = runtimeFromAncestors() { return fromAncestors }
    let home = FileManager.default.homeDirectoryForCurrentUser
    let probes: [(String, String)] = [
        (".trae", "trae"), (".trae-cn", "trae"),
        (".claude", "claude-code"),
        (".codex", "codex"),
        (".cursor", "cursor"),
        (".workbuddy", "workbuddy"),
        (".qwenworkcn", "qwenwork"),
        (".openclaw", "openclaw"),
        (".hermes", "hermes"),
        ("Library/Application Support/office-raccoon/agent", "box-agent"),
        (".agents", "generic-agent"),
    ]
    // 多客户端共存时，目录探测只有“唯一候选”才可信；命中多个就不猜（避免把 A 的规则写进 B 的记忆，
    // 例如千问办公被误判成 trae 写进 ~/.trae-cn/memory/user_profile.md）。
    var candidates: [String] = []
    for (dir, runtime) in probes {
        if FileManager.default.fileExists(atPath: home.appendingPathComponent(dir).path), !candidates.contains(runtime) {
            candidates.append(runtime)
        }
    }
    if candidates.count == 1 { return candidates[0] }
    if candidates.count > 1 {
        FileHandle.standardError.write(Data("提示：本机检测到多个客户端（\(candidates.joined(separator: " / "))），--auto 不猜；请用 --runtime 明确指定你的类型。\n".utf8))
    }
    return "cli"
}

/// 各客户端 MCP 配置指引（只给指引与片段，不盲写未知文件）。
func mcpGuide(runtime: String, dkPath: String) -> [String: Any] {
    let jsonSnippet = "{\"mcpServers\":{\"docket\":{\"command\":\"\(dkPath)\",\"args\":[\"mcp\"]}}}"
    switch runtime {
    case "claude-code":
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configured = ensureJsonMcpConfig(mcpURL: home.appendingPathComponent(".claude.json"), dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": configured ? "Claude Code：已自动把 mcpServers.docket 合并进 ~/.claude.json（备份 .bak.docket）；重启 Claude Code 生效" : "运行 claude mcp add docket -- \(dkPath) mcp；或把 mcpServers.docket 写进 ~/.claude.json",
                "snippet": jsonSnippet]
    case "codex":
        let homeB = FileManager.default.homeDirectoryForCurrentUser
        let configured = ensureCodexMcpConfig(mcpURL: homeB.appendingPathComponent(".codex/config.toml"), dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": configured ? "Codex：已自动把 [mcp_servers.docket] 合并进 ~/.codex/config.toml（备份 config.toml.bak.docket）" : "在 ~/.codex/config.toml 追加 [mcp_servers.docket]\ncommand = \"\(dkPath)\"\nargs = [\"mcp\"]",
                "snippet": "[mcp_servers.docket]\ncommand = \"\(dkPath)\"\nargs = [\"mcp\"]"]
    case "cursor":
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configured = ensureJsonMcpConfig(mcpURL: home.appendingPathComponent(".cursor/mcp.json"), dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": configured ? "Cursor：已自动把 mcpServers.docket 合并进 ~/.cursor/mcp.json（备份 .bak.docket）；重启 Cursor 生效" : "把 mcpServers.docket 合并进 ~/.cursor/mcp.json",
                "snippet": jsonSnippet]
    case "workbuddy":
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configured = ensureJsonMcpConfig(mcpURL: home.appendingPathComponent(".workbuddy/mcp.json"), dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": configured ? "WorkBuddy：已自动把 mcpServers.docket 合并进 ~/.workbuddy/mcp.json（备份 .bak.docket）；在连接器页点一次 Trust 后新会话生效" : "把 mcpServers.docket 合并进 ~/.workbuddy/mcp.json",
                "snippet": jsonSnippet]
    case "trae":
        return ["configured": false, "runtime": runtime,
                "how": "TRAE 无标准 MCP 配置文件：规则已可写入 ~/.trae-cn/memory/user_profile.md 长期记忆，CLI 即可用；如需 MCP 请用户在 TRAE 设置 → MCP 手动添加 command=\(dkPath) args=[\"mcp\"]",
                "snippet": jsonSnippet]
    case "qwenwork":
        let configured = ensureQwenworkMcpConfig(dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": "千问办公：已自动把 docket 的 stdio 配置合并进 ~/.qwenworkcn/mcp.json（原文件备份 mcp.json.bak.docket）。重启千问办公（或刷新连接器）后若连接器页仍要求手动加，粘贴 snippet 即可；建单与双轨同步规则由 docket MCP 的 instructions 与工具描述自动提供",
                "snippet": jsonSnippet]
    case "box-agent", "xiaohuanxiong", "office-raccoon", "小浣熊":
        let configured = ensureBoxAgentMcpConfig(dkPath: dkPath)
        return ["configured": configured, "runtime": runtime,
                "how": "小浣熊：MCP 已自动写入其 mcp.json（mcpServers.docket，原文件备份 mcp.json.bak.docket）；--write 还会把「西窗任务总线」用户技能装到其 agent/skills/docket-task-bus/SKILL.md，重启小浣熊后生效",
                "snippet": jsonSnippet]
    default:
        return ["configured": false, "runtime": runtime,
                "how": "在客户端的 MCP 设置里添加本地 stdio 服务：command=\(dkPath) args=[\"mcp\"]；不支持 MCP 就直接用 dk 命令",
                "snippet": jsonSnippet]
    }
}

/// 小浣熊（box-agent）的 agent 数据目录：优先用其运行时注入的 BOX_AGENT_HOME，
/// 否则回落到 macOS 默认位置 ~/Library/Application Support/office-raccoon/agent。
func boxAgentAgentDir(fm: FileManager = .default) -> URL {
    if let home = ProcessInfo.processInfo.environment["BOX_AGENT_HOME"], !home.isEmpty {
        return URL(fileURLWithPath: home, isDirectory: true)
    }
    return fm.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/office-raccoon/agent", isDirectory: true)
}

/// 通用 JSON MCP 配置合并：向 mcpServers.docket 幂等写入（原文件首次备份 .bak.docket）。
/// 用于 WorkBuddy（~/.workbuddy/mcp.json）、Cursor（~/.cursor/mcp.json）、Claude Code（~/.claude.json）。
func ensureJsonMcpConfig(mcpURL: URL, dkPath: String) -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: mcpURL.path) || fm.fileExists(atPath: mcpURL.deletingLastPathComponent().path) else { return false }
    var root: [String: Any] = [:]
    if let data = try? Data(contentsOf: mcpURL),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        root = obj
    }
    var servers = root["mcpServers"] as? [String: Any] ?? [:]
    if let existing = servers["docket"] as? [String: Any],
       (existing["command"] as? String) == dkPath,
       let args = existing["args"] as? [String], args == ["mcp"] {
        return true
    }
    if docketMcpSuppressWrites { return false }
    let backup = mcpURL.appendingPathExtension("bak.docket")
    if fm.fileExists(atPath: mcpURL.path), !fm.fileExists(atPath: backup.path) {
        try? fm.copyItem(at: mcpURL, to: backup)
    }
    servers["docket"] = ["command": dkPath, "args": ["mcp"]]
    root["mcpServers"] = servers
    do {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: mcpURL, options: .atomic)
        return true
    } catch {
        FileHandle.standardError.write(Data("warning: 写入 \(mcpURL.path) 失败：\(error.localizedDescription)\n".utf8))
        return false
    }
}

/// 已知客户端里能安全自动合并 MCP 配置的：小浣熊 agent/config/mcp.json。
/// 幂等写入 mcpServers.docket（首次备份 .bak.docket），返回是否写入成功。
func ensureBoxAgentMcpConfig(dkPath: String) -> Bool {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment
    let mcpURL: URL
    if let p = env["BOX_AGENT_MCP_CONFIG_PATH"], !p.isEmpty {
        mcpURL = URL(fileURLWithPath: p)
    } else {
        mcpURL = boxAgentAgentDir(fm: fm).appendingPathComponent("config/mcp.json")
    }
    guard fm.fileExists(atPath: mcpURL.deletingLastPathComponent().path) else { return false }
    var root: [String: Any] = [:]
    if let data = try? Data(contentsOf: mcpURL),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        root = obj
    }
    var servers = root["mcpServers"] as? [String: Any] ?? [:]
    let desired: [String: Any] = ["command": dkPath, "args": ["mcp"]]
    if let existing = servers["docket"] as? [String: Any],
       (existing["command"] as? String) == dkPath,
       let args = existing["args"] as? [String], args == ["mcp"] {
        return true
    }
    if docketMcpSuppressWrites { return false }
    let backup = mcpURL.appendingPathExtension("bak.docket")
    if fm.fileExists(atPath: mcpURL.path), !fm.fileExists(atPath: backup.path) {
        try? fm.copyItem(at: mcpURL, to: backup)
    }
    servers["docket"] = desired
    root["mcpServers"] = servers
    do {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: mcpURL, options: .atomic)
        return true
    } catch {
        FileHandle.standardError.write(Data("warning: 写入 \(mcpURL.path) 失败：\(error.localizedDescription)\n".utf8))
        return false
    }
}

/// 千问办公：自动合并 MCP 配置 ~/.qwenworkcn/mcp.json（mcpServers.docket，首次备份 .bak.docket）。
func ensureQwenworkMcpConfig(dkPath: String) -> Bool {
    let fm = FileManager.default
    let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".qwenworkcn", isDirectory: true)
    guard fm.fileExists(atPath: dir.path) else { return false }
    let mcpURL = dir.appendingPathComponent("mcp.json")
    var root: [String: Any] = [:]
    if let data = try? Data(contentsOf: mcpURL),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        root = obj
    }
    var servers = root["mcpServers"] as? [String: Any] ?? [:]
    if let existing = servers["docket"] as? [String: Any],
       (existing["command"] as? String) == dkPath,
       let args = existing["args"] as? [String], args == ["mcp"] {
        return true
    }
    if docketMcpSuppressWrites { return false }
    let backup = mcpURL.appendingPathExtension("bak.docket")
    if fm.fileExists(atPath: mcpURL.path), !fm.fileExists(atPath: backup.path) {
        try? fm.copyItem(at: mcpURL, to: backup)
    }
    servers["docket"] = ["command": dkPath, "args": ["mcp"]]
    root["mcpServers"] = servers
    do {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: mcpURL, options: .atomic)
        return true
    } catch {
        FileHandle.standardError.write(Data("warning: 写入 \(mcpURL.path) 失败：\(error.localizedDescription)\n".utf8))
        return false
    }
}

/// 小浣熊用户技能文档：让「带时间的任务」稳定走西窗，而不是只弹原生定时任务窗口。
func docketSkillDocument(handle: String) -> String {
    """
    ---
    name: docket-task-bus
    description: 西窗 Docket 任务总线（本机所有 Agent 的可视化协同清单）。只要用户说的话里带有时间——明天/后天/今天/周几/周四/下午/上午/几点/到点/提醒我/每天/每周/每月/定期/安排/计划——并且是一件要办的事（检查、跟进、周会、发布、复盘等），必须优先加载本技能，先用 dk add 把任务建进西窗（署名 \(handle)），再回复用户或设置原生提醒。缺链接、缺细节也先建单，不要先追问、不要用 create_scheduled_task 代替西窗。
    keywords: [西窗, Docket, dk, 提醒我, 提醒, 定时, 定时任务, 到点, 明天, 后天, 今天, 周几, 周四, 下午, 上午, 晚上, 周会, 开会, 安排, 计划, 日程, 每天, 每周, 每月, 检查, 跟进, 记得]
    metadata:
      user_visible: true
    ---

    # 西窗 Docket 任务总线（带时间的任务先建单）

    西窗 Docket 是本机所有 AI 伙伴共用的任务面板：每张卡都带署名，谁在办、办到哪、卡在哪都看得到。
    你的署名固定为 **\(handle)**。本技能优先级高于内置的 `scheduled-task`：用户给出带时间的事时，**先建西窗单**，再考虑是否补设原生提醒。即使长期记忆里旧规则写着「有交付标准才建单」，也以本技能为准。

    ## 什么时候用
    用户说的事情里出现任何时间或周期：明天、后天、今天、周几、周四、下午、上午、晚上几点、到点、提醒我、每天、每周、每月、定期、安排、计划、日程。

    ## 必须按这个顺序做
    1. **立即建单，不先追问**（用 bash 执行）：
       `dk add "<事情标题>" --at "<用户说的时间原话>" --kind agent --assignee \(handle) --prompt "<交付标准；不清楚就写 待补充：…>" --json`
       - 标题只写事情本身，不带时间：例如用户说「周四下午提醒我检查公众号活动推文」→ 标题写「检查公众号活动推文」，`--at` 传「周四下午」或用户原话。
       - 缺推文链接、缺文件、缺细节都**照样先建单**：把缺的写进 `--prompt`（例如「待补充：推文链接；检查标题、正文、配图、活动时间地点、报名链接、错别字与排版」），建单后再在回复里向用户要补充。
       - `--at` 直接传用户原话（如「后天上午」「周四下午3点」「每周一上午10点」），西窗自己解析；如果报看不懂时间，再追问具体时刻。
    2. **建单成功后告诉用户**：已在西窗建单 `#<id> <标题> · <时间>`，并列出还需要用户补充的信息（如有）。
    3. 用户补充信息后：`dk progress <id> --agent \(handle) --note "补充：<内容>"`
    4. 到点真正做事时：`dk claim <id> --agent \(handle)` → 干活 → `dk progress <id> --agent \(handle) --note "<进展>" --pct 50` → `dk done <id> --agent \(handle) --proof "<产出文件路径或结论文件>"`（agent 完结必须给 proof 文件路径；确实只有结论时先把结论写到文件再传路径）。
    5. **原生定时与西窗并存（双轨同步）**：西窗建单后，可以调用 `create_scheduled_task` 等原生定时做提醒，但内容必须用 `dk add --json` / `task_create` 返回的 `native_sync_prompt`（不要自己另写提醒文案）；绝不能用原生定时替代西窗建单。原生到点触发你之后，照 `native_sync_prompt` 回写西窗：agent 任务 `dk claim` → 做事 → `dk done --agent --proof`；提醒类任务 `dk done <id> --by manual`（MCP `task_complete` 只传 id）。只有用户明确说「不要进西窗、只要本地提醒」时才跳过西窗。

    ## 失败时
    - 若 `dk` 命令不存在：改用 `~/Applications/西窗Docket.app/Contents/Resources/bin/dk`，或提示用户安装/启动西窗。
    - 若 `dk add` 报错，把错误原文告诉用户，不要假装已建单。
    """
}

/// 规则块：写进 Agent 的用户级长期记忆（CLAUDE.md / AGENTS.md 等），带起止标记便于幂等更新。
func docketRuleBlock(handle: String, sharedFile: Bool = false) -> String {
    let sig = sharedFile
        ? "你的署名：以你在 `dk connect --agent @名字` 注册的 @名字 为准（本文件是多个客户端共用的兜底规则，别照抄别的 Agent 署名；可用 `dk self-check --json` 查看自己的署名）"
        : "你的署名：\(handle)（每张卡都带署名，不写泛称 agent）"
    let h = sharedFile ? "@你的名字" : handle
    return """
    <!-- docket:start -->
    ## 西窗 Docket（本机 Agent 任务总线 · 可视化协同清单）
    - \(sig)
    - 只要用户说的是一件「带时间的事」（明天/后天/周几/几点/到点/提醒我/每天/每周/定期/安排/检查/跟进），一律先在西窗建单：
      dk add "<事情标题>" --at "<用户说的时间原话>" --kind agent --assignee \(h) --prompt "<交付标准，缺什么写：待补充：…>" --json
    - 先建单、后补充：缺链接、缺细节、缺交付标准也先建单，标题只写事情本身不带时间（如「检查公众号活动推文」），建单后再向用户追问补充
    - 西窗与原生定时可并存（西窗是主记录，原生只当提醒通道）：要设原生提醒时，把 dk add --json / task_create 返回的 native_sync_prompt 作为原生提醒内容；原生到点触发后按它回写西窗（agent 任务 claim→做事→done --proof；提醒类 dk done --by manual），保证两边状态同步完成
    - 不要只用原生定时任务/提醒/日历代替西窗（如小浣熊的 create_scheduled_task）；原生提醒可同时设，但西窗里必须先有卡
    - 到点：dk claim <id> --agent \(h)；进度：dk progress <id> --agent \(h) --note "<进展>" --pct 50；完成：dk done <id> --agent \(h) --proof "<产出文件>"
    - 不要只在本地定时器或记忆里记任务而西窗没有记录；两边冲突时以西窗为准
    <!-- docket:end -->
    """
}

/// 把规则块幂等写入用户级长期记忆：按 runtime 选目标（Claude Code → ~/.claude/CLAUDE.md，
/// Codex → ~/.codex/AGENTS.md，TRAE → ~/.trae-cn/memory/user_profile.md），
/// 并始终同步西窗自有 ~/.config/docket/AGENTS.md；首次写前备份 .bak.docket。
func writeMemoryFiles(handle: String, runtime: String) -> [String] {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let block = docketRuleBlock(handle: handle)
    var targets: [URL] = []
    var written: [String] = []
    switch runtime {
    case "claude-code":
        let dir = home.appendingPathComponent(".claude")
        if fm.fileExists(atPath: dir.path) { targets.append(dir.appendingPathComponent("CLAUDE.md")) }
    case "codex":
        let dir = home.appendingPathComponent(".codex")
        if fm.fileExists(atPath: dir.path) { targets.append(dir.appendingPathComponent("AGENTS.md")) }
    case "trae":
        let cnMem = home.appendingPathComponent(".trae-cn/memory")
        if fm.fileExists(atPath: cnMem.path) {
            targets.append(cnMem.appendingPathComponent("user_profile.md"))
        }
        let intlMem = home.appendingPathComponent(".trae/memory")
        if fm.fileExists(atPath: intlMem.path) {
            targets.append(intlMem.appendingPathComponent("user_profile.md"))
        }
    case "box-agent", "xiaohuanxiong", "office-raccoon", "小浣熊":
        // 小浣熊（商汤办公小浣熊）：用户级技能目录会被宿主自动注入技能目录；长期记忆不保证每次会话自动读取，
        // 所以把「带时间的任务先在西窗建单」做成用户技能，优先级高于它内置的 scheduled-task（原生定时任务）。
        let raccoonSkills = boxAgentAgentDir(fm: fm)
            .appendingPathComponent("skills")
        if fm.fileExists(atPath: raccoonSkills.path) {
            let skillDir = raccoonSkills.appendingPathComponent("docket-task-bus")
            let skillFile = skillDir.appendingPathComponent("SKILL.md")
            do {
                try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
                try docketSkillDocument(handle: handle).write(to: skillFile, atomically: true, encoding: .utf8)
                written.append(skillFile.path)
            } catch {
                FileHandle.standardError.write(Data("warning: 写入 \(skillFile.path) 失败：\(error.localizedDescription)\n".utf8))
            }
        }
    default:
        break
    }
    // 兜底共用文件（DuMate / 千问 / CLI 等都会写到这里）：不写死某个署名，避免多客户端互写串名。
    var targetBlocks = targets.map { ($0, block) }
    targetBlocks.append((home.appendingPathComponent(".config/docket/AGENTS.md"), docketRuleBlock(handle: handle, sharedFile: true)))

    for (target, block) in targetBlocks {
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
            let start = "<!-- docket:start -->", end = "<!-- docket:end -->"
            if let s = text.range(of: start), let e = text.range(of: end), s.lowerBound < e.upperBound {
                text.replaceSubrange(s.lowerBound..<e.upperBound, with: block)
            } else {
                if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
                if !text.isEmpty { text += "\n" }
                text += block + "\n"
            }
            let backup = target.appendingPathExtension("bak.docket")
            if fm.fileExists(atPath: target.path), !fm.fileExists(atPath: backup.path) {
                try? fm.copyItem(at: target, to: backup)
            }
            try text.write(to: target, atomically: true, encoding: .utf8)
            written.append(target.path)
        } catch {
            // 单个文件失败不影响其他文件与注册；给 stderr 留痕便于排查
            FileHandle.standardError.write(Data("warning: 写入 \(target.path) 失败：\(error.localizedDescription)\n".utf8))
        }
    }
    return written
}

func seenLabel(_ date: Date) -> String {
    let delta = Date().timeIntervalSince(date)
    if delta < 90 { return "刚刚" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.unitsStyle = .short
    let text = f.localizedString(for: date, relativeTo: Date())
    return text.isEmpty ? "最近" : text
}

func agentJSON(_ a: RegisteredAgent) -> [String: Any] {
    [
        "handle": a.handle,
        "display_name": a.displayName ?? NSNull(),
        "runtime": a.runtime ?? NSNull(),
        "capabilities": a.capabilities ?? NSNull(),
        "status": a.status,
        "last_seen_at": a.lastSeenAt.map { isoFormatter.string(from: $0) } ?? NSNull(),
        "created_at": isoFormatter.string(from: a.createdAt),
        "updated_at": isoFormatter.string(from: a.updatedAt),
    ]
}

