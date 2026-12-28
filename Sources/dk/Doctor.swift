import Foundation
import DocketCore

let docketAppBundle = "/Applications/西窗Docket.app"
let docketHomeAppBundle = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/西窗Docket.app").path

func fileContains(_ path: String, _ needle: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: path),
          let text = String(data: data, encoding: .utf8) else { return false }
    return text.contains(needle)
}

func docketDoctorReport(store: TaskStore) -> [String: Any] {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    var checks: [[String: Any]] = []
    func add(_ id: String, _ status: String, _ title: String, _ detail: String, fix: String? = nil) {
        var c: [String: Any] = ["id": id, "status": status, "title": title, "detail": detail]
        if let fix { c["fix"] = fix }
        checks.append(c)
    }

    // 1) 数据库
    let count = (try? store.filteredTasks(includeDone: true, includeArchived: true).count) ?? -1
    let schema = store.schemaVersion
    add("db", schema >= 4 ? "ok" : "warn", "数据库", "可读，schema v\(schema)，共 \(max(0, count)) 条任务（\(store.dbURL.path)）",
        fix: schema >= 4 ? nil : "重启一次 dk 或 App 触发自动迁移")

    // 2) 版本与 dk 软链
    let currentPath = dkExecutablePath()
    let link = home.appendingPathComponent(".local/bin/dk").path
    if fm.fileExists(atPath: link) {
        let target = (try? fm.destinationOfSymbolicLink(atPath: link)) ?? link
        add("dk_link", "ok", "dk 命令", "\(link) → \(target)")
    } else {
        add("dk_link", "warn", "dk 命令", "未发现 ~/.local/bin/dk 软链（当前运行：\(currentPath)）",
            fix: "ln -sf \"\(currentPath)\" ~/.local/bin/dk && export PATH=\"$HOME/.local/bin:$PATH\"")
    }
    let appBundle = fm.fileExists(atPath: docketHomeAppBundle) ? docketHomeAppBundle : (fm.fileExists(atPath: docketAppBundle) ? docketAppBundle : nil)
    if let appBundle, let info = NSDictionary(contentsOfFile: appBundle + "/Contents/Info.plist"),
       let ver = info["CFBundleShortVersionString"] as? String {
        let match = ver == dkVersion
        add("version", match ? "ok" : "warn", "版本一致", match ? "dk 与 App 均为 \(ver)" : "dk \(dkVersion) / App \(ver)",
            fix: match ? nil : "运行 scripts/install.sh --no-open 重新安装同步版本")
    } else {
        add("version", "warn", "App 安装", "未在 ~/Applications 或 /Applications 发现 西窗Docket.app", fix: "运行 scripts/install.sh")
    }

    // 3) App / LaunchAgent
    let pg = Process(); pg.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); pg.arguments = ["-f", "西窗Docket.app"]
    let pipe = Pipe(); pg.standardOutput = pipe; pg.standardError = FileHandle.nullDevice
    try? pg.run(); pg.waitUntilExit()
    let appRunning = pg.terminationStatus == 0
    add("app_running", appRunning ? "ok" : "warn", "App 运行", appRunning ? "西窗Docket.app 进程在运行" : "未检测到 App 进程",
        fix: appRunning ? nil : "open ~/Applications/西窗Docket.app")
    let laDir = home.appendingPathComponent("Library/LaunchAgents")
    let laFiles = ((try? fm.contentsOfDirectory(atPath: laDir.path)) ?? []).filter { $0.lowercased().contains("docket") && $0.hasSuffix(".plist") }
    add("launch_agent", laFiles.isEmpty ? "warn" : "ok", "登录自启", laFiles.isEmpty ? "未安装 LaunchAgent（重启后需手动打开）" : "已安装：\(laFiles.joined(separator: ", "))",
        fix: laFiles.isEmpty ? "在东窗设置里打开「登录时自动启动」或重跑 scripts/install.sh --with-launchagent" : nil)

    // 4) Agent 注册
    let agents = (try? store.listAgents()) ?? []
    let activeAgents = agents.filter { $0.status == "active" }
    add("agents", activeAgents.isEmpty ? "warn" : "ok", "已注册 Agent", activeAgents.isEmpty ? "还没有 Agent 入驻" : "\(activeAgents.count) 位：" + activeAgents.map { $0.handle }.joined(separator: "、"),
        fix: activeAgents.isEmpty ? "让 Agent 运行：dk connect --agent @名字 --runtime 类型 --auto --write" : nil)

    // 5) MCP 配置探测（只看是否含 docket，不输出文件内容）
    let mcpProbes: [(String, String)] = [
        ("Claude Code", ".claude.json"), ("Cursor", ".cursor/mcp.json"), ("Codex", ".codex/config.toml"),
        ("WorkBuddy", ".workbuddy/mcp.json"), ("千问办公", ".qwenworkcn/mcp.json"),
        ("小浣熊", "Library/Application Support/office-raccoon/agent/config/mcp.json"),
    ]
    var mcpFound: [String] = []
    for (name, rel) in mcpProbes {
        let p = home.appendingPathComponent(rel).path
        if fileContains(p, "docket") { mcpFound.append(name) }
    }
    add("mcp", mcpFound.isEmpty ? "warn" : "ok", "MCP 配置", mcpFound.isEmpty ? "未在常见客户端配置里发现 docket（CLI 仍直接可用）" : "已配置：" + mcpFound.joined(separator: "、"),
        fix: mcpFound.isEmpty ? "运行 dk connect --agent @名字 --auto --write 或让 Agent 按提示词配置 MCP" : nil)

    // 6) Webhook
    let targets = WebhookDispatcher.loadTargets()
    let pending = (try? store.dueWebhooks(now: Date.distantFuture, maxAttempts: 9999).count) ?? 0
    if targets.isEmpty {
        add("webhook", "ok", "出站 webhook", "未配置（可选功能，不影响使用）")
    } else if let first = targets.first, let url = URL(string: first.url), let host = url.host {
        add("webhook", "ok", "出站 webhook", "\(targets.count) 个目标（如 \(host)），未投递 \(pending) 条")
    } else {
        add("webhook", "warn", "出站 webhook", "有未投递 \(pending) 条或配置无效", fix: "看 ~/Library/Application Support/Docket/webhook.log；dk webhook-flush 重试")
    }

    // 7) 唤醒模板
    let wakeCfg = WakeCmdDispatcher.loadConfig()
    let states = WakeCmdDispatcher.templateStates(config: wakeCfg)
    if states.isEmpty {
        add("wake", "ok", "唤醒模板", "未配置（默认关闭、零模板）")
    } else {
        let approved = states.filter { $0.whitelisted && $0.approved && $0.valid && $0.executable }.count
        add("wake", wakeCfg?.isEnabled == true ? "ok" : "warn", "唤醒模板", "\(states.count) 个模板，\(approved) 个可用；enabled=\(wakeCfg?.isEnabled == true ? "true" : "false")",
            fix: wakeCfg?.isEnabled == true ? nil : "确认模板后用 dk wake-approve <id> 并启用 wake.json")
    }

    // 8) 回廊
    let colonBin = home.appendingPathComponent("电脑文件/工作文档/Colonnade/bin/colon").path
    let colonExisting = fm.fileExists(atPath: colonBin) || (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { fm.fileExists(atPath: String($0) + "/colon") }
    add("colon", "ok", "回廊关联", colonExisting ? "检测到 colon（可选增强）" : "未检测到回廊（可选，不影响本机任务）")

    // 9) 通知权限（CLI 无法直接读取授权状态，交给 App 判断）
    add("notify", "ok", "通知权限", "系统通知由 App 首次启动时申请；若没弹通知，到 系统设置 → 通知 → 西窗Docket 打开")

    let fails = checks.filter { ($0["status"] as? String) == "fail" }.count
    let warns = checks.filter { ($0["status"] as? String) == "warn" }.count
    let oks = checks.filter { ($0["status"] as? String) == "ok" }.count
    return [
        "schema_version": "v1.1", "ok": fails == 0, "version": dkVersion,
        "summary": ["ok": oks, "warn": warns, "fail": fails],
        "checks": checks,
        "next": fails == 0 && warns == 0 ? "全绿，可直接用：dk add … / dk list" : "按 fix 提示处理 warn/fail 项后重跑 dk doctor",
    ]
}

func printDoctor(_ report: [String: Any]) {
    print("西窗 Docket 体检 · dk \(dkVersion)")
    for c in (report["checks"] as? [[String: Any]] ?? []) {
        let st = c["status"] as? String ?? "ok"
        let mark = st == "ok" ? "✓" : (st == "warn" ? "⚠" : "✗")
        print("\(mark) \(c["title"] ?? "")：\(c["detail"] ?? "")")
        if let fix = c["fix"] as? String, !fix.isEmpty { print("   修复：\(fix)") }
    }
    if let s = report["summary"] as? [String: Int] {
        print("汇总：\(s["ok"] ?? 0) 正常 / \(s["warn"] ?? 0) 提醒 / \(s["fail"] ?? 0) 失败")
    }
    if let next = report["next"] as? String { print("下一步：\(next)") }
}
