import Foundation

/// v1.3 任务模板（本机配置，CLI 与 App 共用）。
public struct TaskTemplate: Codable, Equatable, Sendable {
    public var id: String
    public var titlePrefix: String?
    public var acceptance: String?
    public var prompt: String?
    public var note: String?
    public var kind: TaskKind?
    public var priority: Int?
    public var tags: [String]?
    public var project: String?
    public var review: Bool?
    public var recurrence: String?
    public var assignee: String?

    public init(id: String, titlePrefix: String? = nil, acceptance: String? = nil, prompt: String? = nil,
                note: String? = nil, kind: TaskKind? = nil, priority: Int? = nil, tags: [String]? = nil,
                project: String? = nil, review: Bool? = nil, recurrence: String? = nil, assignee: String? = nil) {
        self.id = id; self.titlePrefix = titlePrefix; self.acceptance = acceptance; self.prompt = prompt
        self.note = note; self.kind = kind; self.priority = priority; self.tags = tags
        self.project = project; self.review = review; self.recurrence = recurrence; self.assignee = assignee
    }
}

public enum TaskTemplateStore {
    public static var fileURL: URL {
        if let p = ProcessInfo.processInfo.environment["DOCKET_TEMPLATES"], !p.isEmpty {
            return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Docket/templates.json")
    }

    public static func load() -> [TaskTemplate] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([TaskTemplate].self, from: data) else { return [] }
        return list
    }

    public static func save(_ list: [TaskTemplate]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(list)
        try data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    @discardableResult
    public static func upsert(_ tpl: TaskTemplate) throws -> TaskTemplate {
        let cleanId = tpl.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, cleanId.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted.union(CharacterSet(charactersIn: "-_"))) == nil else {
            throw NSError(domain: "docket.template", code: 1, userInfo: [NSLocalizedDescriptionKey: "模板 id 仅支持字母、数字、-、_"])
        }
        var list = load()
        if let idx = list.firstIndex(where: { $0.id == cleanId }) { list[idx] = tpl } else { list.append(tpl) }
        try save(list)
        return tpl
    }

    public static func remove(id: String) throws -> Bool {
        var list = load()
        let before = list.count
        list.removeAll { $0.id == id }
        if list.count != before { try save(list); return true }
        return false
    }

    public static func get(_ id: String) -> TaskTemplate? { load().first { $0.id == id } }
}

/// v1.3 各客户端差异化接入提示词（MCP 优先 / CLI 兜底 / docket:// 备用）。
public enum ClientPlaybook {
    public static let knownRuntimes = ["claude-code", "cursor", "codex", "workbuddy", "qwenwork", "trae", "box-agent", "doubao", "dumate", "hermes", "openclaw", "generic-agent", "cli"]

    public static func displayName(_ runtime: String) -> String {
        switch runtime {
        case "claude-code": return "Claude Code"
        case "cursor": return "Cursor"
        case "codex": return "Codex"
        case "workbuddy": return "WorkBuddy"
        case "qwenwork": return "千问办公"
        case "trae": return "TRAE"
        case "box-agent", "xiaohuanxiong", "office-raccoon": return "小浣熊"
        case "doubao": return "豆包工作"
        case "dumate": return "百度搭子 DuMate"
        case "hermes": return "Hermes 桌面"
        case "openclaw": return "OpenClaw"
        default: return "通用 Agent / CLI"
        }
    }

    public static func preferredMode(_ runtime: String) -> String {
        switch runtime {
        case "claude-code", "cursor", "codex", "workbuddy", "qwenwork", "box-agent", "xiaohuanxiong", "office-raccoon": return "mcp"
        default: return "cli"
        }
    }

    /// 可一键复制给对应客户端的接入提示词；不含本机用户名、主目录或绝对路径。
    public static func prompt(runtime: String, handle: String) -> String {
        let r = runtime.lowercased()
        let h = handle.hasPrefix("@") ? handle : "@" + handle
        let name = displayName(r)
        let mode = preferredMode(r)
        let connect = "dk connect --agent \(h) --runtime \(r) --auto --write"
        var lines: [String] = []
        lines.append("你是西窗 Docket 的接入 Agent，我的署名是 \(h)。请按下面步骤接入本机西窗任务总线（\(name)）：")
        lines.append("1. 运行 `\(connect)` 注册身份并写入规则；再运行 `dk self-check --json` 确认在册。")
        if mode == "mcp" {
            lines.append("2. 优先使用西窗 MCP（stdio：command=dk args=[mcp]），工具 task_create / task_list / task_claim / task_progress / task_complete / task_block / task_answer。若客户端不显示西窗工具，改用 dk CLI 兜底（完全相同）。")
        } else {
            lines.append("2. 以 dk CLI 为主（若客户端支持 MCP，可加 command=dk args=[mcp]；不支持也不影响）：带时间的事先 `dk add \"<标题>\" --at \"<时间原话>\" --kind agent --assignee \(h) --json`；到点 claim → 做事 → done --proof。")
        }
        lines.append("3. 只要我说的事带时间（明天/周几/几点/每天/每周/安排/检查/跟进/提醒），立即先建西窗单，再把返回的 native_sync_prompt 设为客户端原生定时内容；原生到点后必须回写西窗（agent：claim→done --proof；提醒类：dk done --by manual），两边状态同步完成。")
        lines.append("4. 缺链接、缺细节也先建单，把待补充写进 prompt；不要只用原生提醒/日历替代西窗。")
        lines.append("5. 不装 CLI 或临时从外部链接建单可备用：`docket://add?title=<标题>&at=<时间>&kind=agent&assignee=\(h)`（需本机已安装西窗）。")
        lines.append("6. 完成后回报：已建单编号/标题/时间，以及还需我补充什么。")
        return lines.joined(separator: "\n")
    }
}
