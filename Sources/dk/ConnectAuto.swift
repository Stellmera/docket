import Foundation
import DocketCore

/// A2：受控 MCP 配置自动写入（只碰以下明确路径，不写系统目录）。
enum McpConfigSupport {
    struct Spec {
        let runtime: String
        let url: URL
        let isToml: Bool
    }

    static func spec(for runtime: String) -> Spec? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        switch runtime {
        case "claude-code":
            return Spec(runtime: runtime, url: home.appendingPathComponent(".claude.json"), isToml: false)
        case "cursor":
            return Spec(runtime: runtime, url: home.appendingPathComponent(".cursor/mcp.json"), isToml: false)
        case "workbuddy":
            return Spec(runtime: runtime, url: home.appendingPathComponent(".workbuddy/mcp.json"), isToml: false)
        case "qwenwork":
            return Spec(runtime: runtime, url: home.appendingPathComponent(".qwenworkcn/mcp.json"), isToml: false)
        case "codex":
            return Spec(runtime: runtime, url: home.appendingPathComponent(".codex/config.toml"), isToml: true)
        case "box-agent", "xiaohuanxiong", "office-raccoon":
            let env = ProcessInfo.processInfo.environment
            let url: URL
            if let p = env["BOX_AGENT_MCP_CONFIG_PATH"], !p.isEmpty {
                url = URL(fileURLWithPath: p)
            } else {
                url = home.appendingPathComponent("Library/Application Support/office-raccoon/agent/config/mcp.json")
            }
            return Spec(runtime: runtime, url: url, isToml: false)
        default:
            return nil
        }
    }

    static func supportedRuntimes() -> [String] {
        ["claude-code", "cursor", "workbuddy", "qwenwork", "box-agent", "codex"]
    }

    static func readText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    static func readJSON(_ url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func jsonHasDocket(_ url: URL, dkPath: String) -> Bool {
        guard let servers = readJSON(url)["mcpServers"] as? [String: Any],
              let existing = servers["docket"] as? [String: Any] else { return false }
        return (existing["command"] as? String) == dkPath && (existing["args"] as? [String]) == ["mcp"]
    }

    static func tomlHasDocket(_ url: URL, dkPath: String) -> Bool {
        let text = readText(url)
        return text.contains("[mcp_servers.docket]") && text.contains(dkPath)
    }

    /// 干跑：不改文件，只描述会做什么。
    static func preview(runtime: String, dkPath: String) -> [String: Any] {
        guard let sp = spec(for: runtime) else {
            return ["runtime": runtime, "supported": false, "would_write": false,
                    "note": "该客户端没有标准本地 MCP 配置文件，已退回复制提示词/手动配置"]
        }
        let fm = FileManager.default
        let dirExists = fm.fileExists(atPath: sp.url.deletingLastPathComponent().path)
        let fileExists = fm.fileExists(atPath: sp.url.path)
        let already = sp.isToml ? tomlHasDocket(sp.url, dkPath: dkPath) : jsonHasDocket(sp.url, dkPath: dkPath)
        let backup = sp.url.appendingPathExtension("bak.docket")
        let action: String
        if already { action = "unchanged" }
        else if fileExists { action = "merge" }
        else if dirExists { action = "create" }
        else { action = "skip_missing_dir" }
        var obj: [String: Any] = [
            "runtime": runtime, "supported": true, "path": sp.url.path,
            "format": sp.isToml ? "toml" : "json",
            "file_exists": fileExists, "parent_exists": dirExists,
            "already_configured": already, "backup_path": backup.path,
            "would_write": (action == "merge" || action == "create"), "action": action,
        ]
        if action == "merge" || action == "create" {
            obj["diff"] = "+ [mcpServers.docket] command=\(dkPath) args=[\"mcp\"]（不覆盖其他已有配置）"
            if fileExists && !fm.fileExists(atPath: backup.path) { obj["backup_will_create"] = true }
        } else if action == "skip_missing_dir" {
            obj["note"] = "目标目录不存在，未做改动；可先启动一次该客户端或用 --write 前手动创建目录"
        } else if already {
            obj["diff"] = ""
        }
        return obj
    }

    /// 正式写入（由 connect 路径调用）。返回是否成功/已配置。
    static func write(runtime: String, dkPath: String) -> Bool {
        guard let sp = spec(for: runtime) else { return false }
        if sp.isToml { return ensureCodexMcpConfig(mcpURL: sp.url, dkPath: dkPath) }
        return ensureJsonMcpConfig(mcpURL: sp.url, dkPath: dkPath)
    }

    /// 回滚：优先恢复 .bak.docket 备份；码表配置无备份时仅移除 docket 条目。
    static func revert(runtime: String) -> [String: Any] {
        guard let sp = spec(for: runtime) else {
            return ["runtime": runtime, "ok": false, "message": "该客户端不支持自动回滚（未受控写入）"]
        }
        let fm = FileManager.default
        let backup = sp.url.appendingPathExtension("bak.docket")
        if fm.fileExists(atPath: backup.path) {
            do {
                if fm.fileExists(atPath: sp.url.path) { try fm.removeItem(at: sp.url) }
                try fm.copyItem(at: backup, to: sp.url)
                try fm.removeItem(at: backup)
                return ["runtime": runtime, "ok": true, "path": sp.url.path, "action": "restored_backup"]
            } catch {
                return ["runtime": runtime, "ok": false, "path": sp.url.path, "message": error.localizedDescription]
            }
        }
        // 没有备份：精确移除我们添加的 docket 条目
        if sp.isToml {
            var text = readText(sp.url)
            guard !text.isEmpty else { return ["runtime": runtime, "ok": true, "action": "noop", "message": "无配置文件"] }
            let lines = text.components(separatedBy: "\n")
            var out: [String] = []
            var skipping = false
            for line in lines {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("[") {
                    skipping = (t == "[mcp_servers.docket]")
                }
                if !skipping { out.append(line) }
            }
            let updated = out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
            try? updated.write(to: sp.url, atomically: true, encoding: .utf8)
            return ["runtime": runtime, "ok": true, "path": sp.url.path, "action": "removed_docket_section"]
        } else {
            var root = readJSON(sp.url)
            guard var servers = root["mcpServers"] as? [String: Any], servers["docket"] != nil else {
                return ["runtime": runtime, "ok": true, "action": "noop", "message": "配置中没有 docket 条目"]
            }
            servers.removeValue(forKey: "docket")
            root["mcpServers"] = servers
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: sp.url, options: .atomic)
            }
            return ["runtime": runtime, "ok": true, "path": sp.url.path, "action": "removed_docket_entry"]
        }
    }
}

/// Codex 使用 TOML：幂等追加/更新 [mcp_servers.docket] 段（首次备份 .bak.docket）。
func ensureCodexMcpConfig(mcpURL: URL, dkPath: String) -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: mcpURL.deletingLastPathComponent().path) else { return false }
    let existing = (try? String(contentsOf: mcpURL, encoding: .utf8)) ?? ""
    let desired = "[mcp_servers.docket]\ncommand = \"\(dkPath)\"\nargs = [\"mcp\"]\n"
    if existing.contains("[mcp_servers.docket]") && existing.contains("command = \"\(dkPath)\"") {
        return true
    }
    let backup = mcpURL.appendingPathExtension("bak.docket")
    if fm.fileExists(atPath: mcpURL.path), !fm.fileExists(atPath: backup.path) {
        try? fm.copyItem(at: mcpURL, to: backup)
    }
    var lines = existing.components(separatedBy: "\n")
    var out: [String] = []
    var skip = false
    for line in lines {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") { skip = (t == "[mcp_servers.docket]") }
        if !skip { out.append(line) }
    }
    while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
    if !out.isEmpty { out.append("") }
    let updated = out.joined(separator: "\n") + "\n" + desired
    do {
        try updated.write(to: mcpURL, atomically: true, encoding: .utf8)
        return true
    } catch {
        FileHandle.standardError.write(Data("warning: 写入 \(mcpURL.path) 失败：\(error.localizedDescription)\n".utf8))
        return false
    }
}
