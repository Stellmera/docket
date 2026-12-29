import Foundation
import Darwin

// dk mcp —— 西窗 Docket 的 stdio MCP 薄封装（1.4.0）。
// 原则：stdout 只走 JSON-RPC 帧；所有业务调用复用同一个 dk 二进制与 --json 契约，
// 不在 MCP 层复制状态机、proof 校验或数据库业务。

let mcpServerVersion = "1.4.0"
let mcpServerName = "docket"

private func stderrLine(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func executablePath() -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    var size = UInt32(buffer.count)
    if _NSGetExecutablePath(&buffer, &size) == 0 {
        let raw = String(cString: buffer)
        if let resolved = realpath(raw, nil) {
            let path = String(cString: resolved)
            free(resolved)
            return path
        }
        return raw
    }
    return URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
}

private func writeJSONFrame(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: []) else {
        stderrLine("docket-mcp: failed to serialize response")
        return
    }
    var line = data
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

private func jsonRPCError(id: Any, code: Int, message: String, data: Any? = nil) -> [String: Any] {
    var err: [String: Any] = ["code": code, "message": message]
    if let data { err["data"] = data }
    return ["jsonrpc": "2.0", "id": id, "error": err]
}

private func jsonRPCResult(id: Any, result: Any) -> [String: Any] {
    ["jsonrpc": "2.0", "id": id, "result": result]
}

private let exitCodeError: [Int32: String] = [
    1: "usage_error",
    2: "not_found",
    3: "conflict",
    4: "proof_invalid",
    5: "busy",
    6: "environment",
]

private struct CLIResult {
    let stdout: String
    let stderr: String
    let status: Int32
}

@discardableResult
private func runCLI(_ arguments: [String]) -> CLIResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath())
    process.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    do {
        try process.run()
    } catch {
        return CLIResult(stdout: "", stderr: error.localizedDescription, status: 6)
    }
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return CLIResult(
        stdout: String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        stderr: String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        status: process.terminationStatus
    )
}

private func parseJSON(_ text: String) -> Any? {
    guard let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
}

private func toolResult(from result: CLIResult) -> [String: Any] {
    let parsed = parseJSON(result.stdout)
    if result.status == 0 {
        var payload: [String: Any] = [:]
        if let dict = parsed as? [String: Any] {
            payload = dict
        } else if let parsed {
            payload = ["result": parsed]
        } else {
            payload = ["ok": true]
        }
        var out: [String: Any] = [
            "content": [["type": "text", "text": result.stdout.isEmpty ? "{\"ok\":true}" : result.stdout]],
            "isError": false,
        ]
        if !payload.isEmpty { out["structuredContent"] = payload }
        return out
    }

    let errorName = exitCodeError[result.status] ?? "environment"
    var payload: [String: Any] = [:]
    if let dict = parsed as? [String: Any] {
        payload = dict
    }
    let message = (payload["message"] as? String)
        ?? (result.stderr.isEmpty ? (result.stdout.isEmpty ? "dk exited \(result.status)" : result.stdout) : result.stderr)
    let error = (payload["error"] as? String) ?? errorName
    var structured: [String: Any] = [
        "code": Int(result.status),
        "error": error,
        "message": message,
    ]
    if let id = payload["id"] { structured["id"] = id }
    let text: String
    if let data = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]),
       let s = String(data: data, encoding: .utf8) {
        text = s
    } else {
        text = message
    }
    return [
        "content": [["type": "text", "text": text]],
        "structuredContent": structured,
        "isError": true,
    ]
}

private func toolError(code: Int, error: String, message: String, id: Any? = nil) -> [String: Any] {
    var structured: [String: Any] = ["code": code, "error": error, "message": message]
    if let id { structured["id"] = id }
    let text: String
    if let data = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]),
       let s = String(data: data, encoding: .utf8) {
        text = s
    } else {
        text = message
    }
    return [
        "content": [["type": "text", "text": text]],
        "structuredContent": structured,
        "isError": true,
    ]
}

private func stringArg(_ args: [String: Any], _ key: String) -> String? {
    if let s = args[key] as? String { return s }
    if let n = args[key] as? NSNumber { return n.stringValue }
    return nil
}

private func listArg(_ args: [String: Any], _ key: String) -> [String]? {
    if let arr = args[key] as? [String] { return arr }
    if let arr = args[key] as? [Any] { return arr.compactMap { $0 as? String } }
    if let s = args[key] as? String {
        return s.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    return nil
}

private func intArg(_ args: [String: Any], _ key: String) -> Int? {
    if let n = args[key] as? NSNumber { return n.intValue }
    if let s = args[key] as? String { return Int(s) }
    return nil
}

private func boolArg(_ args: [String: Any], _ key: String) -> Bool {
    if let b = args[key] as? Bool { return b }
    if let n = args[key] as? NSNumber { return n.boolValue }
    if let s = args[key] as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
    return false
}

func toolDefinitions() -> [[String: Any]] {
    func schema(properties: [String: Any], required: [String]) -> [String: Any] {
        [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false,
        ]
    }
    func str(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }
    func int(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }
    func bool(_ description: String) -> [String: Any] {
        ["type": "boolean", "description": description]
    }

    return [
        [
            "name": "task_create",
            "description": "在西窗（本机所有 Agent 共用的可视化协同清单）创建一条任务，返回 {id}。只要用户说的事情带时间（明天/后天/今天/周几/几点/下午/到点/提醒我/每天/每周/每月/定期/安排/检查/跟进），就立即调用本工具建单，不要先追问或只用原生定时任务：缺链接、缺细节也先建单，把待补充写进 prompt，建完再向用户追问。title 只写事情本身不带时间（「明天上午10点开项目周会」→ title「开项目周会」）；due_at 直接传用户原话（如「明天下午3点」「周四下午」「每周一上午10点」）；agent 任务 kind=agent、assignee 填你的署名。返回里的 native_sync_prompt 可直接作为客户端原生定时任务（如 create_scheduled_task / 日历 / 提醒事项）的内容，实现西窗与原生定时并存：原生到点触发后照它回写西窗状态。",
            "inputSchema": schema(properties: [
                "title": str("事情标题：只写事情本身，不带时间，如「开项目周会」「检查公众号活动推文」"),
                "due_at": str("到期时间：可传用户原话（明天下午3点 / 周四下午 / 每周一上午10点），或 yyyy-MM-dd HH:mm（本机时区）"),
                "kind": str("remind 或 agent；带时间要自己到点去做的事传 agent"),
                "prompt": str("交付标准/说明；不清楚就写「待补充：…」，建单后再向用户追问"),
                "acceptance": str("验收口径（可选）：什么算完成，如「给出文件路径+3 张截图」"),
                "input_links": ["type": "array", "items": ["type": "string"], "description": "输入链接列表（可选）"],
                "attachments": ["type": "array", "items": ["type": "string"], "description": "附件绝对路径列表（可选）"],
                "priority": str("P0–P3 或 0–3"),
                "assignee": str("建议执行者，如 @alice"),
                "idempotency_key": str("幂等键；相同 key 重复创建返回原任务"),
                "external_ref": str("可选回廊关联，如 colon:docket:$17；本机无回廊时忽略"),
                "tags": str("标签，逗号分隔或数组（可选）"),
                "project": str("所属项目（可选）"),
                "depends_on": str("前置任务 id，逗号分隔或数组（可选）；前置未完成前 claim 会返回 code=3 阻塞"),
                "review_required": bool("是否需要人验收：true 时提交后停在 pending_review（可选）"),
            ], required: ["title"]),
        ],
        [
            "name": "task_list",
            "description": "列出西窗任务；默认只列活动任务（不含 done/skipped）。",
            "inputSchema": schema(properties: [
                "include_done": bool("是否包含已完成/已跳过，默认 false"),
                "status_filter": str("按状态过滤：pending/due/running/waiting_human/pending_review/failed/done/skipped"),
                "query": str("关键字搜索（标题/备注/指令/验收/标签/项目）"),
                "tag": str("按标签过滤（不带 #）"),
                "project": str("按项目过滤"),
                "assignee": str("按指派人/认领者过滤，如 @trae"),
                "include_archived": bool("是否包含已归档任务，默认 false"),
            ], required: []),
        ],
        [
            "name": "task_due",
            "description": "列出当前到期的待办任务（只读）。",
            "inputSchema": schema(properties: [:], required: []),
        ],
        [
            "name": "task_claim",
            "description": "到点要做某件西窗任务前，先原子认领它（状态变 running）；已被别人认领或状态不允许时返回冲突错误（code=3）。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "agent": str("认领者，如 @alice"),
            ], required: ["id", "agent"]),
        ],
        [
            "name": "task_progress",
            "description": "上报进度并刷新心跳；可只带 note 或 pct。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "agent": str("执行者（认领者）"),
                "note": str("进度说明"),
                "pct": int("进度百分比 0–100"),
            ], required: ["id"]),
        ],
        [
            "name": "task_complete",
            "description": "完结西窗任务并把状态同步为 done。agent 任务（kind=agent）必须提供真实产出文件绝对路径 proof_path（只有结论时先把结论写进文件再传路径），失败时 code=4 proof_invalid；提醒类任务（kind=remind）可不传 proof_path，直接同步完成。原生定时任务到点后也用它回写西窗。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "agent": str("执行者（认领者）"),
                "proof_path": str("真实产出文件绝对路径（agent 任务必填，可带 :行号；remind 任务可省略）"),
            ], required: ["id"]),
        ],
        [
            "name": "task_fail",
            "description": "把任务标记为失败；retry=true 时清空认领并回到 due 等待重试。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "agent": str("执行者"),
                "reason": str("失败原因"),
                "retry": bool("是否直接重试（清认领回 due），默认 false"),
            ], required: ["id", "reason"]),
        ],
        [
            "name": "task_defer",
            "description": "把任务到期时间顺延，如 30m / 1h / 1d。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "duration": str("顺延时长，如 30m、1h、1d"),
            ], required: ["id", "duration"]),
        ],
        [
            "name": "task_next",
            "description": "拉「我的到期 / 最该做的一条」任务（只读）：按到期优先、优先级、到期时间排序，跳过 running/done/failed；传 agent 时只看指派给该署名或未指派的任务。适合会话开始或轮询时调用，不用猜自己该干什么。",
            "inputSchema": schema(properties: [
                "agent": str("署名，如 @trae；传入后只看指派给自己或未指派的任务"),
                "kind": str("可选，按任务类型过滤：remind 或 agent"),
            ], required: []),
        ],
        [
            "name": "agent_register",
            "description": "注册或刷新 Agent 身份（幂等 upsert），返回署名、runtime 与 MCP 配置指引。首次接入或换客户端时调用；需要写长期记忆时传 write_memory=true。",
            "inputSchema": schema(properties: [
                "handle": str("署名，带 @，如 @trae"),
                "runtime": str("客户端类型：trae / claude-code / codex / cursor / workbuddy / qwenwork / box-agent / dumate / doubao …；不传则自动识别"),
                "name": str("可选显示名"),
                "write_memory": bool("是否把西窗规则写入该客户端的用户级长期记忆，默认 false"),
            ], required: ["handle"]),
        ],
        [
            "name": "agent_list",
            "description": "列出已入驻西窗的 Agent（署名、runtime、最近活跃时间，只读）。",
            "inputSchema": schema(properties: [:], required: []),
        ],
        [
            "name": "task_accept",
            "description": "人对 Agent 交付的验收通过：把任务标记为 done（manual 完结）。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "note": str("可选验收备注"),
            ], required: ["id"]),
        ],
        [
            "name": "task_reject",
            "description": "人对 Agent 交付的退回：已完成/已跳过的任务重新打开回 pending 等待重做；执行中（running）的任务标记失败并退回 due；必须给退回原因。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "reason": str("退回原因"),
            ], required: ["id", "reason"]),
        ],
        [
            "name": "task_block",
            "description": "Agent 做到一半卡在需要人拍板时调用：先 task_claim 进入执行中，再调用本工具把任务置为 waiting_human（等人回答），问题写清楚；人回答后状态回到执行中，用 task_list 查看 waiting_answer 继续。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "agent": str("发起提问的 Agent 署名（当前认领者）"),
                "question": str("要人拍板的问题：说清卡在哪、需要选什么"),
                "deadline": str("最晚回答时间（可选，用户原话或 yyyy-MM-dd HH:mm）；超时 App/CLI 提醒一次"),
            ], required: ["id", "question"]),
        ],
        [
            "name": "task_answer",
            "description": "人回答 Agent 的等人回答任务：写入答复 waiting_answer，并把状态恢复到原状态（执行中）；Agent 随后读取 waiting_answer 继续。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "text": str("答复内容"),
                "by": str("回答人，默认 human"),
            ], required: ["id", "text"]),
        ],
        [
            "name": "task_update",
            "description": "更新任务组织字段（标签 / 项目 / 前置依赖 / 归档）：只传需要改的字段；depends_on 传 [] 或 depends_clear=true 清空。",
            "inputSchema": schema(properties: [
                "id": str("任务 id"),
                "tags": str("标签（逗号分隔数组/字符串），覆盖式设置"),
                "project": str("项目名；传空字符串清空"),
                "depends_on": str("前置任务 id 列表（逗号分隔或数组），覆盖式设置"),
                "depends_clear": bool("清空前置依赖"),
                "archive": bool("归档当前任务（true）"),
                "unarchive": bool("取消归档（true）"),
            ], required: ["id"]),
        ],
        [
            "name": "task_batch",
            "description": "批量操作任务：action=accept / reject / delete / assign / defer / archive / unarchive；ids 为任务 id 数组。批量删除等不可逆操作由调用方明确给出 ids 后执行，服务端不再二次询问。",
            "inputSchema": schema(properties: [
                "action": str("accept / reject / delete / assign / defer / archive / unarchive"),
                "ids": ["type": "array", "items": ["type": "string"], "description": "任务 id 列表"],
                "to": str("batch assign 时的目标署名，如 @trae"),
                "duration": str("batch defer 时的顺延时长，如 30m / 1h"),
                "reason": str("batch reject 的退回原因"),
            ], required: ["action", "ids"]),
        ],
    ]
}

private func callTool(name: String, args: [String: Any]) -> [String: Any] {
    switch name {
    case "task_create":
        guard let title = stringArg(args, "title"), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_create 需要非空 title")
        }
        var argv = ["add", title, "--source", "mcp", "--json"]
        if let v = stringArg(args, "due_at") { argv += ["--at", v] }
        if let v = stringArg(args, "kind") { argv += ["--kind", v] }
        if let v = stringArg(args, "prompt") { argv += ["--prompt", v] }
        if let v = stringArg(args, "acceptance"), !v.isEmpty { argv += ["--acceptance", v] }
        if let links = listArg(args, "input_links"), !links.isEmpty { argv += ["--links", links.joined(separator: ",")] }
        if let atts = listArg(args, "attachments"), !atts.isEmpty { argv += ["--attachments", atts.joined(separator: ",")] }
        if let v = stringArg(args, "priority") { argv += ["--priority", v] }
        if let v = stringArg(args, "assignee") { argv += ["--assignee", v] }
        if let v = stringArg(args, "idempotency_key") { argv += ["--idempotency-key", v] }
        if let v = stringArg(args, "external_ref") ?? ProcessInfo.processInfo.environment["DOCKET_COLON_REF"], !v.isEmpty {
            argv += ["--external-ref", v]
        }
        if let tags = listArg(args, "tags"), !tags.isEmpty { argv += ["--tags", tags.joined(separator: ",")] }
        if let v = stringArg(args, "project"), !v.isEmpty { argv += ["--project", v] }
        if let deps = listArg(args, "depends_on"), !deps.isEmpty { argv += ["--depends-on", deps.joined(separator: ",")] }
        if boolArg(args, "review_required") { argv += ["--review"] }
        return toolResult(from: runCLI(argv))

    case "task_list":
        let includeDone = boolArg(args, "include_done")
        let statusFilter = stringArg(args, "status_filter")
        let needAll = includeDone || statusFilter == "done" || statusFilter == "skipped"
        var argv = ["list", "--json"] + (needAll ? ["--all"] : [])
        if let v = stringArg(args, "query"), !v.isEmpty { argv += ["--query", v] }
        if let v = stringArg(args, "tag"), !v.isEmpty { argv += ["--tag", v] }
        if let v = stringArg(args, "project"), !v.isEmpty { argv += ["--project", v] }
        if let v = stringArg(args, "assignee"), !v.isEmpty { argv += ["--assignee", v] }
        if let statusFilter, !statusFilter.isEmpty { argv += ["--status", statusFilter] }
        if boolArg(args, "include_archived") { argv += ["--archived"] }
        return toolResult(from: runCLI(argv))

    case "task_due":
        return toolResult(from: runCLI(["due", "--json"]))

    case "task_claim":
        guard let id = stringArg(args, "id"), let agent = stringArg(args, "agent"),
              !id.isEmpty, !agent.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_claim 需要 id 与 agent", id: stringArg(args, "id"))
        }
        return toolResult(from: runCLI(["claim", id, "--agent", agent, "--json"]))

    case "task_progress":
        guard let id = stringArg(args, "id"), !id.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_progress 需要 id")
        }
        var argv = ["progress", id, "--json"]
        if let v = stringArg(args, "agent"), !v.isEmpty { argv += ["--agent", v] }
        if let v = stringArg(args, "note") { argv += ["--note", v] }
        if let n = intArg(args, "pct") { argv += ["--pct", String(n)] }
        return toolResult(from: runCLI(argv))

    case "task_complete":
        guard let id = stringArg(args, "id"), !id.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_complete 需要 id", id: stringArg(args, "id"))
        }
        if let proof = stringArg(args, "proof_path"), !proof.isEmpty {
            guard proof.hasPrefix("/") else {
                return toolError(code: 4, error: "proof_invalid", message: "proof_path 必须是绝对路径", id: id)
            }
            var argv = ["done", id, "--by", "agent", "--proof", proof, "--json"]
            if let v = stringArg(args, "agent"), !v.isEmpty { argv += ["--agent", v] }
            return toolResult(from: runCLI(argv))
        }
        // 没带 proof_path：只有提醒类（kind=remind）任务允许直接完结；agent 任务必须给真实产出文件。
        let shown = runCLI(["show", id, "--json"])
        let kind = (try? JSONSerialization.jsonObject(with: Data(shown.stdout.utf8)) as? [String: Any])?["kind"] as? String
        if kind == "agent" {
            return toolError(code: 4, error: "proof_invalid", message: "agent 任务完结必须提供 proof_path（真实产出文件绝对路径）；只有结论时先把结论写进文件再传路径", id: id)
        }
        return toolResult(from: runCLI(["done", id, "--by", "manual", "--json"]))

    case "task_fail":
        guard let id = stringArg(args, "id"), !id.isEmpty,
              let reason = stringArg(args, "reason"), !reason.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_fail 需要 id 与 reason", id: stringArg(args, "id"))
        }
        var argv = ["fail", id, "--reason", reason, "--json"]
        if let v = stringArg(args, "agent"), !v.isEmpty { argv += ["--agent", v] }
        if boolArg(args, "retry") { argv += ["--retry"] }
        return toolResult(from: runCLI(argv))

    case "task_defer":
        guard let id = stringArg(args, "id"), !id.isEmpty,
              let duration = stringArg(args, "duration"), !duration.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_defer 需要 id 与 duration", id: stringArg(args, "id"))
        }
        return toolResult(from: runCLI(["defer", id, duration, "--json"]))

    case "task_next":
        let agent = stringArg(args, "agent")
        let kind = stringArg(args, "kind")
        let result = runCLI(["list", "--json"])
        guard result.status == 0 else { return toolResult(from: result) }
        guard let parsed = parseJSON(result.stdout) as? [String: Any],
              let tasks = parsed["tasks"] as? [[String: Any]] else {
            return toolError(code: 6, error: "environment", message: "dk list 输出不是预期 JSON")
        }
        let candidates = tasks.filter { t in
            let st = t["status"] as? String ?? ""
            guard st == "due" || st == "pending" else { return false }
            if let kind, !kind.isEmpty, (t["kind"] as? String) != kind { return false }
            if let agent, !agent.isEmpty {
                if let assignee = t["assignee"] as? String, !assignee.isEmpty, assignee != agent { return false }
            }
            return true
        }
        let sorted = candidates.sorted { a, b in
            let sa = (a["status"] as? String) ?? ""
            let sb = (b["status"] as? String) ?? ""
            if sa != sb { return sa == "due" }
            let pa = (a["priority"] as? Int) ?? 3
            let pb = (b["priority"] as? Int) ?? 3
            if pa != pb { return pa < pb }
            let da = (a["due_at"] as? String) ?? "9999"
            let db = (b["due_at"] as? String) ?? "9999"
            return da < db
        }
        let payload: [String: Any] = [
            "ok": true,
            "task": sorted.first ?? NSNull(),
            "candidates": sorted.count,
        ]
        let text: String
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) { text = s } else { text = "{\"ok\":true}" }
        return [
            "content": [["type": "text", "text": text]],
            "structuredContent": payload,
            "isError": false,
        ]

    case "agent_register":
        guard let handle = stringArg(args, "handle"), !handle.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "agent_register 需要 handle（如 @trae）")
        }
        var argv = ["connect", "--agent", handle, "--json"]
        if let v = stringArg(args, "runtime"), !v.isEmpty { argv += ["--runtime", v] }
        if let v = stringArg(args, "name"), !v.isEmpty { argv += ["--name", v] }
        if boolArg(args, "write_memory") { argv += ["--write"] }
        return toolResult(from: runCLI(argv))

    case "agent_list":
        return toolResult(from: runCLI(["agents", "--json"]))

    case "task_accept":
        guard let id = stringArg(args, "id"), !id.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_accept 需要 id")
        }
        var argv = ["accept", id, "--json"]
        if let note = stringArg(args, "note"), !note.isEmpty { argv += ["--note", note] }
        return toolResult(from: runCLI(argv))

    case "task_reject":
        guard let id = stringArg(args, "id"), !id.isEmpty,
              let reason = stringArg(args, "reason"), !reason.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_reject 需要 id 与 reason")
        }
        return toolResult(from: runCLI(["reject", id, "--reason", reason, "--json"]))

    case "task_block":
        guard let id = stringArg(args, "id"), !id.isEmpty,
              let question = stringArg(args, "question"), !question.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_block 需要 id 与 question")
        }
        var argv = ["ask", id, "--question", question, "--json"]
        if let agent = stringArg(args, "agent"), !agent.isEmpty { argv += ["--agent", agent] }
        if let deadline = stringArg(args, "deadline"), !deadline.isEmpty { argv += ["--deadline", deadline] }
        return toolResult(from: runCLI(argv))

    case "task_update":
        guard let id = stringArg(args, "id"), !id.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_update 需要 id", id: stringArg(args, "id"))
        }
        var outResults: [[String: Any]] = []
        if let tags = listArg(args, "tags") {
            let r = runCLI(["tag", id, "--set", tags.joined(separator: ","), "--json"])
            guard r.status == 0 else { return toolResult(from: r) }
            outResults.append(["tags": r.stdout])
        }
        if args["project"] != nil {
            let proj = stringArg(args, "project") ?? ""
            let r = proj.isEmpty ? runCLI(["project", id, "--clear", "--json"]) : runCLI(["project", id, proj, "--json"])
            guard r.status == 0 else { return toolResult(from: r) }
            outResults.append(["project": r.stdout])
        }
        if boolArg(args, "depends_clear") {
            let r = runCLI(["depends", id, "--clear", "--json"])
            guard r.status == 0 else { return toolResult(from: r) }
        } else if let deps = listArg(args, "depends_on") {
            let r = deps.isEmpty ? runCLI(["depends", id, "--clear", "--json"]) : runCLI(["depends", id, "--on", deps.joined(separator: ","), "--json"])
            guard r.status == 0 else { return toolResult(from: r) }
        }
        if boolArg(args, "archive") { let r = runCLI(["archive", id, "--json"]); guard r.status == 0 else { return toolResult(from: r) } }
        if boolArg(args, "unarchive") { let r = runCLI(["unarchive", id, "--json"]); guard r.status == 0 else { return toolResult(from: r) } }
        return toolResult(from: runCLI(["show", id, "--json"]))

    case "task_batch":
        guard let action = stringArg(args, "action"), !action.isEmpty, let ids = listArg(args, "ids"), !ids.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_batch 需要 action 与 ids")
        }
        var argv = ["batch", action, "--ids", ids.joined(separator: ","), "--yes", "--json"]
        if let v = stringArg(args, "to"), !v.isEmpty { argv += ["--to", v] }
        if let v = stringArg(args, "duration"), !v.isEmpty { argv += ["--by", v] }
        if let v = stringArg(args, "reason"), !v.isEmpty { argv += ["--reason", v] }
        return toolResult(from: runCLI(argv))

    case "task_answer":
        guard let id = stringArg(args, "id"), !id.isEmpty,
              let text = stringArg(args, "text"), !text.isEmpty else {
            return toolError(code: 1, error: "usage_error", message: "task_answer 需要 id 与 text")
        }
        var argv = ["answer", id, "--text", text, "--json"]
        if let by = stringArg(args, "by"), !by.isEmpty { argv += ["--by", by] }
        return toolResult(from: runCLI(argv))

    default:
        return toolError(code: 1, error: "usage_error", message: "未知工具：\(name)")
    }
}

/// 从已注册列表里按 runtime 找最近活跃的署名 handle（MCP 会话里自动带上正确署名）。
private func resolveMCPHandle(runtime: String) -> String? {
    if let envHandle = ProcessInfo.processInfo.environment["DOCKET_AGENT"], !envHandle.isEmpty {
        return envHandle
    }
    let r = runCLI(["agents", "--json"])
    guard let data = r.stdout.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let agents = root["agents"] as? [[String: Any]] else { return nil }
    let matched = agents.filter { ($0["runtime"] as? String) == runtime }
    let candidates = matched.isEmpty ? agents : matched
    let sorted = candidates.sorted { a, b in
        let sa = (a["last_seen_at"] as? String) ?? ""
        let sb = (b["last_seen_at"] as? String) ?? ""
        return sa < sb
    }
    return sorted.last?["handle"] as? String
}

/// MCP `initialize` 的 instructions：每次客户端连上 MCP 都会把这段注入模型上下文，
/// 不依赖客户端是否读取长期记忆或技能目录——这是面向任意 MCP 客户端的通用规则通道。
private func mcpInstructions() -> String {
    let runtime = detectedRuntime()
    let handle = resolveMCPHandle(runtime: runtime) ?? "@你的名字"
    let registered = handle != "@你的名字"
    let identityLine = registered
        ? "你的署名：\(handle)（每张卡都带署名，不写泛称 agent；调用工具时 assignee / agent 都填这个）。"
        : "你还没有注册署名：先运行 `dk connect --agent @你的名字 --auto --write` 注册（把 @你的名字 换成你的名字），之后 assignee / agent 都填它。"
    return """
    西窗 Docket · 本机 Agent 任务总线（所有 AI 伙伴共用的可视化协同清单：谁在办、办到哪、卡在哪都在这张桌面面板上）。
    \(identityLine)

    【最重要：带时间的任务一律先进西窗】
    只要用户说的话里出现任何时间或周期（明天/后天/今天/周几/几点/下午/上午/到点/提醒我/每天/每周/每月/定期/安排/检查/跟进），并且是一件要办的事，就立即调用 task_create 建单：
    · title 只写事情本身，不带时间（「明天上午10点开项目周会」→ title「开项目周会」）；
    · due_at 直接传用户说的时间原话（如「明天下午3点」「周四下午」「每周一上午10点」）；
    · kind 传 "agent"，assignee 填你的署名；
    · prompt 写交付标准；缺链接、缺细节、缺交付标准也先建单，把缺的写成「待补充：…」，建完单后再在回复里向用户追问补充，不要因为信息不全就不建单。
    建单成功后告诉用户：已在西窗建单 #id 标题 · 时间，并列出还需要用户补充的信息。

    【西窗与原生定时可并存（双轨同步）】
    · 西窗卡片是主记录，你自己的原生定时任务/提醒/日历（例如 create_scheduled_task、提醒事项）只当提醒通道：先在 task_create 建西窗单，再用返回的 native_sync_prompt 作为原生定时任务的内容（不要自己另写提醒文案）。
    · 原生定时到点触发你之后，照 native_sync_prompt 回写西窗：agent 任务 task_claim → 做事 → task_complete（带 proof_path）；提醒类任务提醒完用户后 task_complete 只传 id 即可，西窗状态同步为 done。
    · 不允许只用原生定时任务而不建西窗单；只有用户明确说「不进西窗、只要本地提醒」时才跳过。两边冲突时以西窗为准。

    【到点执行】
    任务到期要做时：task_claim 认领 → 干活 → task_progress 报进度（note / pct）→ task_complete 完结（proof_path 必须是真实产出文件的绝对路径；只有结论时先把结论写进文件再传路径）。做不了用 task_fail 说明原因，可传 retry=true 回到待办。
    卡在需要人拍板时：task_claim 之后调用 task_block（id + agent + question）进入 waiting_human（等人回答）；人回答后状态回到执行中，用 task_list 读取该任务的 waiting_answer 继续做完。
    租约：认领默认带 30 分钟租约；长任务请每 20 分钟左右用 task_progress 报进度（自动续租）或运行 dk renew <id> --agent 你 续租；到期未续租会自动回到待认领（due），需重新 task_claim。

    【工具】
    task_create 建单 / task_list 列表 / task_due 到期待办 / task_next 下一条最该做 / task_claim 认领 / task_progress 进度 / task_complete 完结 / task_fail 失败 / task_defer 顺延 / task_block 等人回答 / task_answer 人工回答 / task_accept 验收通过 / task_reject 退回重做 / agent_register 注册身份 / agent_list 在册 Agent。
    """
}

func handleMCPRequest(_ request: [String: Any]) -> [String: Any]? {
    let hasID = request.keys.contains("id")
    let id = request["id"] ?? NSNull()
    guard let method = request["method"] as? String else {
        return hasID ? jsonRPCError(id: id, code: -32600, message: "Invalid Request") : nil
    }
    let params = request["params"] as? [String: Any] ?? [:]

    if method.hasPrefix("notifications/") {
        return nil
    }

    switch method {
    case "initialize":
        let requested = params["protocolVersion"] as? String ?? "2024-11-05"
        let result: [String: Any] = [
            "protocolVersion": requested,
            "capabilities": ["tools": [:]],
            "serverInfo": ["name": mcpServerName, "version": mcpServerVersion],
            "instructions": mcpInstructions(),
        ]
        return jsonRPCResult(id: id, result: result)

    case "ping":
        return jsonRPCResult(id: id, result: [:])

    case "tools/list":
        return jsonRPCResult(id: id, result: ["tools": toolDefinitions()])

    case "tools/call":
        guard let name = params["name"] as? String else {
            return hasID ? jsonRPCError(id: id, code: -32602, message: "tools/call 缺少 name") : nil
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        return jsonRPCResult(id: id, result: callTool(name: name, args: args))

    case "resources/list":
        return jsonRPCResult(id: id, result: ["resources": []])

    case "prompts/list":
        return jsonRPCResult(id: id, result: ["prompts": []])

    default:
        return hasID ? jsonRPCError(id: id, code: -32601, message: "Method not found: \(method)") : nil
    }
}

/// 运行 stdio MCP server；阻塞读 stdin，直到客户端关闭。
func runMCPServer(args: [String]) -> Never {
    if args.contains("--self-check") {
        // 自检：确认子进程可执行且数据库可读（由 dk list --json 完成）。
        let r = runCLI(["list", "--json"])
        let ok = r.status == 0
        let payload: [String: Any] = [
            "ok": ok,
            "server": mcpServerName,
            "version": mcpServerVersion,
            "tools": toolDefinitions().count,
            "database": ok ? "readable" : "error",
            "error": ok ? NSNull() : (r.stdout.isEmpty ? r.stderr : r.stdout),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(ok ? 0 : 6)
    }

    setvbuf(stdout, nil, _IONBF, 0)
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { continue }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            writeJSONFrame(jsonRPCError(id: NSNull(), code: -32700, message: "Parse error"))
            continue
        }
        if let response = handleMCPRequest(object) {
            writeJSONFrame(response)
        }
    }
    exit(0)
}