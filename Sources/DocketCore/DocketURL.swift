import Foundation

/// `docket://` URL 解析（v0.8 遗留 #2）。
/// 目前只支持 `docket://add?...`：把一条任务通过链接直接写进西窗。
public enum DocketURL {
    public struct AddRequest: Equatable, Sendable {
        public var title: String
        public var note: String?
        public var kind: TaskKind
        public var dueAt: Date?
        public var prompt: String?
        public var priority: Int
        public var assignee: String?
        public var inputLinks: [String]
        public var attachments: [String]
        public var acceptance: String?
        // v1.2–v1.3：快捷指令/外部链接可一并带入标签、项目、验收关（可选）
        public var tags: [String] = []
        public var project: String? = nil
        public var reviewRequired: Bool = false

        public init(title: String, note: String? = nil, kind: TaskKind = .remind, dueAt: Date? = nil,
                    prompt: String? = nil, priority: Int = 3, assignee: String? = nil,
                    inputLinks: [String] = [], attachments: [String] = [], acceptance: String? = nil,
                    tags: [String] = [], project: String? = nil, reviewRequired: Bool = false) {
            self.title = title; self.note = note; self.kind = kind; self.dueAt = dueAt
            self.prompt = prompt; self.priority = priority; self.assignee = assignee
            self.inputLinks = inputLinks; self.attachments = attachments; self.acceptance = acceptance
            self.tags = tags; self.project = project; self.reviewRequired = reviewRequired
        }
    }

    public enum ParseError: LocalizedError, Equatable {
        case unsupported(String)
        case missingTitle
        case invalidKind(String)
        case invalidPriority(String)
        case invalidTime(String)
        case invalidAssignee(String)

        public var errorDescription: String? {
            switch self {
            case .unsupported(let s):
                return "不支持的西窗链接：\(s)。目前支持 docket://add?title=…"
            case .missingTitle:
                return "缺少 title 参数：例如 docket://add?title=写周报&kind=agent"
            case .invalidKind(let s):
                return "kind 只能是 remind 或 agent，收到：\(s)"
            case .invalidPriority(let s):
                return "priority 应为 P0–P3 或 0–3，收到：\(s)"
            case .invalidTime(let s):
                return "at 时间无法识别：\(s)。请用 2026-12-28 10:00 或 ISO8601"
            case .invalidAssignee(let s):
                return "assignee 署名不合法：\(s)。应形如 @小浣熊（@ + 中文/小写英文/数字/-/_，1–24 字）"
            }
        }
    }

    public static func parse(_ url: URL) throws -> AddRequest {
        guard url.scheme?.lowercased() == "docket" else {
            throw ParseError.unsupported(url.absoluteString)
        }
        let host = (url.host ?? "").lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let action = host.isEmpty ? path : host
        guard action == "add" else { throw ParseError.unsupported(url.absoluteString) }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ names: String...) -> String? {
            for n in names {
                if let v = items.first(where: { $0.name.lowercased() == n })?.value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                    return v
                }
            }
            return nil
        }
        guard let title = value("title") else { throw ParseError.missingTitle }

        let kindRaw = (value("kind") ?? "remind").lowercased()
        let kind: TaskKind
        switch kindRaw {
        case "remind": kind = .remind
        case "agent": kind = .agent
        default: throw ParseError.invalidKind(kindRaw)
        }

        var priority = 3
        if let pText = value("priority", "priority") {
            guard let p = parsePriority(pText) else { throw ParseError.invalidPriority(pText) }
            priority = p
        }

        var dueAt: Date?
        if let atText = value("at", "due") {
            guard let d = parseDate(atText) else { throw ParseError.invalidTime(atText) }
            dueAt = d
        }

        var assignee: String?
        if let rawAssignee = value("assignee", "agent") {
            guard let normalized = try? AgentHandle.normalize(rawAssignee) else {
                throw ParseError.invalidAssignee(rawAssignee)
            }
            assignee = normalized
        }

        func split(_ raw: String?) -> [String] {
            guard let raw, !raw.isEmpty else { return [] }
            return raw.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        let tagRaw = split(value("tags", "tag")).flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "#,， ")) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let reviewRaw = (value("review", "review_required") ?? "").lowercased()
        let reviewRequired = ["1", "true", "yes", "on"].contains(reviewRaw)

        return AddRequest(
            title: title,
            note: value("note"),
            kind: kind,
            dueAt: dueAt,
            prompt: value("prompt"),
            priority: priority,
            assignee: assignee,
            inputLinks: split(value("links", "link", "input_links")),
            attachments: split(value("attachments", "attachment")),
            acceptance: value("acceptance"),
            tags: tagRaw,
            project: value("project"),
            reviewRequired: reviewRequired
        )
    }

    static func parsePriority(_ text: String) -> Int? {
        let s = text.lowercased().trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("p"), let n = Int(s.dropFirst()), (0...3).contains(n) { return n }
        if let n = Int(s), (0...3).contains(n) { return n }
        return nil
    }

    static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // v1.3：链接 at 支持自然语言时间（明天下午3点 / 每周一上午10点 等）
        let natural = NaturalTimeParser.parse(trimmed)
        if natural.ok, let local = natural.dueLocal {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd HH:mm"
            if let d = f.date(from: local) { return d }
        }
        let formats = ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"]
        for fmt in formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current
            f.dateFormat = fmt
            if let d = f.date(from: trimmed) { return d }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: trimmed)
    }
}
