import Foundation
import SQLite3

/// 任务类型：remind 只提醒由人完结；agent 到点交由 agent 执行并凭产出物完结。
public enum TaskKind: String, Codable, Sendable {
    case remind
    case agent
}

/// 状态机：pending -> due -> running -> done / failed / skipped；running 可进入 waiting_human 等人回答，回答后回到原状态。
public enum TaskStatus: String, Codable, Sendable {
    case pending
    case due
    case running
    case waitingHuman = "waiting_human"
    case pendingReview = "pending_review"
    case done
    case failed
    case skipped
}

/// 任务事件（v0.9.2）：卡片回一句 / 等人回答 / 验收 / 退回等留痕，后续 timeline 与 webhook 复用。
public struct TaskEvent: Equatable, Sendable {
    public let id: Int64
    public let taskId: String
    public let kind: String
    public let actor: String?
    public let text: String?
    public let createdAt: Date
}

/// 列表排序：到期优先（默认）或优先级优先。
public enum TaskSort: String, Codable, Sendable {
    case due
    case priority
}

/// 一条任务。字段与 tasks 表一一对应；时间统一以 UTC ISO8601 字符串落库。
public struct DocketTask: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var note: String?
    public var kind: TaskKind
    public var dueAt: Date?
    public var status: TaskStatus
    public var prompt: String?
    public var outputPath: String?
    public var completedBy: String?
    public var completedAt: Date?
    public var retryCount: Int
    public var owner: String
    public var sortOrder: Double
    public let createdAt: Date
    public var updatedAt: Date

    /// 优先级 0=P0 紧急 … 3=P3 无，默认 3。
    public var priority: Int
    /// 顺延次数与最近一次顺延前的到期时间。
    public var deferCount: Int
    public var deferredFrom: Date?
    /// 循环预留（v0.3/v0.4 才启用生成逻辑）：规则、模式、父实例、幂等键。
    public var recurrence: String?
    public var recurrenceMode: String?
    public var parentId: String?
    public var occurrenceKey: String?

    // v0.3 多 Agent 协作字段
    /// 指派对象（只表达指派，不等于认领）。
    public var assignee: String?
    /// 实际认领者；running 态唯一持有者。
    public var claimedBy: String?
    public var progressNote: String?
    /// agent 自报进度 0–100，不是系统实测。
    public var progressPct: Int?
    public var heartbeatAt: Date?
    public var source: String
    public var externalRef: String?
    public var idempotencyKey: String?

    // v0.8 遗留字段（v0.8.2 后补）：输入链接、附件路径、验收口径。
    public var inputLinks: [String]
    public var attachments: [String]
    public var acceptance: String?

    // v0.9 到点必达：原生定时绑定状态与兜底唤醒记录。
    public var nativeBound: Bool
    public var nativeRef: String?
    public var nativeBoundBy: String?
    public var nativeBoundAt: Date?
    public var wakeMode: String?
    public var wakeAttempts: Int
    public var lastWakeAt: Date?

    // v0.9.1 人工备忘与等人回答：memo 仅本机 App 可见，绝不进入 taskJSON / MCP / 原生同步语。
    public var memo: String?
    public var waitingFrom: String?
    public var waitingQuestion: String?
    public var waitingBy: String?
    public var waitingAt: Date?
    public var waitingAnswer: String?

    // v1.0.0 claim 租约：running 任务到期未续租则回池回 due。
    public var leaseExpiresAt: Date?
    public var leaseSeconds: Int?

    // v1.0.1 人侧验收关（按任务开启）：agent 提交后停在 pending_review，待人 accept / reject。
    public var reviewRequired: Bool

    // v1.1–v1.3：依赖、标签/项目、归档、等待人回答时效。
    public var dependsOn: [String]
    public var tags: [String]
    public var project: String?
    public var archivedAt: Date?
    public var waitingDeadlineAt: Date?
    public var waitingRemindedAt: Date?

    /// 仅 App 列表刷新时填充：最近一条事件，用于卡片气泡（不落 tasks 表、不进入 taskJSON）。
    public var latestEventKind: String? = nil
    public var latestEventText: String? = nil

    /// 是否 Agent / 外部命令写入的任务（App 人手建单 source=human）。
    public var isAgentAuthored: Bool { source != "human" }

    /// Agent 写入的说明：给 Agent 的指令优先，其次详细描述；仅 Agent 写任务时返回。
    /// 详情面板对这段只读展示，人工补充另存 memo。
    public var agentDetailText: String? {
        guard isAgentAuthored else { return nil }
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let n = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !p.isEmpty && !n.isEmpty && p != n { return p + "\n\n" + n }
        if !p.isEmpty { return p }
        return n.isEmpty ? nil : n
    }

    /// 是否值得打开任务详情（供悬浮预览/右键菜单判断）。
    public var hasAnyDetail: Bool {
        if isAgentAuthored {
            return agentDetailText != nil || !(memo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        }
        return !(note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    /// 到点前是否还需要绑定原生定时（agent + 有 due_at + 未绑定）。
    public var needsNativeSync: Bool {
        kind == .agent && dueAt != nil && !nativeBound
    }

    /// 已触发过兜底唤醒、仍未认领（卡片标「⚠ 未唤醒」）。
    public var isOverdueUnclaimed: Bool {
        kind == .agent && (status == .pending || status == .due) && dueAt != nil && wakeAttempts > 0
    }

    public init(
        id: String,
        title: String,
        note: String? = nil,
        kind: TaskKind = .remind,
        dueAt: Date? = nil,
        status: TaskStatus = .pending,
        prompt: String? = nil,
        outputPath: String? = nil,
        completedBy: String? = nil,
        completedAt: Date? = nil,
        retryCount: Int = 0,
        owner: String = "local",
        sortOrder: Double = 0,
        createdAt: Date,
        updatedAt: Date,
        priority: Int = 3,
        deferCount: Int = 0,
        deferredFrom: Date? = nil,
        recurrence: String? = nil,
        recurrenceMode: String? = nil,
        parentId: String? = nil,
        occurrenceKey: String? = nil,
        assignee: String? = nil,
        claimedBy: String? = nil,
        progressNote: String? = nil,
        progressPct: Int? = nil,
        heartbeatAt: Date? = nil,
        source: String = "human",
        externalRef: String? = nil,
        idempotencyKey: String? = nil,
        inputLinks: [String] = [],
        attachments: [String] = [],
        acceptance: String? = nil,
        nativeBound: Bool = false,
        nativeRef: String? = nil,
        nativeBoundBy: String? = nil,
        nativeBoundAt: Date? = nil,
        wakeMode: String? = nil,
        wakeAttempts: Int = 0,
        lastWakeAt: Date? = nil,
        memo: String? = nil,
        waitingFrom: String? = nil,
        waitingQuestion: String? = nil,
        waitingBy: String? = nil,
        waitingAt: Date? = nil,
        waitingAnswer: String? = nil,
        leaseExpiresAt: Date? = nil,
        leaseSeconds: Int? = nil,
        reviewRequired: Bool = false,
        dependsOn: [String] = [],
        tags: [String] = [],
        project: String? = nil,
        archivedAt: Date? = nil,
        waitingDeadlineAt: Date? = nil,
        waitingRemindedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.note = note
        self.kind = kind
        self.dueAt = dueAt
        self.status = status
        self.prompt = prompt
        self.outputPath = outputPath
        self.completedBy = completedBy
        self.completedAt = completedAt
        self.retryCount = retryCount
        self.owner = owner
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.priority = priority
        self.deferCount = deferCount
        self.deferredFrom = deferredFrom
        self.recurrence = recurrence
        self.recurrenceMode = recurrenceMode
        self.parentId = parentId
        self.occurrenceKey = occurrenceKey
        self.assignee = assignee
        self.claimedBy = claimedBy
        self.progressNote = progressNote
        self.progressPct = progressPct
        self.heartbeatAt = heartbeatAt
        self.source = source
        self.externalRef = externalRef
        self.idempotencyKey = idempotencyKey
        self.inputLinks = inputLinks
        self.attachments = attachments
        self.acceptance = acceptance
        self.nativeBound = nativeBound
        self.nativeRef = nativeRef
        self.nativeBoundBy = nativeBoundBy
        self.nativeBoundAt = nativeBoundAt
        self.wakeMode = wakeMode
        self.wakeAttempts = wakeAttempts
        self.lastWakeAt = lastWakeAt
        self.memo = memo
        self.waitingFrom = waitingFrom
        self.waitingQuestion = waitingQuestion
        self.waitingBy = waitingBy
        self.waitingAt = waitingAt
        self.waitingAnswer = waitingAnswer
        self.leaseExpiresAt = leaseExpiresAt
        self.leaseSeconds = leaseSeconds
        self.reviewRequired = reviewRequired
        self.dependsOn = dependsOn
        self.tags = tags
        self.project = project
        self.archivedAt = archivedAt
        self.waitingDeadlineAt = waitingDeadlineAt
        self.waitingRemindedAt = waitingRemindedAt
    }
}

/// Agent 署名 handle 规范：`@` + 中文 / 小写英文字母 / 数字 / `-` / `_`，1–24 字符。
/// 英文字母统一转小写；中文原样保留（如 `@小浣熊`、`@trae`）。
public enum AgentHandle {
    public static func normalize(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("@") { s.removeFirst() }
        s = s.lowercased()
        guard !s.isEmpty, s.count <= 24 else {
            throw TaskStoreError.invalidArgument("署名 handle 非法：\(raw)（支持中文、英文字母、数字、-、_，≤24 字符）")
        }
        for ch in s {
            let scalars = ch.unicodeScalars
            guard scalars.count == 1, let scalar = scalars.first else {
                throw TaskStoreError.invalidArgument("署名 handle 非法：\(raw)（支持中文、英文字母、数字、-、_，≤24 字符）")
            }
            let v = scalar.value
            let asciiOK = (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || ch == "-" || ch == "_"
            let cjkOK = (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
            guard asciiOK || cjkOK else {
                throw TaskStoreError.invalidArgument("署名 handle 非法：\(raw)（支持中文、英文字母、数字、-、_，≤24 字符）")
            }
        }
        return "@" + s
    }
}

/// 已入驻西窗的 Agent（agents 表，user_version=3）。
public struct RegisteredAgent: Equatable, Sendable {
    public var handle: String
    public var displayName: String?
    public var runtime: String?
    public var capabilities: String?
    public var status: String
    public var lastSeenAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(handle: String, displayName: String? = nil, runtime: String? = nil,
                capabilities: String? = nil, status: String = "active",
                lastSeenAt: Date? = nil, createdAt: Date, updatedAt: Date) {
        self.handle = handle
        self.displayName = displayName
        self.runtime = runtime
        self.capabilities = capabilities
        self.status = status
        self.lastSeenAt = lastSeenAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum DocketPaths {
    /// 生产数据目录：~/Library/Application Support/Docket
    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Docket", isDirectory: true)
    }

    public static var defaultDatabaseURL: URL {
        applicationSupportDirectory.appendingPathComponent("tasks.db")
    }

    /// 可通过环境变量 DOCKET_DB 覆盖库位置（测试 / 多实例用）。
    public static func resolveDatabaseURL(_ explicit: URL? = nil) -> URL {
        if let explicit { return explicit }
        if let env = ProcessInfo.processInfo.environment["DOCKET_DB"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return defaultDatabaseURL
    }
}

public enum TaskStoreError: Error, LocalizedError {
    case openFailed(String)
    case execFailed(String)
    case prepareFailed(String)
    case bindFailed(String)
    case agentCompletionWithoutProof(String)
    case invalidPriority(String)
    case invalidArgument(String)
    case taskNotFound(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let m): return "无法打开数据库：\(m)"
        case .execFailed(let m): return "SQL 执行失败：\(m)"
        case .prepareFailed(let m): return "SQL 预处理失败：\(m)"
        case .bindFailed(let m): return "参数绑定失败：\(m)"
        case .agentCompletionWithoutProof(let id):
            return "agent 任务 \(id) 缺少真实存在的产出文件，不能标记为完成"
        case .invalidPriority(let p):
            return "优先级非法：\(p)，应为 P0–P3 或 0–3"
        case .invalidArgument(let m):
            return "参数非法：\(m)"
        case .taskNotFound(let id):
            return "任务不存在：\(id)"
        case .conflict(let m):
            return "任务状态/认领冲突：\(m)"
        }
    }
}

/// 任务的唯一读写入口。App 与 dk CLI 都调用这里，不自行拼 SQL 写库。
/// 多进程安全：WAL + busy_timeout；D1 单 App 主进程使用，D3 起 CLI 并发写入。
public final class TaskStore {
    public let dbURL: URL
    private var db: OpaquePointer?
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let idAlphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")

    /// SELECT 列顺序，mapRow 按下标读取；新增列一律追加在末尾。
    private static let columnList = """
        id, title, note, kind, due_at, status, prompt, output_path,
        completed_by, completed_at, retry_count, owner, sort_order,
        created_at, updated_at, priority, defer_count, deferred_from,
        recurrence, recurrence_mode, parent_id, occurrence_key,
        assignee, claimed_by, progress_note, progress_pct, heartbeat_at,
        source, external_ref, idempotency_key,
        input_links, attachments, acceptance,
        native_bound, native_ref, native_bound_by, native_bound_at,
        wake_mode, wake_attempts, last_wake_at,
        memo, waiting_from, waiting_question, waiting_by, waiting_at, waiting_answer,
        lease_expires_at, lease_seconds, review_required,
        depends_on, tags, project, archived_at, waiting_deadline_at, waiting_reminded_at
        """

    public init(dbURL: URL? = nil) throws {
        let url = DocketPaths.resolveDatabaseURL(dbURL)
        self.dbURL = url
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if sqlite3_open(url.path, &db) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw TaskStoreError.openFailed(msg)
        }

        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA busy_timeout=5000;")
        try exec("PRAGMA foreign_keys=ON;")
        try migrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    /// v1.1：维护操作（restore）前关闭当前连接，避免目标库被占用；调用后不应继续使用本实例。
    public func closeConnection() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    // MARK: - Schema

    private func migrate() throws {
        // 新库直接建到最新结构。
        try exec("""
        CREATE TABLE IF NOT EXISTS tasks (
            id              TEXT PRIMARY KEY,
            title           TEXT NOT NULL,
            note            TEXT,
            kind            TEXT NOT NULL DEFAULT 'remind',
            due_at          TEXT,
            status          TEXT NOT NULL DEFAULT 'pending',
            prompt          TEXT,
            output_path     TEXT,
            completed_by    TEXT,
            completed_at    TEXT,
            retry_count     INTEGER NOT NULL DEFAULT 0,
            owner           TEXT NOT NULL DEFAULT 'local',
            sort_order      REAL NOT NULL DEFAULT 0,
            created_at      TEXT NOT NULL,
            updated_at      TEXT NOT NULL,
            priority        INTEGER NOT NULL DEFAULT 3,
            defer_count     INTEGER NOT NULL DEFAULT 0,
            deferred_from   TEXT,
            recurrence      TEXT,
            recurrence_mode TEXT,
            parent_id       TEXT,
            occurrence_key  TEXT,
            assignee        TEXT,
            claimed_by      TEXT,
            progress_note   TEXT,
            progress_pct    INTEGER,
            heartbeat_at    TEXT,
            source          TEXT NOT NULL DEFAULT 'human',
            external_ref    TEXT,
            idempotency_key TEXT,
            input_links     TEXT,
            attachments     TEXT,
            acceptance      TEXT,
            native_bound    INTEGER NOT NULL DEFAULT 0,
            native_ref      TEXT,
            native_bound_by TEXT,
            native_bound_at TEXT,
            wake_mode       TEXT,
            wake_attempts   INTEGER NOT NULL DEFAULT 0,
            last_wake_at    TEXT,
            memo            TEXT,
            waiting_from    TEXT,
            waiting_question TEXT,
            waiting_by      TEXT,
            waiting_at      TEXT,
            waiting_answer  TEXT,
            lease_expires_at TEXT,
            lease_seconds   INTEGER,
            review_required INTEGER NOT NULL DEFAULT 0,
            depends_on      TEXT,
            tags            TEXT,
            project         TEXT,
            archived_at     TEXT,
            waiting_deadline_at TEXT,
            waiting_reminded_at TEXT
        );
        """)

        // 旧库增量加列（SQLite 的 ALTER ADD COLUMN 不支持 IF NOT EXISTS）。
        let existing = try columnNames(table: "tasks")
        func addColumn(_ name: String, _ definition: String) throws {
            if !existing.contains(name) {
                try exec("ALTER TABLE tasks ADD COLUMN \(name) \(definition);")
            }
        }

        try addColumn("priority", "INTEGER NOT NULL DEFAULT 3")
        try addColumn("defer_count", "INTEGER NOT NULL DEFAULT 0")
        try addColumn("deferred_from", "TEXT")
        try addColumn("recurrence", "TEXT")
        try addColumn("recurrence_mode", "TEXT")
        try addColumn("parent_id", "TEXT")
        try addColumn("occurrence_key", "TEXT")
        try addColumn("assignee", "TEXT")
        try addColumn("claimed_by", "TEXT")
        try addColumn("progress_note", "TEXT")
        try addColumn("progress_pct", "INTEGER")
        try addColumn("heartbeat_at", "TEXT")
        try addColumn("source", "TEXT NOT NULL DEFAULT 'human'")
        try addColumn("external_ref", "TEXT")
        try addColumn("idempotency_key", "TEXT")
        try addColumn("input_links", "TEXT")
        try addColumn("attachments", "TEXT")
        try addColumn("acceptance", "TEXT")
        try addColumn("native_bound", "INTEGER NOT NULL DEFAULT 0")
        try addColumn("native_ref", "TEXT")
        try addColumn("native_bound_by", "TEXT")
        try addColumn("native_bound_at", "TEXT")
        try addColumn("wake_mode", "TEXT")
        try addColumn("wake_attempts", "INTEGER NOT NULL DEFAULT 0")
        try addColumn("last_wake_at", "TEXT")
        try addColumn("memo", "TEXT")
        try addColumn("waiting_from", "TEXT")
        try addColumn("waiting_question", "TEXT")
        try addColumn("waiting_by", "TEXT")
        try addColumn("waiting_at", "TEXT")
        try addColumn("waiting_answer", "TEXT")
        try addColumn("lease_expires_at", "TEXT")
        try addColumn("lease_seconds", "INTEGER")
        try addColumn("review_required", "INTEGER NOT NULL DEFAULT 0")
        try addColumn("depends_on", "TEXT")
        try addColumn("tags", "TEXT")
        try addColumn("project", "TEXT")
        try addColumn("archived_at", "TEXT")
        try addColumn("waiting_deadline_at", "TEXT")
        try addColumn("waiting_reminded_at", "TEXT")

        try exec("""
        CREATE TABLE IF NOT EXISTS task_events (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            task_id     TEXT NOT NULL,
            kind        TEXT NOT NULL,
            actor       TEXT,
            text        TEXT,
            created_at  TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_task_events_task ON task_events(task_id, id);
        """)
        // v0.9.3 出站 webhook outbox：事件发生时只入队，由后台进程/App 分发器异步投递。
        try exec("""
        CREATE TABLE IF NOT EXISTS webhook_outbox (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            event           TEXT NOT NULL,
            task_id         TEXT NOT NULL,
            payload         TEXT NOT NULL,
            created_at      TEXT NOT NULL,
            attempts        INTEGER NOT NULL DEFAULT 0,
            next_attempt_at REAL NOT NULL DEFAULT 0,
            delivered_at    TEXT,
            last_error      TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_webhook_outbox_pending ON webhook_outbox(delivered_at, attempts, next_attempt_at);
        """)
        try exec("CREATE INDEX IF NOT EXISTS idx_tasks_status_due ON tasks(status, due_at);")
        try exec("CREATE INDEX IF NOT EXISTS idx_tasks_created ON tasks(created_at);")
        try exec("CREATE INDEX IF NOT EXISTS idx_tasks_status_priority_due ON tasks(status, priority, due_at);")
        try exec("CREATE UNIQUE INDEX IF NOT EXISTS uq_occurrence ON tasks(parent_id, occurrence_key) WHERE occurrence_key IS NOT NULL;")
        try exec("CREATE UNIQUE INDEX IF NOT EXISTS uq_idempotency ON tasks(idempotency_key) WHERE idempotency_key IS NOT NULL;")
        try exec("""
        CREATE TABLE IF NOT EXISTS agents (
            handle          TEXT PRIMARY KEY,
            display_name    TEXT,
            runtime         TEXT,
            capabilities    TEXT,
            status          TEXT NOT NULL DEFAULT 'active',
            last_seen_at    TEXT,
            created_at      TEXT NOT NULL,
            updated_at      TEXT NOT NULL
        );
        """)
        try exec("PRAGMA user_version = 4;")
    }

    private func columnNames(table: String) throws -> Set<String> {
        let stmt = try prepare("PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 1) {
                names.insert(String(cString: cString))
            }
        }
        return names
    }

    /// 当前 schema 版本（PRAGMA user_version），供 doctor 体检使用。
    public var schemaVersion: Int {
        let stmt = try? prepare("PRAGMA user_version;")
        defer { if let stmt { sqlite3_finalize(stmt) } }
        guard let stmt, sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    // MARK: - Read

    /// 全部任务。已完成 / 已跳过沉底；未完成按指定排序：
    /// - .due（默认）：有到期时间的按时间升序（超时自然在前），无时间的按创建时间倒序；
    /// - .priority：P0→P3，同优先级内再按到期时间。
    public func tasks(includeDone: Bool = true, sort: TaskSort = .due, includeArchived: Bool = false) throws -> [DocketTask] {
        let priorityOrder = sort == .priority ? "priority ASC," : ""
        var whereParts: [String] = []
        if !includeDone { whereParts.append("status NOT IN ('done','skipped')") }
        if !includeArchived { whereParts.append("archived_at IS NULL") }
        let whereSQL = whereParts.isEmpty ? "" : "WHERE " + whereParts.joined(separator: " AND ")
        let sql = """
        SELECT \(Self.columnList)
        FROM tasks
        \(whereSQL)
        ORDER BY CASE WHEN status IN ('done','skipped') THEN 1 ELSE 0 END ASC,
                 \(priorityOrder)
                 CASE WHEN due_at IS NULL THEN 1 ELSE 0 END ASC,
                 due_at ASC,
                 created_at DESC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var result: [DocketTask] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(mapRow(stmt))
        }
        return result
    }

    /// 已完成历史：done / skipped 统一按完成时间倒序（缺失 completed_at 的排最后）。
    public func completedTasks() throws -> [DocketTask] {
        let sql = """
        SELECT \(Self.columnList)
        FROM tasks
        WHERE status IN ('done', 'skipped') AND archived_at IS NULL
        ORDER BY CASE WHEN completed_at IS NULL THEN 1 ELSE 0 END ASC,
                 completed_at DESC,
                 updated_at DESC,
                 created_at DESC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var result: [DocketTask] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(mapRow(stmt))
        }
        return result
    }

    public func task(id: String) throws -> DocketTask? {
        let sql = """
        SELECT \(Self.columnList)
        FROM tasks WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return mapRow(stmt)
    }

    /// 按幂等键查已存在任务（自动创建方重试去重）。
    public func task(byIdempotencyKey key: String) throws -> DocketTask? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sql = """
        SELECT \(Self.columnList)
        FROM tasks WHERE idempotency_key = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: trimmed)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return mapRow(stmt)
    }

    // MARK: - Write

    @discardableResult
    public func add(
        title: String,
        note: String? = nil,
        kind: TaskKind = .remind,
        dueAt: Date? = nil,
        prompt: String? = nil,
        owner: String = "local",
        priority: Int = 3,
        assignee: String? = nil,
        source: String = "human",
        externalRef: String? = nil,
        idempotencyKey: String? = nil,
        recurrence: String? = nil,
        recurrenceMode: String? = nil,
        parentId: String? = nil,
        occurrenceKey: String? = nil,
        inputLinks: [String] = [],
        attachments: [String] = [],
        acceptance: String? = nil,
        reviewRequired: Bool = false,
        dependsOn: [String] = [],
        tags: [String] = [],
        project: String? = nil
    ) throws -> DocketTask {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = idempotencyKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = (key?.isEmpty ?? true) ? nil : key
        // 幂等命中：相同 key 直接返回已有任务，不建新行、不覆盖。
        if let normalizedKey, let existing = try task(byIdempotencyKey: normalizedKey) {
            return existing
        }

        let now = Date()
        let id = try generateUniqueID()
        let priority = try normalizedPriority(priority)
        let cleanAssignee = assignee?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDeps = Self.cleanStringList(dependsOn)
        for dep in cleanDeps {
            guard try task(id: dep) != nil else { throw TaskStoreError.invalidArgument("依赖的前置任务不存在：\(dep)") }
        }
        let cleanTags = Self.cleanStringList(tags).map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        let cleanProject = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProject = (cleanProject?.isEmpty ?? true) ? nil : cleanProject

        let task = DocketTask(
            id: id,
            title: trimmed,
            note: Self.normalizedDetail(note),
            kind: kind,
            dueAt: dueAt,
            status: .pending,
            prompt: prompt,
            retryCount: 0,
            owner: owner,
            sortOrder: now.timeIntervalSince1970,
            createdAt: now,
            updatedAt: now,
            priority: priority,
            recurrence: recurrence,
            recurrenceMode: recurrenceMode,
            parentId: parentId,
            occurrenceKey: occurrenceKey,
            assignee: (cleanAssignee?.isEmpty ?? true) ? nil : cleanAssignee,
            source: cleanSource.isEmpty ? "human" : cleanSource,
            externalRef: externalRef?.trimmingCharacters(in: .whitespacesAndNewlines),
            idempotencyKey: normalizedKey,
            inputLinks: Self.cleanStringList(inputLinks),
            attachments: Self.cleanStringList(attachments),
            acceptance: Self.normalizedDetail(acceptance),
            reviewRequired: reviewRequired,
            dependsOn: cleanDeps,
            tags: cleanTags,
            project: normalizedProject
        )

        let sql = """
        INSERT INTO tasks (id, title, note, kind, due_at, status, prompt,
                           output_path, completed_by, completed_at, retry_count,
                           owner, sort_order, created_at, updated_at, priority,
                           assignee, source, external_ref, idempotency_key,
                           recurrence, recurrence_mode, parent_id, occurrence_key,
                           input_links, attachments, acceptance, review_required,
                           depends_on, tags, project)
        VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        bind(stmt, index: 1, string: task.id)
        bind(stmt, index: 2, string: task.title)
        bind(stmt, index: 3, string: task.note)
        bind(stmt, index: 4, string: task.kind.rawValue)
        bind(stmt, index: 5, date: task.dueAt)
        bind(stmt, index: 6, string: task.status.rawValue)
        bind(stmt, index: 7, string: task.prompt)
        bind(stmt, index: 8, int: task.retryCount)
        bind(stmt, index: 9, string: task.owner)
        bind(stmt, index: 10, double: task.sortOrder)
        bind(stmt, index: 11, date: task.createdAt)
        bind(stmt, index: 12, date: task.updatedAt)
        bind(stmt, index: 13, int: task.priority)
        bind(stmt, index: 14, string: task.assignee)
        bind(stmt, index: 15, string: task.source)
        bind(stmt, index: 16, string: task.externalRef)
        bind(stmt, index: 17, string: task.idempotencyKey)
        bind(stmt, index: 18, string: task.recurrence)
        bind(stmt, index: 19, string: task.recurrenceMode)
        bind(stmt, index: 20, string: task.parentId)
        bind(stmt, index: 21, string: task.occurrenceKey)
        bind(stmt, index: 22, string: Self.encodeStringList(task.inputLinks))
        bind(stmt, index: 23, string: Self.encodeStringList(task.attachments))
        bind(stmt, index: 24, string: task.acceptance)
        bind(stmt, index: 25, int: task.reviewRequired ? 1 : 0)
        bind(stmt, index: 26, string: Self.encodeStringList(task.dependsOn))
        bind(stmt, index: 27, string: Self.encodeStringList(task.tags))
        bind(stmt, index: 28, string: task.project)

        do {
            try stepDone(stmt)
        } catch {
            // 并发幂等写入撞唯一索引时，回读已存在任务作为幂等命中。
            if let normalizedKey, let existing = try self.task(byIdempotencyKey: normalizedKey) {
                return existing
            }
            throw error
        }
        // v1.0.3：生命周期事件（时间线数据源）。
        _ = try? appendEvent(taskId: task.id, kind: "created", actor: task.source, text: "建单：\(task.title)")
        enqueueWebhook(event: WebhookEvent.created, taskId: task.id)
        return task
    }

    // MARK: - v0.9 到点必达：原生定时绑定与兜底唤醒

    /// 回写「客户端原生定时已绑定」：ref 必填（cron id / automation id）。
    @discardableResult
    public func nativeBind(id: String, ref: String, by agent: String? = nil) throws -> DocketTask {
        guard let _ = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        let refText = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refText.isEmpty else { throw TaskStoreError.invalidArgument("native-bind 需要 --ref <原生定时 id>") }
        let now = Date()
        let byText = agent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql = """
        UPDATE tasks
        SET native_bound = 1, native_ref = ?, native_bound_by = ?, native_bound_at = ?, updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: refText)
        bind(stmt, index: 2, string: (byText?.isEmpty ?? true) ? nil : byText)
        bind(stmt, index: 3, date: now)
        bind(stmt, index: 4, date: now)
        bind(stmt, index: 5, string: id)
        try stepDone(stmt)
        _ = try? appendEvent(taskId: id, kind: "native_bind", actor: (byText?.isEmpty ?? true) ? "system" : byText, text: "绑定原生定时：\(refText)")
        return try task(id: id)!
    }

    @discardableResult
    public func nativeUnbind(id: String) throws -> DocketTask {
        guard let _ = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        let now = Date()
        let sql = """
        UPDATE tasks
        SET native_bound = 0, native_ref = NULL, native_bound_by = NULL, native_bound_at = NULL, updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, string: id)
        try stepDone(stmt)
        _ = try? appendEvent(taskId: id, kind: "native_unbind", actor: "system", text: "解除原生定时绑定")
        return try task(id: id)!
    }

    /// 设置该任务的唤醒方式（auto / pull / notify / native）。传 nil 清空按 assignee 能力推导。
    @discardableResult
    public func setWakeMode(id: String, mode: String?) throws -> DocketTask {
        guard let _ = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        let normalized = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let normalized, !normalized.isEmpty, !["auto", "pull", "notify", "native"].contains(normalized) {
            throw TaskStoreError.invalidArgument("wake-mode 只能是 auto / pull / notify / native")
        }
        let now = Date()
        let sql = "UPDATE tasks SET wake_mode = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: (normalized?.isEmpty ?? true) ? nil : normalized)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    /// 记一次兜底唤醒尝试（只对仍 pending/due 的任务生效；已 running/done 不动）。
    @discardableResult
    public func recordWakeAttempt(id: String, at now: Date = Date()) throws -> DocketTask? {
        let sql = """
        UPDATE tasks
        SET wake_attempts = wake_attempts + 1, last_wake_at = ?, updated_at = ?
        WHERE id = ? AND status IN ('pending', 'due') AND kind = 'agent';
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        guard sqlite3_changes(db) > 0 else { return nil }
        _ = try? appendEvent(taskId: id, kind: "wake", actor: "system", text: "到点兜底唤醒")
        return try task(id: id)
    }

    /// v1.0.2：记一次唤醒模板尝试（只对仍 pending/due 的 agent 任务生效；已认领/待验收/完成不动）。
    @discardableResult
    public func recordWakeCmdAttempt(id: String, at now: Date = Date()) throws -> DocketTask? {
        let sql = """
        UPDATE tasks
        SET wake_mode = 'wake_cmd', wake_attempts = wake_attempts + 1,
            last_wake_at = ?, updated_at = ?
        WHERE id = ? AND status IN ('pending', 'due') AND kind = 'agent';
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        guard sqlite3_changes(db) > 0 else { return nil }
        return try task(id: id)
    }

    /// 人工勾选 / 取消勾选。
    public func setDone(_ id: String, done: Bool, by: String = "manual", recordEvent: Bool = true) throws {
        let now = Date()
        let existing = try task(id: id)
        if done {
            let sql = """
            UPDATE tasks
            SET status = 'done', completed_by = ?, completed_at = ?,
                lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: by)
            bind(stmt, index: 2, date: now)
            bind(stmt, index: 3, date: now)
            bind(stmt, index: 4, string: id)
            try stepDone(stmt)
            if let existing, existing.status != .done, existing.status != .skipped {
                try spawnNextOccurrence(from: existing, completedAt: now)
            }
            if existing?.status != .done, existing?.status != .skipped {
                enqueueWebhook(event: WebhookEvent.completed, taskId: id)
            }
            if recordEvent {
                _ = try? appendEvent(taskId: id, kind: "done", actor: by == "manual" ? "human" : by, text: "完成")
            }
        } else {
            let sql = """
            UPDATE tasks
            SET status = 'pending', completed_by = NULL, completed_at = NULL,
                lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, date: now)
            bind(stmt, index: 2, string: id)
            try stepDone(stmt)
            if recordEvent {
                _ = try? appendEvent(taskId: id, kind: "reopen", actor: by == "manual" ? "human" : by, text: "重新打开")
            }
        }
    }

    /// 重新打开已完成（含 skipped）任务：回到 pending，清空完成/认领/凭证字段。
    /// 磁盘上的旧凭证文件保留不删；任务位置由当前排序规则决定。
    @discardableResult
    public func reopen(id: String) throws -> DocketTask {
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .done || existing.status == .skipped else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有已完成任务可重新打开")
        }
        let now = Date()
        let sql = """
        UPDATE tasks
        SET status = 'pending', completed_by = NULL, completed_at = NULL,
            claimed_by = NULL, output_path = NULL,
            progress_note = NULL, progress_pct = NULL, heartbeat_at = NULL,
            lease_expires_at = NULL, lease_seconds = NULL,
            updated_at = ?
        WHERE id = ? AND status IN ('done', 'skipped');
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态已变化，重新打开未写入")
        }
        _ = try? appendEvent(taskId: id, kind: "reopen", actor: "human", text: "重新打开")
        return try task(id: id)!
    }

    /// 设置优先级（0=P0 … 3=P3）。
    public func setPriority(_ id: String, priority: Int) throws {
        let p = try normalizedPriority(priority)
        let now = Date()
        let sql = "UPDATE tasks SET priority = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, int: p)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 { throw TaskStoreError.taskNotFound(id) }
    }

    // MARK: - 详细描述 / 循环（v0.7）

    /// 详细描述（复用 tasks.note）最大长度：按 Character 计数，超出截断不报错。
    public static let detailMaxLength = 2000

    /// 归一化详细描述：去首尾空白、空串归 nil、超长截断到 `detailMaxLength`。
    static func cleanStringList(_ raw: [String]) -> [String] {
        var out: [String] = []
        for item in raw {
            let t = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !out.contains(t) { out.append(t) }
        }
        return out
    }

    static func encodeStringList(_ items: [String]) -> String? {
        let clean = cleanStringList(items)
        guard !clean.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: clean, options: []),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    static func decodeStringList(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return cleanStringList(arr)
    }

    public static func normalizedDetail(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count > detailMaxLength { clean = String(clean.prefix(detailMaxLength)) }
        return clean.isEmpty ? nil : clean
    }

    /// 写入/清空任务详细描述（空串 = 删除描述）。
    public func setNote(id: String, note: String?) throws {
        let now = Date()
        let sql = "UPDATE tasks SET note = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: Self.normalizedDetail(note))
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 { throw TaskStoreError.taskNotFound(id) }
    }

    // MARK: - v0.9.2 任务事件（task_events）

    /// 追加一条任务事件；空文本归 nil。内部不更新 tasks.updated_at（避免干扰运行态失联判断）。
    @discardableResult
    public func appendEvent(taskId: String, kind: String, actor: String? = nil, text: String? = nil) throws -> TaskEvent {
        let cleanKind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKind.isEmpty else { throw TaskStoreError.invalidArgument("事件 kind 不能为空") }
        let cleanActor = actor?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let sql = "INSERT INTO task_events (task_id, kind, actor, text, created_at) VALUES (?, ?, ?, ?, ?);"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: taskId)
        bind(stmt, index: 2, string: cleanKind)
        bind(stmt, index: 3, string: (cleanActor?.isEmpty ?? true) ? nil : cleanActor)
        bind(stmt, index: 4, string: (cleanText?.isEmpty ?? true) ? nil : cleanText)
        bind(stmt, index: 5, date: now)
        try stepDone(stmt)
        let id = sqlite3_last_insert_rowid(db)
        return TaskEvent(id: id, taskId: taskId, kind: cleanKind,
                         actor: (cleanActor?.isEmpty ?? true) ? nil : cleanActor,
                         text: (cleanText?.isEmpty ?? true) ? nil : cleanText,
                         createdAt: now)
    }

    /// 某任务的全部事件（按时间/自增升序）。
    public func events(taskId: String) throws -> [TaskEvent] {
        let sql = "SELECT id, task_id, kind, actor, text, created_at FROM task_events WHERE task_id = ? ORDER BY id ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: taskId)
        var out: [TaskEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(TaskEvent(
                id: sqlite3_column_int64(stmt, 0),
                taskId: columnString(stmt, index: 1) ?? "",
                kind: columnString(stmt, index: 2) ?? "",
                actor: columnString(stmt, index: 3),
                text: columnString(stmt, index: 4),
                createdAt: columnDate(stmt, index: 5) ?? Date()
            ))
        }
        return out
    }

    /// 最近一条事件（卡片气泡用）。
    public func latestEvent(taskId: String) throws -> TaskEvent? {
        let sql = "SELECT id, task_id, kind, actor, text, created_at FROM task_events WHERE task_id = ? ORDER BY id DESC LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: taskId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return TaskEvent(
            id: sqlite3_column_int64(stmt, 0),
            taskId: columnString(stmt, index: 1) ?? "",
            kind: columnString(stmt, index: 2) ?? "",
            actor: columnString(stmt, index: 3),
            text: columnString(stmt, index: 4),
            createdAt: columnDate(stmt, index: 5) ?? Date()
        )
    }

    // MARK: - v0.9.3 出站 webhook outbox

    /// 入队一条 webhook 事件；不发起网络请求、不阻塞任务操作，失败静默（由分发器日志观测）。
    private func enqueueWebhook(event: String, taskId: String) {
        // 未配置任何 webhook 目标时不落 outbox，避免长期积累未投递行误导体检。
        guard WebhookDispatcher.hasConfig() else { return }
        guard let t = try? task(id: taskId) else { return }
        var payload: [String: Any] = [
            "event": event,
            "task_id": t.id,
            "title": t.title,
            "kind": t.kind.rawValue,
            "status": t.status.rawValue,
            "timestamp": isoString(Date()),
        ]
        if let v = t.assignee { payload["assignee"] = v }
        if let v = t.claimedBy { payload["claimed_by"] = v }
        if let v = t.outputPath { payload["output_path"] = v }
        if let v = t.waitingQuestion { payload["waiting_question"] = v }
        if let v = t.waitingBy { payload["waiting_by"] = v }
        if let v = t.completedBy { payload["completed_by"] = v }
        if let due = t.dueAt { payload["due_at"] = isoString(due) }
        // 注意：不带 memo（仅本机人工备忘，绝不外发）。
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        let nowTs = Date().timeIntervalSince1970
        let sql = "INSERT INTO webhook_outbox (event, task_id, payload, created_at, attempts, next_attempt_at) VALUES (?, ?, ?, ?, 0, ?);"
        guard let stmt = try? prepare(sql) else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: event)
        bind(stmt, index: 2, string: t.id)
        bind(stmt, index: 3, string: json)
        bind(stmt, index: 4, date: Date())
        sqlite3_bind_double(stmt, 5, nowTs)
        _ = sqlite3_step(stmt)
    }

    private func isoString(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        return f.string(from: date)
    }

    /// 到期待投递的 outbox 行（attempts < maxAttempts 且到达 next_attempt_at）。
    public func dueWebhooks(now: Date = Date(), maxAttempts: Int = 3) throws -> [WebhookOutboxRow] {
        let sql = "SELECT id, event, task_id, payload, attempts, next_attempt_at FROM webhook_outbox WHERE delivered_at IS NULL AND attempts < ? AND next_attempt_at <= ? ORDER BY id ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(maxAttempts))
        sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
        var out: [WebhookOutboxRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(WebhookOutboxRow(
                id: sqlite3_column_int64(stmt, 0),
                event: columnString(stmt, index: 1) ?? "",
                taskId: columnString(stmt, index: 2) ?? "",
                payload: columnString(stmt, index: 3) ?? "{}",
                attempts: Int(sqlite3_column_int(stmt, 4)),
                nextAttemptAt: sqlite3_column_double(stmt, 5)
            ))
        }
        return out
    }

    public func markWebhookDelivered(id: Int64, attempts: Int) throws {
        let sql = "UPDATE webhook_outbox SET attempts = ?, delivered_at = ?, last_error = NULL WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(attempts))
        bind(stmt, index: 2, date: Date())
        sqlite3_bind_int64(stmt, 3, id)
        try stepDone(stmt)
    }

    public func markWebhookRetry(id: Int64, attempts: Int, nextAttemptAt: Double, error: String) throws {
        let sql = "UPDATE webhook_outbox SET attempts = ?, next_attempt_at = ?, last_error = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(attempts))
        sqlite3_bind_double(stmt, 2, nextAttemptAt)
        bind(stmt, index: 3, string: error)
        sqlite3_bind_int64(stmt, 4, id)
        try stepDone(stmt)
    }

    public func markWebhookExhausted(id: Int64, attempts: Int, error: String) throws {
        let sql = "UPDATE webhook_outbox SET attempts = ?, last_error = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(attempts))
        bind(stmt, index: 2, string: error)
        sqlite3_bind_int64(stmt, 3, id)
        try stepDone(stmt)
    }

    /// 卡片回一句：写入 kind=comment 事件；不改变任务状态。
    @discardableResult
    public func comment(taskId: String, actor: String = "human", text: String) throws -> TaskEvent {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TaskStoreError.invalidArgument("回一句需要非空内容") }
        guard let _ = try task(id: taskId) else { throw TaskStoreError.taskNotFound(taskId) }
        return try appendEvent(taskId: taskId, kind: "comment", actor: actor, text: clean)
    }

    /// 验收通过：置为 done（manual），备注写 accept 事件。
    @discardableResult
    public func accept(id: String, note: String? = nil, by: String = "human") throws -> DocketTask {
        guard let _ = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        try setDone(id, done: true, by: "manual", recordEvent: false)
        let clean = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try appendEvent(taskId: id, kind: "accept", actor: by, text: clean.isEmpty ? "验收通过" : clean)
        return try task(id: id)!
    }

    /// 验收退回：done/skipped → pending；running → failed 回 due（沿用 task_reject 语义）；原因写 reject 事件。
    @discardableResult
    public func reject(id: String, reason: String, by: String = "human") throws -> DocketTask {
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReason.isEmpty else { throw TaskStoreError.invalidArgument("reject 需要 --reason <退回原因>") }
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        switch existing.status {
        case .pendingReview:
            // v1.0.1：待验收被退回 → 回 due 重办，清空认领/租约与上次提交的完结标记。
            let now = Date()
            let sql = """
            UPDATE tasks
            SET status = 'due', claimed_by = NULL, heartbeat_at = NULL,
                progress_note = ?, progress_pct = NULL,
                completed_by = NULL, completed_at = NULL,
                lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ? AND status = 'pending_review';
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: cleanReason)
            bind(stmt, index: 2, date: now)
            bind(stmt, index: 3, string: id)
            try stepDone(stmt)
            if sqlite3_changes(db) == 0 {
                throw TaskStoreError.conflict("任务状态已变化，退回未写入")
            }
        case .done, .skipped:
            _ = try reopen(id: id)
        case .running:
            _ = try fail(id: id, agent: nil, reason: cleanReason, retry: true)
        default:
            throw TaskStoreError.conflict("只有 running / 待验收 / 已完成任务可退回（当前：\(existing.status.rawValue)）")
        }
        try appendEvent(taskId: id, kind: "reject", actor: by, text: cleanReason)
        return try task(id: id)!
    }

    /// v1.0.1：打开/关闭单个任务的人侧验收关（只影响后续 agent 提交）。
    @discardableResult
    public func setReviewRequired(id: String, reviewRequired: Bool) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let now = Date()
        let sql = "UPDATE tasks SET review_required = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, reviewRequired ? 1 : 0)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    /// v0.9.1：写入/清空「我的补充」。只存本机 App，不进入 taskJSON / MCP / 唤醒载荷 / 原生同步语。
    public func setMemo(id: String, memo: String?) throws {
        let now = Date()
        let sql = "UPDATE tasks SET memo = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: Self.normalizedDetail(memo))
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 { throw TaskStoreError.taskNotFound(id) }
    }

    // MARK: - v0.9.1 等人回答（waiting_human）

    /// Agent 做到一半卡在需要人拍板：running → waiting_human，记录原状态与问题。
    @discardableResult
    public func ask(id: String, agent: String? = nil, question: String, deadline: Date? = nil) throws -> DocketTask {
        let cleanQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuestion.isEmpty else { throw TaskStoreError.invalidArgument("ask 需要 --question <要人拍板的问题>") }
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .running else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 running 的 agent 任务可发起等人回答（先 dk claim）")
        }
        let cleanAgent = agent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let actor = (cleanAgent?.isEmpty ?? true) ? (existing.claimedBy ?? "") : cleanAgent!
        if let owner = existing.claimedBy, !owner.isEmpty, actor != owner {
            throw TaskStoreError.conflict("任务由 \(owner) 认领，不能由 \(actor.isEmpty ? "未提供 --agent" : actor) 发起等人回答")
        }
        let asker = actor.isEmpty ? (existing.claimedBy ?? existing.assignee ?? "@agent") : actor
        let now = Date()
        let sql = """
        UPDATE tasks
        SET waiting_from = 'running', status = 'waiting_human',
            waiting_question = ?, waiting_by = ?, waiting_at = ?, waiting_answer = NULL,
            waiting_deadline_at = ?, waiting_reminded_at = NULL,
            updated_at = ?
        WHERE id = ? AND status = 'running' AND claimed_by IS ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: cleanQuestion)
        bind(stmt, index: 2, string: asker)
        bind(stmt, index: 3, date: now)
        bind(stmt, index: 4, date: deadline)
        bind(stmt, index: 5, date: now)
        bind(stmt, index: 6, string: id)
        bind(stmt, index: 7, string: existing.claimedBy)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态或认领者已变化，等人回答未写入")
        }
        try appendEvent(taskId: id, kind: "ask", actor: asker, text: cleanQuestion)
        enqueueWebhook(event: WebhookEvent.waitingHuman, taskId: id)
        return try task(id: id)!
    }

    /// 人回答后：waiting_human → 记录的原状态（默认 running），答复落 waiting_answer 供 Agent 拉取。
    @discardableResult
    public func answer(id: String, text: String, by: String? = nil) throws -> DocketTask {
        let cleanAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAnswer.isEmpty else { throw TaskStoreError.invalidArgument("answer 需要 --text <答复内容>") }
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .waitingHuman else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 waiting_human 可回答")
        }
        _ = by // 预留回答人记录；本版仅回复内容与状态回写
        let restoreRaw = existing.waitingFrom ?? TaskStatus.running.rawValue
        let restore = TaskStatus(rawValue: restoreRaw) ?? .running
        let now = Date()
        let sql: String
        let renewedExpires = now.addingTimeInterval(Double(existing.leaseSeconds ?? 1800))
        if restore == .running {
            sql = """
            UPDATE tasks
            SET status = 'running', waiting_answer = ?, heartbeat_at = ?,
                lease_expires_at = CASE WHEN lease_seconds IS NOT NULL THEN ? ELSE lease_expires_at END,
                waiting_deadline_at = NULL, waiting_reminded_at = NULL,
                updated_at = ?
            WHERE id = ? AND status = 'waiting_human';
            """
        } else {
            sql = """
            UPDATE tasks
            SET status = ?, waiting_answer = ?,
                waiting_deadline_at = NULL, waiting_reminded_at = NULL, updated_at = ?
            WHERE id = ? AND status = 'waiting_human';
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if restore == .running {
            bind(stmt, index: 1, string: cleanAnswer)
            bind(stmt, index: 2, date: now)
            bind(stmt, index: 3, date: renewedExpires)
            bind(stmt, index: 4, date: now)
            bind(stmt, index: 5, string: id)
        } else {
            bind(stmt, index: 1, string: restore.rawValue)
            bind(stmt, index: 2, string: cleanAnswer)
            bind(stmt, index: 3, date: now)
            bind(stmt, index: 4, string: id)
        }
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态已变化，回答未写入")
        }
        try appendEvent(taskId: id, kind: "answer", actor: (by?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? "human" : by, text: cleanAnswer)
        return try task(id: id)!
    }

    /// 设置/取消循环（传 nil 或空串 = 不循环）。只改规则列，不动到期时间与状态。
    public func setRecurrence(id: String, recurrence: String?, mode: String? = "due") throws {
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        let cleanRaw = recurrence?.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw: String? = (cleanRaw?.isEmpty ?? true) ? nil : cleanRaw
        if let raw {
            guard let data = raw.data(using: .utf8),
                  (try? JSONDecoder().decode(NaturalRecurrence.self, from: data)) != nil else {
                throw TaskStoreError.invalidArgument("循环规则不是合法的 recurrence JSON")
            }
            if existing.dueAt == nil {
                throw TaskStoreError.invalidArgument("设置循环前需要先有到期时间")
            }
        }
        let now = Date()
        let sql = "UPDATE tasks SET recurrence = ?, recurrence_mode = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: raw)
        bind(stmt, index: 2, string: raw == nil ? nil : (mode ?? "due"))
        bind(stmt, index: 3, date: now)
        bind(stmt, index: 4, string: id)
        try stepDone(stmt)
    }

    /// 直接改到期时间（具体时刻）；传 nil 表示清空到期时间。只改 due_at，不改状态。
    @discardableResult
    public func setDueAt(id: String, dueAt: Date?) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let sql = "UPDATE tasks SET due_at = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: dueAt)
        bind(stmt, index: 2, date: Date())
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    /// 顺延：以“旧到期时间与当前时间中较晚者”为基准加增量，
    /// 已超时任务不会在过去的时间上继续累加。记录顺延次数与原到期时间。
    @discardableResult
    public func deferTask(_ id: String, by interval: TimeInterval) throws -> Date {
        guard let task = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        let now = Date()
        let base = max(task.dueAt ?? now, now)
        let newDue = base.addingTimeInterval(interval)

        let sql = """
        UPDATE tasks
        SET due_at = ?, defer_count = defer_count + 1, deferred_from = ?, updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: newDue)
        bind(stmt, index: 2, date: task.dueAt)
        bind(stmt, index: 3, date: now)
        bind(stmt, index: 4, string: id)
        try stepDone(stmt)
        return newDue
    }

    /// 原子认领：只有 pending / due 可进入 running；并发只有一人成功，失败方抛 conflict。
    @discardableResult
    public func claim(id: String, by agent: String, leaseSeconds: Int? = 1800) throws -> DocketTask {
        let name = agent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TaskStoreError.invalidArgument("claim 需要 --agent <名称>") }
        if let leaseSeconds, leaseSeconds < 1 {
            throw TaskStoreError.invalidArgument("--lease 必须大于 0（秒/分/时，或 off 关闭租约）")
        }
        if let existing = try task(id: id), existing.status == .pending || existing.status == .due {
            let blocked = try unmetDependencies(for: existing)
            if !blocked.isEmpty {
                let names = blocked.map { "[\($0.id)] \($0.title)" }.joined(separator: "、")
                throw TaskStoreError.conflict("前置任务未完成，暂不能认领：\(names)")
            }
        }
        let now = Date()
        let expires = leaseSeconds.map { now.addingTimeInterval(Double($0)) }
        let sql = """
        UPDATE tasks
        SET status = 'running', claimed_by = ?, heartbeat_at = ?,
            progress_note = NULL, progress_pct = NULL,
            lease_expires_at = ?, lease_seconds = ?, updated_at = ?
        WHERE id = ? AND status IN ('pending', 'due');
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: name)
        bind(stmt, index: 2, date: now)
        if let expires { bind(stmt, index: 3, date: expires) } else { sqlite3_bind_null(stmt, 3) }
        if let leaseSeconds { bind(stmt, index: 4, int: leaseSeconds) } else { sqlite3_bind_null(stmt, 4) }
        bind(stmt, index: 5, date: now)
        bind(stmt, index: 6, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            guard let current = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
            if current.status == .running {
                var msg = "任务已由 \(current.claimedBy ?? "他人") 认领"
                if let exp = current.leaseExpiresAt, exp <= now {
                    msg += "（租约已过期，等待回池或运行 dk reclaim）"
                }
                throw TaskStoreError.conflict(msg)
            }
            throw TaskStoreError.conflict("当前状态为 \(current.status.rawValue)，不能认领")
        }
        _ = try? appendEvent(taskId: id, kind: "claim", actor: name, text: "认领任务")
        enqueueWebhook(event: WebhookEvent.claimed, taskId: id)
        return try task(id: id)!
    }

    /// v1.0.0：续租——只允许 running 且来自当前认领者；刷新 heartbeat 与 lease_expires_at。
    @discardableResult
    public func renew(id: String, agent: String? = nil, leaseSeconds: Int? = nil) throws -> DocketTask {
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .running else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 running 可续租")
        }
        if let actor = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !actor.isEmpty,
           existing.claimedBy != actor {
            throw TaskStoreError.conflict("任务由 \(existing.claimedBy ?? "他人") 认领，不能由 \(actor) 续租")
        }
        let secs = leaseSeconds ?? existing.leaseSeconds ?? 1800
        guard secs > 0 else { throw TaskStoreError.invalidArgument("--lease 必须大于 0") }
        let now = Date()
        let expires = now.addingTimeInterval(Double(secs))
        let sql = """
        UPDATE tasks
        SET heartbeat_at = ?, lease_expires_at = ?, lease_seconds = ?, updated_at = ?
        WHERE id = ? AND status = 'running' AND claimed_by IS ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, date: expires)
        bind(stmt, index: 3, int: secs)
        bind(stmt, index: 4, date: now)
        bind(stmt, index: 5, string: id)
        bind(stmt, index: 6, string: existing.claimedBy)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态或认领者已变化，续租未写入")
        }
        return try task(id: id)!
    }

    /// v1.0.0：回收租约过期的 running 任务回 due；写 lease_expired 事件，等待重新认领。
    @discardableResult
    public func reclaimExpiredLeases(now: Date = Date()) throws -> [DocketTask] {
        let running = try tasks(includeDone: false, sort: .due).filter { t in
            guard t.status == .running, let exp = t.leaseExpiresAt else { return false }
            return exp <= now
        }
        guard !running.isEmpty else { return [] }
        var reclaimed: [DocketTask] = []
        for t in running {
            let who = t.claimedBy ?? "未知"
            let note = "租约到期回池（原认领 \(who)）"
            let sql = """
            UPDATE tasks
            SET status = 'due', claimed_by = NULL, heartbeat_at = NULL,
                progress_note = ?, progress_pct = NULL,
                lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ? AND status = 'running' AND claimed_by IS ?
              AND lease_expires_at IS NOT NULL AND lease_expires_at <= ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: note)
            bind(stmt, index: 2, date: now)
            bind(stmt, index: 3, string: t.id)
            bind(stmt, index: 4, string: t.claimedBy)
            bind(stmt, index: 5, date: now)
            try stepDone(stmt)
            guard sqlite3_changes(db) > 0 else { continue }
            _ = try appendEvent(taskId: t.id, kind: "lease_expired", actor: "system", text: note)
            enqueueWebhook(event: WebhookEvent.leaseExpired, taskId: t.id)
            if let updated = try task(id: t.id) { reclaimed.append(updated) }
        }
        return reclaimed
    }

    /// 报进度：只允许 running 且来自当前 claimed_by（未显式传 agent 时按当前认领者处理）。
    @discardableResult
    public func progress(
        id: String,
        agent: String? = nil,
        note: String? = nil,
        pct: Int? = nil
    ) throws -> DocketTask {
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(cleanNote?.isEmpty ?? true) || pct != nil else {
            throw TaskStoreError.invalidArgument("progress 至少提供 --note 或 --pct")
        }
        if let pct, !(0...100).contains(pct) {
            throw TaskStoreError.invalidArgument("--pct 必须在 0–100")
        }
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .running else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 running 可报进度")
        }
        if let actor = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !actor.isEmpty,
           existing.claimedBy != actor {
            throw TaskStoreError.conflict("任务由 \(existing.claimedBy ?? "他人") 认领，不能由 \(actor) 报进度")
        }
        let now = Date()
        // v1.0.0：报进度同时续租（仅对已开启租约的 running 任务）。
        let renewedExpires = now.addingTimeInterval(Double(existing.leaseSeconds ?? 1800))
        let sql = """
        UPDATE tasks
        SET heartbeat_at = ?, progress_note = COALESCE(?, progress_note),
            progress_pct = COALESCE(?, progress_pct),
            lease_expires_at = CASE WHEN lease_seconds IS NOT NULL THEN ? ELSE lease_expires_at END,
            updated_at = ?
        WHERE id = ? AND status = 'running' AND claimed_by IS ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, string: (cleanNote?.isEmpty ?? true) ? nil : cleanNote)
        if let pct { bind(stmt, index: 3, int: pct) } else { sqlite3_bind_null(stmt, 3) }
        bind(stmt, index: 4, date: renewedExpires)
        bind(stmt, index: 5, date: now)
        bind(stmt, index: 6, string: id)
        bind(stmt, index: 7, string: existing.claimedBy)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态或认领者已变化，进度未写入")
        }
        var parts: [String] = []
        if let pct { parts.append("自报 \(pct)%") }
        if let cleanNote, !cleanNote.isEmpty { parts.append(cleanNote) }
        _ = try? appendEvent(taskId: id, kind: "progress", actor: existing.claimedBy ?? "agent", text: parts.joined(separator: "："))
        return try task(id: id)!
    }

    /// 标失败：running → failed；带 --retry 时直接回 due 并清旧认领。
    @discardableResult
    public func fail(
        id: String,
        agent: String? = nil,
        reason: String,
        retry: Bool = false
    ) throws -> DocketTask {
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReason.isEmpty else { throw TaskStoreError.invalidArgument("fail 需要 --reason <原因>") }
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .running else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 running 可标失败")
        }
        if let actor = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !actor.isEmpty,
           existing.claimedBy != actor {
            throw TaskStoreError.conflict("任务由 \(existing.claimedBy ?? "他人") 认领，不能由 \(actor) 标失败")
        }
        let now = Date()
        let sql: String
        if retry {
            sql = """
            UPDATE tasks
            SET status = 'due', claimed_by = NULL, heartbeat_at = NULL,
                progress_note = ?, progress_pct = NULL,
                lease_expires_at = NULL, lease_seconds = NULL,
                retry_count = retry_count + 1, updated_at = ?
            WHERE id = ? AND status = 'running' AND claimed_by IS ?;
            """
        } else {
            sql = """
            UPDATE tasks
            SET status = 'failed', progress_note = ?,
                lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ? AND status = 'running' AND claimed_by IS ?;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: cleanReason)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        bind(stmt, index: 4, string: existing.claimedBy)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw TaskStoreError.conflict("任务状态或认领者已变化，失败状态未写入")
        }
        if !retry {
            enqueueWebhook(event: WebhookEvent.failed, taskId: id)
        }
        _ = try? appendEvent(taskId: id, kind: "failed", actor: existing.claimedBy ?? "agent", text: retry ? "失败待重试：\(cleanReason)" : "失败：\(cleanReason)")
        return try task(id: id)!
    }

    /// 重试：failed → due，清旧认领，等待重新 claim；不自动执行。
    @discardableResult
    public func retry(id: String) throws -> DocketTask {
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        guard existing.status == .failed else {
            throw TaskStoreError.conflict("当前状态为 \(existing.status.rawValue)，只有 failed 可重试")
        }
        let now = Date()
        let sql = """
        UPDATE tasks
        SET status = 'due', claimed_by = NULL, heartbeat_at = NULL,
            progress_note = NULL, progress_pct = NULL,
            lease_expires_at = NULL, lease_seconds = NULL,
            retry_count = retry_count + 1, updated_at = ?
        WHERE id = ? AND status = 'failed';
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 { throw TaskStoreError.conflict("任务状态已变化，重试未写入") }
        _ = try? appendEvent(taskId: id, kind: "retry", actor: "human", text: "重新排队重试")
        return try task(id: id)!
    }

    /// 指派：只写 assignee，不等于认领；终态不可改派。
    @discardableResult
    public func assign(id: String, to assignee: String) throws -> DocketTask {
        let target = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw TaskStoreError.invalidArgument("assign 需要 --to <agent>") }
        let now = Date()
        let sql = """
        UPDATE tasks SET assignee = ?, updated_at = ?
        WHERE id = ? AND status NOT IN ('done', 'skipped');
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: target)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            guard let current = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
            throw TaskStoreError.conflict("当前状态为 \(current.status.rawValue)，不能改派")
        }
        return try task(id: id)!
    }

    /// agent 完结：硬规则——必须提供真实存在的产出文件路径，否则拒绝置为 done。
    /// 供 D4 的 pull 执行通道调用；人工勾选不走这里。
    /// - Returns: true 表示本次从非终态置为 done；false 表示任务已是 done/skipped，未重复改写。
    /// - Throws: 任务不存在，或 proof 文件缺失 / 是目录。
    @discardableResult
    public func completeByAgent(id: String, outputPath: String, agent: String? = nil) throws -> Bool {
        guard let existing = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        if existing.status == .done || existing.status == .skipped || existing.status == .pendingReview {
            return false
        }
        // 已认领的任务只允许当前 claimed_by 完结；未认领的旧任务保留兼容（cron 直接完结）。
        if let current = existing.claimedBy?.trimmingCharacters(in: .whitespacesAndNewlines), !current.isEmpty {
            let actor = agent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard actor == current else {
                throw TaskStoreError.conflict("任务由 \(current) 认领，不能由 \(actor.isEmpty ? "未提供 --agent" : actor) 完结")
            }
        }

        var expanded = (outputPath as NSString).expandingTildeInPath
        // 兼容回廊标准 proof 指针「文件:行」或「文件:行:列」：剥掉末尾行/列号再校验文件。
        if let lineRange = expanded.range(of: #":\d+(:\d+)?$"#, options: .regularExpression) {
            expanded = String(expanded[..<lineRange.lowerBound])
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), !isDir.boolValue else {
            throw TaskStoreError.agentCompletionWithoutProof(id)
        }

        let now = Date()
        // v1.0.1：按任务开启验收关时，agent 提交停在 pending_review；人 accept 才终态、reject 回 due。
        if existing.reviewRequired {
            let sql = """
            UPDATE tasks
            SET status = 'pending_review', completed_by = 'agent', completed_at = ?,
                output_path = ?, lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
            WHERE id = ? AND status NOT IN ('done', 'skipped', 'pending_review');
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, date: now)
            bind(stmt, index: 2, string: expanded)
            bind(stmt, index: 3, date: now)
            bind(stmt, index: 4, string: id)
            try stepDone(stmt)
            let changed = sqlite3_changes(db) > 0
            if changed {
                _ = try appendEvent(taskId: id, kind: "submit", actor: "agent", text: "已提交待验收")
                enqueueWebhook(event: WebhookEvent.submitted, taskId: id)
            }
            return changed
        }
        let sql = """
        UPDATE tasks
        SET status = 'done', completed_by = 'agent', completed_at = ?,
            output_path = ?, lease_expires_at = NULL, lease_seconds = NULL, updated_at = ?
        WHERE id = ? AND status NOT IN ('done', 'skipped', 'pending_review');
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, string: expanded)
        bind(stmt, index: 3, date: now)
        bind(stmt, index: 4, string: id)
        try stepDone(stmt)
        let changed = sqlite3_changes(db) > 0
        if changed {
            _ = try appendEvent(taskId: id, kind: "done", actor: "agent", text: "完成：\((expanded as NSString).lastPathComponent)")
            try spawnNextOccurrence(from: existing, completedAt: now)
            enqueueWebhook(event: WebhookEvent.completed, taskId: id)
        }
        return changed
    }

    /// 周期性任务完成后生成下一个实例（幂等：parent_id + occurrence_key 唯一）。
    /// 规则来自任务行上的 recurrence JSON；until/count 在这里收口，短月按 skip 跳过。
    private func spawnNextOccurrence(from existing: DocketTask, completedAt: Date) throws {
        guard let raw = existing.recurrence, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let rec = try? JSONDecoder().decode(NaturalRecurrence.self, from: data) else {
            return
        }
        let rootId = existing.parentId ?? existing.id
        if let total = rec.count {
            let countSQL = "SELECT COUNT(*) FROM tasks WHERE id = ? OR parent_id = ?;"
            let stmt = try prepare(countSQL)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: rootId)
            bind(stmt, index: 2, string: rootId)
            if sqlite3_step(stmt) == SQLITE_ROW, Int(sqlite3_column_int64(stmt, 0)) >= total {
                return
            }
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let mode = existing.recurrenceMode ?? "due"
        guard let nextDue = nextOccurrenceDate(rec, mode: mode, from: existing, completedAt: completedAt, cal: cal) else {
            return
        }
        if let until = rec.until, let untilDate = localDate(until, endOfDay: true, cal: cal), nextDue > untilDate {
            return
        }
        let key = localDateKey(nextDue, cal: cal)
        // 同链同实例键已存在：不重复建行。
        let dupSQL = "SELECT id FROM tasks WHERE parent_id = ? AND occurrence_key = ? LIMIT 1;"
        let dupStmt = try prepare(dupSQL)
        defer { sqlite3_finalize(dupStmt) }
        bind(dupStmt, index: 1, string: rootId)
        bind(dupStmt, index: 2, string: key)
        if sqlite3_step(dupStmt) == SQLITE_ROW { return }

        let childKey = existing.idempotencyKey.map { "\($0):\(key)" }
        _ = try add(
            title: existing.title,
            note: existing.note,
            kind: existing.kind,
            dueAt: nextDue,
            prompt: existing.prompt,
            owner: existing.owner,
            priority: existing.priority,
            assignee: existing.assignee,
            source: existing.source,
            externalRef: existing.externalRef,
            idempotencyKey: childKey,
            recurrence: raw,
            recurrenceMode: mode,
            parentId: rootId,
            occurrenceKey: key
        )
    }

    private func nextOccurrenceDate(_ rec: NaturalRecurrence, mode: String, from existing: DocketTask,
                                    completedAt: Date, cal: Calendar) -> Date? {
        let interval = max(1, rec.interval)
        guard let base = existing.dueAt else { return nil }
        let hm = cal.dateComponents([.hour, .minute], from: base)
        let hour = hm.hour ?? 9
        let minute = hm.minute ?? 0

        if mode == "completion" {
            // 完成后再 + interval（天/周），保持原时刻。
            let days = rec.freq == "weekly" ? interval * 7 : interval
            let comps = cal.dateComponents([.year, .month, .day], from: completedAt)
            let start = cal.date(from: comps) ?? completedAt
            guard let d = cal.date(byAdding: .day, value: days, to: start) else { return nil }
            return dateWithTime(d, hour: hour, minute: minute, cal: cal)
        }

        switch rec.freq {
        case "daily":
            return cal.date(byAdding: .day, value: interval, to: base)
        case "weekly":
            let targets = (rec.byweekday ?? []).compactMap { code -> Int? in
                ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].firstIndex(of: code.lowercased())
            }.sorted()
            let targetSet = targets.isEmpty ? [weekdayIndexMonday(base, cal: cal)] : targets
            // interval>1 时，从 base 所在周起跳 interval 周，再找当周或之后第一个符合的星期。
            let monday0 = mondayOfWeek(base, cal: cal)
            guard let startMonday = cal.date(byAdding: .day, value: interval * 7, to: monday0) else { return nil }
            for week in 0..<104 {
                for wd in targetSet {
                    guard let day = cal.date(byAdding: .day, value: week * 7 + wd, to: startMonday) else { continue }
                    if let candidate = dateWithTime(day, hour: hour, minute: minute, cal: cal), candidate > base { return candidate }
                }
            }
            return nil
        case "monthly":
            let days = (rec.bymonthday ?? []).filter { (1...31).contains($0) }.sorted()
            guard !days.isEmpty else { return nil }
            let comps = cal.dateComponents([.year, .month], from: base)
            guard let y0 = comps.year, let m0 = comps.month else { return nil }
            for offset in 0..<240 {
                let monthIndex = (y0 * 12 + (m0 - 1)) + offset
                let y = monthIndex / 12
                let m = monthIndex % 12 + 1
                for d in days {
                    guard let candidate = makeLocalDate(year: y, month: m, day: d, hour: hour, minute: minute, cal: cal) else { continue }
                    if candidate > base { return candidate }
                }
            }
            return nil
        default:
            return nil
        }
    }

    private func dateWithTime(_ day: Date, hour: Int, minute: Int, cal: Calendar) -> Date? {
        let c = cal.dateComponents([.year, .month, .day], from: day)
        return makeLocalDate(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1, hour: hour, minute: minute, cal: cal)
    }

    private func makeLocalDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, cal: Calendar) -> Date? {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day; comps.hour = hour; comps.minute = minute; comps.second = 0
        guard let d = cal.date(from: comps) else { return nil }
        let got = cal.dateComponents([.year, .month, .day], from: d)
        guard got.year == year, got.month == month, got.day == day else { return nil }
        return d
    }

    private func mondayOfWeek(_ day: Date, cal: Calendar) -> Date {
        let start = cal.startOfDay(for: day)
        let wd = cal.component(.weekday, from: start)
        let daysSinceMonday = (wd + 5) % 7
        return cal.date(byAdding: .day, value: -daysSinceMonday, to: start) ?? start
    }

    private func weekdayIndexMonday(_ day: Date, cal: Calendar) -> Int {
        (cal.component(.weekday, from: day) + 5) % 7
    }

    private func localDateKey(_ date: Date, cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func localDate(_ ymd: String, endOfDay: Bool, cal: Calendar) -> Date? {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return makeLocalDate(year: y, month: m, day: d, hour: endOfDay ? 23 : 0, minute: endOfDay ? 59 : 0, cal: cal)
    }

    public func remove(id: String) throws {
        let stmt = try prepare("DELETE FROM tasks WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: id)
        try stepDone(stmt)
    }

    // MARK: - v1.2 依赖 / 标签项目 / 归档 / 搜索

    /// 未完成的前置依赖（done / skipped 视为满足）。
    public func unmetDependencies(for task: DocketTask) throws -> [DocketTask] {
        guard !task.dependsOn.isEmpty else { return [] }
        var out: [DocketTask] = []
        for depId in task.dependsOn {
            if let dep = try self.task(id: depId) {
                if dep.status != .done && dep.status != .skipped { out.append(dep) }
            } else {
                // 前置任务已被删除：视作无法解锁，返回一个占位提示不阻塞，但调用方可通过 dependsOn 看到 id
                continue
            }
        }
        return out
    }

    @discardableResult
    public func setDependencies(id: String, dependsOn: [String]) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let clean = Self.cleanStringList(dependsOn).filter { $0 != id }
        for dep in clean {
            guard try task(id: dep) != nil else { throw TaskStoreError.invalidArgument("依赖的前置任务不存在：\(dep)") }
        }
        // 防止直接成环：从每个新依赖出发能否走到自己
        var seen = Set<String>()
        func reaches(_ cur: String) throws -> Bool {
            if cur == id { return true }
            if seen.contains(cur) { return false }
            seen.insert(cur)
            guard let t = try task(id: cur) else { return false }
            for d in t.dependsOn { if try reaches(d) { return true } }
            return false
        }
        for dep in clean where try reaches(dep) {
            throw TaskStoreError.invalidArgument("依赖关系成环：\(dep) 已经直接或间接依赖本任务")
        }
        let now = Date()
        let stmt = try prepare("UPDATE tasks SET depends_on = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: Self.encodeStringList(clean))
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    @discardableResult
    public func setTags(id: String, tags: [String]) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let clean = Self.cleanStringList(tags).map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        let stmt = try prepare("UPDATE tasks SET tags = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: Self.encodeStringList(clean))
        bind(stmt, index: 2, date: Date())
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    @discardableResult
    public func setTitle(id: String, title: String) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TaskStoreError.invalidArgument("标题不能为空") }
        let stmt = try prepare("UPDATE tasks SET title = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: clean)
        bind(stmt, index: 2, date: Date())
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    @discardableResult
    public func setProject(id: String, project: String?) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let clean = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (clean?.isEmpty ?? true) ? nil : clean
        let stmt = try prepare("UPDATE tasks SET project = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: value)
        bind(stmt, index: 2, date: Date())
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    @discardableResult
    public func setArchived(id: String, archived: Bool) throws -> DocketTask {
        guard try task(id: id) != nil else { throw TaskStoreError.taskNotFound(id) }
        let stmt = try prepare("UPDATE tasks SET archived_at = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: archived ? Date() : nil)
        bind(stmt, index: 2, date: Date())
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        return try task(id: id)!
    }

    /// 归档已完成/已跳过超过 N 天的任务（按 completed_at，缺失时按 updated_at）。
    @discardableResult
    public func archiveCompleted(olderThanDays days: Int, now: Date = Date()) throws -> [DocketTask] {
        guard days >= 0 else { throw TaskStoreError.invalidArgument("归档天数不能为负") }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let all = try tasks(includeDone: true, sort: .due, includeArchived: false)
        var changed: [DocketTask] = []
        for t in all where (t.status == .done || t.status == .skipped) && t.archivedAt == nil {
            let stamp = t.completedAt ?? t.updatedAt
            if stamp <= cutoff {
                changed.append(try setArchived(id: t.id, archived: true))
            }
        }
        return changed
    }

    /// 组合筛选（CLI/App/MCP 共用）：默认隐藏已归档与终态，可按关键字/标签/项目/指派/状态过滤。
    public func filteredTasks(includeDone: Bool = false,
                              sort: TaskSort = .due,
                              includeArchived: Bool = false,
                              query: String? = nil,
                              tag: String? = nil,
                              project: String? = nil,
                              assignee: String? = nil,
                              status: TaskStatus? = nil) throws -> [DocketTask] {
        let all = try tasks(includeDone: includeDone, sort: sort, includeArchived: includeArchived)
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let tagClean = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() ?? ""
        let proj = project?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let who = assignee?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return all.filter { t in
            if let status, t.status != status { return false }
            if !proj.isEmpty && (t.project ?? "") != proj { return false }
            if !tagClean.isEmpty && !t.tags.contains(where: { $0.lowercased() == tagClean }) { return false }
            if !who.isEmpty {
                let a = t.assignee ?? ""
                let c = t.claimedBy ?? ""
                if a != who && c != who && a != "@" + who && c != "@" + who { return false }
            }
            if !q.isEmpty {
                let hay = [t.title, t.note ?? "", t.prompt ?? "", t.outputPath ?? "", t.acceptance ?? "",
                           t.project ?? "", t.tags.joined(separator: " "), t.id].joined(separator: "\n").lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    // MARK: - v1.2 等待人回答时效

    public func overdueWaiting(now: Date = Date()) throws -> [DocketTask] {
        let waiting = try tasks(includeDone: false, sort: .due)
        return waiting.filter { t in
            guard t.status == .waitingHuman, t.waitingRemindedAt == nil, let dl = t.waitingDeadlineAt else { return false }
            return dl <= now
        }
    }

    public func markWaitingReminded(id: String, at now: Date = Date()) throws -> DocketTask {
        let stmt = try prepare("UPDATE tasks SET waiting_reminded_at = ?, updated_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, date: now)
        bind(stmt, index: 2, date: now)
        bind(stmt, index: 3, string: id)
        try stepDone(stmt)
        guard let t = try task(id: id) else { throw TaskStoreError.taskNotFound(id) }
        _ = try? appendEvent(taskId: id, kind: "waiting_overdue", actor: "system", text: "等人回答超过最晚时间，已提醒一次")
        return t
    }

    // MARK: - Helpers

    private func normalizedPriority(_ p: Int) throws -> Int {
        guard (0...3).contains(p) else { throw TaskStoreError.invalidPriority("\(p)") }
        return p
    }

    private func generateUniqueID() throws -> String {
        for _ in 0..<20 {
            let id = String((0..<4).map { _ in idAlphabet.randomElement()! })
            if try task(id: id) == nil { return id }
        }
        // 4 位碰撞 20 次仍失败（几乎不可能），退化为 6 位。
        return String((0..<6).map { _ in idAlphabet.randomElement()! })
    }

    // MARK: - Agents（v0.8.1 接入层）

    /// 幂等注册 / 更新 Agent：已存在则刷新 runtime、last_seen，不覆盖已有 display_name（除非显式提供）。
    @discardableResult
    public func registerAgent(handle raw: String, runtime: String? = nil,
                              displayName: String? = nil, capabilities: String? = nil) throws -> RegisteredAgent {
        let handle = try AgentHandle.normalize(raw)
        let now = Date()
        let nowText = isoFormatter.string(from: now)
        let runtimeValue = (runtime?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "cli"
        if let existing = try agent(handle: handle) {
            let name = displayName?.isEmpty == false ? displayName : existing.displayName
            let caps = capabilities?.isEmpty == false ? capabilities : existing.capabilities
            let stmt = try prepare("""
                UPDATE agents SET display_name = ?, runtime = ?, capabilities = ?, status = 'active',
                                   last_seen_at = ?, updated_at = ? WHERE handle = ?;
                """)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: name)
            bind(stmt, index: 2, string: runtimeValue)
            bind(stmt, index: 3, string: caps)
            bind(stmt, index: 4, string: nowText)
            bind(stmt, index: 5, string: nowText)
            bind(stmt, index: 6, string: handle)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw TaskStoreError.execFailed(db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown") }
        } else {
            let stmt = try prepare("""
                INSERT INTO agents (handle, display_name, runtime, capabilities, status, last_seen_at, created_at, updated_at)
                VALUES (?, ?, ?, ?, 'active', ?, ?, ?);
                """)
            defer { sqlite3_finalize(stmt) }
            bind(stmt, index: 1, string: handle)
            bind(stmt, index: 2, string: displayName)
            bind(stmt, index: 3, string: runtimeValue)
            bind(stmt, index: 4, string: capabilities)
            bind(stmt, index: 5, string: nowText)
            bind(stmt, index: 6, string: nowText)
            bind(stmt, index: 7, string: nowText)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw TaskStoreError.execFailed(db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown") }
        }
        guard let result = try agent(handle: handle) else { throw TaskStoreError.execFailed("agent 写入后读取失败") }
        return result
    }

    public func agent(handle raw: String) throws -> RegisteredAgent? {
        let handle: String
        do { handle = try AgentHandle.normalize(raw) } catch { return nil }
        let stmt = try prepare("""
            SELECT handle, display_name, runtime, capabilities, status, last_seen_at, created_at, updated_at
            FROM agents WHERE handle = ?;
            """)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, index: 1, string: handle)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return mapAgentRow(stmt)
    }

    /// 最近活跃在前；从未调用过的排在后面。
    public func listAgents() throws -> [RegisteredAgent] {
        let stmt = try prepare("""
            SELECT handle, display_name, runtime, capabilities, status, last_seen_at, created_at, updated_at
            FROM agents ORDER BY COALESCE(last_seen_at, updated_at) DESC, handle ASC;
            """)
        defer { sqlite3_finalize(stmt) }
        var out: [RegisteredAgent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(mapAgentRow(stmt))
        }
        return out
    }

    /// 只刷新最近活跃时间（任务操作时顺带调用，不改其他字段）。
    public func touchAgent(handle raw: String) {
        guard let handle = try? AgentHandle.normalize(raw) else { return }
        let stmt = try? prepare("UPDATE agents SET last_seen_at = ?, updated_at = ? WHERE handle = ?;")
        guard let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        let nowText = isoFormatter.string(from: Date())
        bind(stmt, index: 1, string: nowText)
        bind(stmt, index: 2, string: nowText)
        bind(stmt, index: 3, string: handle)
        _ = sqlite3_step(stmt)
    }

    private func mapAgentRow(_ stmt: OpaquePointer?) -> RegisteredAgent {
        RegisteredAgent(
            handle: columnString(stmt, index: 0) ?? "",
            displayName: columnString(stmt, index: 1),
            runtime: columnString(stmt, index: 2),
            capabilities: columnString(stmt, index: 3),
            status: columnString(stmt, index: 4) ?? "active",
            lastSeenAt: columnDate(stmt, index: 5),
            createdAt: columnDate(stmt, index: 6) ?? Date(),
            updatedAt: columnDate(stmt, index: 7) ?? Date()
        )
    }

    private func exec(_ sql: String) throws {
        var errorMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMsg) != SQLITE_OK {
            let msg = errorMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorMsg)
            throw TaskStoreError.execFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw TaskStoreError.prepareFailed(msg)
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer?) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw TaskStoreError.execFailed(msg)
        }
    }

    private func bind(_ stmt: OpaquePointer?, index: Int32, string value: String?) {
        guard let value else {
            sqlite3_bind_null(stmt, index)
            return
        }
        sqlite3_bind_text(stmt, index, value, -1, transient)
    }

    private func bind(_ stmt: OpaquePointer?, index: Int32, date value: Date?) {
        guard let value else {
            sqlite3_bind_null(stmt, index)
            return
        }
        sqlite3_bind_text(stmt, index, isoFormatter.string(from: value), -1, transient)
    }

    private func bind(_ stmt: OpaquePointer?, index: Int32, int value: Int) {
        sqlite3_bind_int64(stmt, index, sqlite3_int64(value))
    }

    private func bind(_ stmt: OpaquePointer?, index: Int32, double value: Double) {
        sqlite3_bind_double(stmt, index, value)
    }

    private func columnDate(_ stmt: OpaquePointer?, index: Int32) -> Date? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return isoFormatter.date(from: String(cString: cString))
    }

    private func columnString(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    private func mapRow(_ stmt: OpaquePointer?) -> DocketTask {
        DocketTask(
            id: columnString(stmt, index: 0) ?? "",
            title: columnString(stmt, index: 1) ?? "",
            note: columnString(stmt, index: 2),
            kind: TaskKind(rawValue: columnString(stmt, index: 3) ?? "") ?? .remind,
            dueAt: columnDate(stmt, index: 4),
            status: TaskStatus(rawValue: columnString(stmt, index: 5) ?? "") ?? .pending,
            prompt: columnString(stmt, index: 6),
            outputPath: columnString(stmt, index: 7),
            completedBy: columnString(stmt, index: 8),
            completedAt: columnDate(stmt, index: 9),
            retryCount: Int(sqlite3_column_int64(stmt, 10)),
            owner: columnString(stmt, index: 11) ?? "local",
            sortOrder: sqlite3_column_double(stmt, 12),
            createdAt: columnDate(stmt, index: 13) ?? Date(),
            updatedAt: columnDate(stmt, index: 14) ?? Date(),
            priority: Int(sqlite3_column_int64(stmt, 15)),
            deferCount: Int(sqlite3_column_int64(stmt, 16)),
            deferredFrom: columnDate(stmt, index: 17),
            recurrence: columnString(stmt, index: 18),
            recurrenceMode: columnString(stmt, index: 19),
            parentId: columnString(stmt, index: 20),
            occurrenceKey: columnString(stmt, index: 21),
            assignee: columnString(stmt, index: 22),
            claimedBy: columnString(stmt, index: 23),
            progressNote: columnString(stmt, index: 24),
            progressPct: sqlite3_column_type(stmt, 25) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(stmt, 25)),
            heartbeatAt: columnDate(stmt, index: 26),
            source: columnString(stmt, index: 27) ?? "human",
            externalRef: columnString(stmt, index: 28),
            idempotencyKey: columnString(stmt, index: 29),
            inputLinks: Self.decodeStringList(columnString(stmt, index: 30)),
            attachments: Self.decodeStringList(columnString(stmt, index: 31)),
            acceptance: columnString(stmt, index: 32),
            nativeBound: sqlite3_column_int64(stmt, 33) != 0,
            nativeRef: columnString(stmt, index: 34),
            nativeBoundBy: columnString(stmt, index: 35),
            nativeBoundAt: columnDate(stmt, index: 36),
            wakeMode: columnString(stmt, index: 37),
            wakeAttempts: Int(sqlite3_column_int64(stmt, 38)),
            lastWakeAt: columnDate(stmt, index: 39),
            memo: columnString(stmt, index: 40),
            waitingFrom: columnString(stmt, index: 41),
            waitingQuestion: columnString(stmt, index: 42),
            waitingBy: columnString(stmt, index: 43),
            waitingAt: columnDate(stmt, index: 44),
            waitingAnswer: columnString(stmt, index: 45),
            leaseExpiresAt: columnDate(stmt, index: 46),
            leaseSeconds: sqlite3_column_type(stmt, 47) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(stmt, 47)),
            reviewRequired: sqlite3_column_int64(stmt, 48) != 0,
            dependsOn: Self.decodeStringList(columnString(stmt, index: 49)),
            tags: Self.decodeStringList(columnString(stmt, index: 50)),
            project: columnString(stmt, index: 51),
            archivedAt: columnDate(stmt, index: 52),
            waitingDeadlineAt: columnDate(stmt, index: 53),
            waitingRemindedAt: columnDate(stmt, index: 54)
        )
    }
}
