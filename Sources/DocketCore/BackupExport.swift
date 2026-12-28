import Foundation
import SQLite3
import CoreFoundation

public enum BackupExportError: Error, LocalizedError {
    case invalidFile(String)
    case sqlite(String)
    public var errorDescription: String? {
        switch self {
        case .invalidFile(let s): return "文件格式无效：\(s)"
        case .sqlite(let s): return "数据库操作失败：\(s)"
        }
    }
}

extension TaskStore {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    private static func openDB(_ url: URL, readOnly: Bool) throws -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        if sqlite3_open_v2(url.path, &db, flags, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw BackupExportError.sqlite(msg)
        }
        return db
    }

    /// 在线一致性备份（SQLite Online Backup API），生成可被新库直接打开的单文件。
    public func onlineBackup(to dest: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        let src = try Self.openDB(dbURL, readOnly: true)
        defer { sqlite3_close(src) }
        let dst = try Self.openDB(dest, readOnly: false)
        defer { sqlite3_close(dst) }
        guard let backup = sqlite3_backup_init(dst, "main", src, "main") else {
            throw BackupExportError.sqlite(String(cString: sqlite3_errmsg(dst)))
        }
        let rc = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard rc == SQLITE_DONE else { throw BackupExportError.sqlite("backup step rc=\(rc)") }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
    }

    /// 从备份文件整库恢复（覆盖当前库内容；调用方需二次确认）。
    public func restoreDatabase(from srcURL: URL) throws {
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            throw BackupExportError.invalidFile(srcURL.path)
        }
        // 先关闭本实例持有的连接并清理 WAL/SHM，再用备份 API 整库覆盖目标文件。
        closeConnection()
        let fm = FileManager.default
        for suffix in ["-wal", "-shm"] {
            try? fm.removeItem(atPath: dbURL.path + suffix)
        }
        if fm.fileExists(atPath: dbURL.path) { try? fm.removeItem(at: dbURL) }
        let src = try Self.openDB(srcURL, readOnly: true)
        defer { sqlite3_close(src) }
        let dst = try Self.openDB(dbURL, readOnly: false)
        defer { sqlite3_close(dst) }
        guard let backup = sqlite3_backup_init(dst, "main", src, "main") else {
            throw BackupExportError.sqlite(String(cString: sqlite3_errmsg(dst)))
        }
        let rc = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard rc == SQLITE_DONE else { throw BackupExportError.sqlite("restore rc=\(rc)") }
    }

    // MARK: - JSON / Markdown 导出

    private static func exportTaskDict(_ t: DocketTask) -> [String: Any] {
        func s(_ v: String?) -> Any { v ?? NSNull() }
        func d(_ v: Date?) -> Any { v.map { iso.string(from: $0) } ?? NSNull() }
        var o: [String: Any] = [
            "id": t.id, "title": t.title, "note": s(t.note), "kind": t.kind.rawValue,
            "due_at": d(t.dueAt), "status": t.status.rawValue, "prompt": s(t.prompt),
            "output_path": s(t.outputPath), "completed_by": s(t.completedBy), "completed_at": d(t.completedAt),
            "retry_count": t.retryCount, "owner": t.owner, "sort_order": t.sortOrder,
            "created_at": d(t.createdAt), "updated_at": d(t.updatedAt), "priority": t.priority,
            "defer_count": t.deferCount, "deferred_from": d(t.deferredFrom),
            "recurrence": s(t.recurrence), "recurrence_mode": s(t.recurrenceMode),
            "parent_id": s(t.parentId), "occurrence_key": s(t.occurrenceKey),
            "assignee": s(t.assignee), "claimed_by": s(t.claimedBy),
            "progress_note": s(t.progressNote), "progress_pct": t.progressPct ?? NSNull(),
            "heartbeat_at": d(t.heartbeatAt), "source": t.source, "external_ref": s(t.externalRef),
            "idempotency_key": s(t.idempotencyKey), "input_links": t.inputLinks, "attachments": t.attachments,
            "acceptance": s(t.acceptance), "native_bound": t.nativeBound, "native_ref": s(t.nativeRef),
            "native_bound_by": s(t.nativeBoundBy), "native_bound_at": d(t.nativeBoundAt),
            "wake_mode": s(t.wakeMode), "wake_attempts": t.wakeAttempts, "last_wake_at": d(t.lastWakeAt),
            // 注意：memo 是本机人工私密补充，不进入导出包。
            "waiting_from": s(t.waitingFrom), "waiting_question": s(t.waitingQuestion),
            "waiting_by": s(t.waitingBy), "waiting_at": d(t.waitingAt), "waiting_answer": s(t.waitingAnswer),
            "lease_expires_at": d(t.leaseExpiresAt), "lease_seconds": t.leaseSeconds ?? NSNull(),
            "review_required": t.reviewRequired, "depends_on": t.dependsOn, "tags": t.tags,
            "project": s(t.project), "archived_at": d(t.archivedAt),
            "waiting_deadline_at": d(t.waitingDeadlineAt), "waiting_reminded_at": d(t.waitingRemindedAt),
        ]
        o["memo"] = NSNull()
        return o
    }

    public func exportPayload() throws -> [String: Any] {
        let all = try tasks(includeDone: true, sort: .due, includeArchived: true)
        var eventsByTask: [String: [[String: Any]]] = [:]
        for t in all {
            let evs = try events(taskId: t.id)
            eventsByTask[t.id] = evs.map { e in
                ["kind": e.kind, "actor": e.actor ?? NSNull(), "text": e.text ?? NSNull(),
                 "created_at": Self.iso.string(from: e.createdAt)] as [String: Any]
            }
        }
        let agents: [[String: Any]] = (try listAgents()).map { a in
            ["handle": a.handle, "display_name": a.displayName ?? NSNull(), "runtime": a.runtime ?? NSNull(),
             "capabilities": a.capabilities ?? NSNull(), "status": a.status,
             "last_seen_at": a.lastSeenAt.map { Self.iso.string(from: $0) } ?? NSNull(),
             "created_at": Self.iso.string(from: a.createdAt), "updated_at": Self.iso.string(from: a.updatedAt)]
        }
        return [
            "schema": "docket-export-v1",
            "exported_at": Self.iso.string(from: Date()),
            "secrets_included": false,
            "tasks": all.map { Self.exportTaskDict($0) },
            "events": eventsByTask,
            "agents": agents,
        ]
    }

    public func exportMarkdown() throws -> String {
        let all = try tasks(includeDone: true, sort: .due, includeArchived: true)
        var lines = ["# 西窗 Docket 导出", "", "> 导出时间：\(Self.iso.string(from: Date())) · 共 \(all.count) 条任务（不含密钥与人工备忘）", ""]
        let active = all.filter { $0.status != .done && $0.status != .skipped }
        let done = all.filter { $0.status == .done || $0.status == .skipped }
        func row(_ t: DocketTask) -> String {
            var tags = ""
            if let p = t.project { tags += " [项目:\(p)]" }
            if !t.tags.isEmpty { tags += " #" + t.tags.joined(separator: " #") }
            let due = t.dueAt.map { " · 到期 \(Self.iso.string(from: $0))" } ?? ""
            return "- `\(t.id)` **\(t.title)** · \(t.status.rawValue)\(due)\(tags)"
        }
        lines.append("## 进行中（\(active.count)）")
        if active.isEmpty { lines.append("（无）") } else { active.forEach { lines.append(row($0)) } }
        lines.append("")
        lines.append("## 已完成/已跳过/已归档（\(done.count + all.filter { $0.archivedAt != nil && $0.status != .done && $0.status != .skipped }.count)）")
        if done.isEmpty { lines.append("（无）") } else { done.forEach { lines.append(row($0)) } }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - JSON 导入

    private static let importColumns = [
        "id","title","note","kind","due_at","status","prompt","output_path","completed_by","completed_at",
        "retry_count","owner","sort_order","created_at","updated_at","priority","defer_count","deferred_from",
        "recurrence","recurrence_mode","parent_id","occurrence_key","assignee","claimed_by","progress_note",
        "progress_pct","heartbeat_at","source","external_ref","idempotency_key","input_links","attachments",
        "acceptance","native_bound","native_ref","native_bound_by","native_bound_at","wake_mode","wake_attempts",
        "last_wake_at","memo","waiting_from","waiting_question","waiting_by","waiting_at","waiting_answer",
        "lease_expires_at","lease_seconds","review_required","depends_on","tags","project","archived_at",
        "waiting_deadline_at","waiting_reminded_at"
    ]

    /// 导入 JSON 导出包。mode = merge（保留现有，跳过同 id）或 replace（清空 tasks/task_events 后导入）。
    public func importPayload(_ root: [String: Any], mode: String, dryRun: Bool) throws -> [String: Any] {
        guard let tasksArray = root["tasks"] as? [[String: Any]] else {
            throw BackupExportError.invalidFile("缺少 tasks 数组")
        }
        let db = try Self.openDB(dbURL, readOnly: false)
        defer { sqlite3_close(db) }
        try? { var e: UnsafeMutablePointer<CChar>?; sqlite3_exec(db, "PRAGMA busy_timeout=5000;", nil, nil, &e) }()

        var existing = Set<String>()
        let st = try Self.prepareStatic(db, "SELECT id FROM tasks;")
        defer { sqlite3_finalize(st) }
        while sqlite3_step(st) == SQLITE_ROW {
            if let c = sqlite3_column_text(st, 0) { existing.insert(String(cString: c)) }
        }
        let incomingIDs = tasksArray.compactMap { $0["id"] as? String }
        let toInsert = tasksArray.filter { t in
            guard let id = t["id"] as? String else { return false }
            return mode == "replace" ? true : !existing.contains(id)
        }
        let events = root["events"] as? [String: Any] ?? [:]
        guard !dryRun else {
            return ["ok": true, "dry_run": true, "mode": mode,
                    "incoming": tasksArray.count, "would_insert": toInsert.count,
                    "would_skip": tasksArray.count - toInsert.count,
                    "would_clear": mode == "replace" ? existing.count : 0]
        }
        if mode == "replace" {
            try Self.execStatic(db, "DELETE FROM task_events;")
            try Self.execStatic(db, "DELETE FROM tasks;")
        }
        let sql = "INSERT OR REPLACE INTO tasks (\(Self.importColumns.joined(separator: ","))) VALUES (\(Self.importColumns.map { _ in "?" }.joined(separator: ",")));"
        var inserted = 0
        var insertedEvents = 0
        for t in toInsert {
            let stmt = try Self.prepareStatic(db, sql)
            defer { sqlite3_finalize(stmt) }
            for (i, col) in Self.importColumns.enumerated() {
                let idx = Int32(i + 1)
                let v = t[col]
                if v == nil || v is NSNull {
                    sqlite3_bind_null(stmt, idx)
                } else if let d = v as? Double {
                    sqlite3_bind_double(stmt, idx, d)
                } else if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
                    sqlite3_bind_int(stmt, idx, n.boolValue ? 1 : 0)
                } else if let n = v as? NSNumber {
                    sqlite3_bind_double(stmt, idx, n.doubleValue)
                } else if let arr = v as? [String] {
                    let data = try? JSONSerialization.data(withJSONObject: arr)
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                    sqlite3_bind_text(stmt, idx, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                } else {
                    let text = "\(v!)"
                    sqlite3_bind_text(stmt, idx, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw BackupExportError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
            inserted += 1
        }
        // 事件随任务导入（merge 时若该任务已存在则跳过事件；replace 全量）
        let taskSet = Set(toInsert.compactMap { $0["id"] as? String })
        for (tid, raw) in events where taskSet.contains(tid) {
            guard let evs = raw as? [[String: Any]] else { continue }
            for e in evs {
                let evStmt = try Self.prepareStatic(db, "INSERT INTO task_events (task_id, kind, actor, text, created_at) VALUES (?,?,?,?,?);")
                defer { sqlite3_finalize(evStmt) }
                func bindText(_ idx: Int32, _ v: Any?) {
                    if let s = v as? String { sqlite3_bind_text(evStmt, idx, s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                    else { sqlite3_bind_null(evStmt, idx) }
                }
                bindText(1, tid); bindText(2, e["kind"] as? String ?? "comment")
                bindText(3, e["actor"]); bindText(4, e["text"])
                bindText(5, e["created_at"] as? String ?? Self.iso.string(from: Date()))
                if sqlite3_step(evStmt) == SQLITE_DONE { insertedEvents += 1 }
            }
        }
        return ["ok": true, "dry_run": false, "mode": mode, "incoming": tasksArray.count,
                "inserted": inserted, "skipped": tasksArray.count - inserted,
                "inserted_events": insertedEvents,
                "incoming_ids": incomingIDs.convertToSingleStringOrArray()]
    }

    private static func prepareStatic(_ db: OpaquePointer?, _ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw BackupExportError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private static func execStatic(_ db: OpaquePointer?, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            if let err { sqlite3_free(err) }
            throw BackupExportError.sqlite(msg)
        }
    }

    // MARK: - 摘要（digest）

    public func digest(period: String, now: Date = Date()) throws -> [String: Any] {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let start: Date
        switch period.lowercased() {
        case "week":
            let dayStart = cal.startOfDay(for: now)
            let wd = cal.component(.weekday, from: dayStart) // Sun=1
            let daysFromMonday = (wd + 5) % 7
            start = cal.date(byAdding: .day, value: -daysFromMonday, to: dayStart) ?? dayStart
        default:
            start = cal.startOfDay(for: now)
        }
        let all = try tasks(includeDone: true, sort: .due, includeArchived: true)
        func inRange(_ d: Date?) -> Bool { guard let d else { return false }; return d >= start && d <= now }
        let created = all.filter { inRange($0.createdAt) }
        let done = all.filter { ($0.status == .done || $0.status == .skipped) && inRange($0.completedAt) }
        let pendingReview = all.filter { $0.status == .pendingReview }
        let overdueUnclaimed = all.filter { t in
            t.kind == .agent && (t.status == .pending || t.status == .due) && (t.dueAt ?? .distantFuture) <= now
        }
        let waiting = all.filter { $0.status == .waitingHuman }
        let overdueWaiting = waiting.filter { ($0.waitingDeadlineAt ?? .distantFuture) <= now }
        var leaseExpired: [DocketTask] = []
        for t in all {
            if let evs = try? events(taskId: t.id), evs.contains(where: { $0.kind == "lease_expired" && inRange($0.createdAt) }) {
                leaseExpired.append(t)
            }
        }
        let activeCount = all.filter { $0.status != .done && $0.status != .skipped && $0.archivedAt == nil }.count
        let periodLabel = period.lowercased() == "week" ? "本周" : "今日"
        var md = ["# 西窗 Docket \(periodLabel)摘要", "",
                  "> 区间：\(Self.iso.string(from: start)) → \(Self.iso.string(from: now))", "",
                  "- 新建：\(created.count)", "- 完成：\(done.count)", "- 当前待验收：\(pendingReview.count)",
                  "- 到点未认领：\(overdueUnclaimed.count)", "- 租约回池：\(leaseExpired.count)",
                  "- 等人回答：\(waiting.count)（超时 \(overdueWaiting.count)）", "- 当前进行中：\(activeCount)", ""]
        func section(_ title: String, _ list: [DocketTask]) {
            guard !list.isEmpty else { return }
            md.append("## \(title)")
            md.append(contentsOf: list.map { "- `\($0.id)` \($0.title) · \($0.status.rawValue)" })
            md.append("")
        }
        section("新建", created)
        section("完成", done)
        section("待验收", pendingReview)
        section("到点未认领", overdueUnclaimed)
        section("租约回池", leaseExpired)
        section("等人回答", waiting)
        let markdown = md.joined(separator: "\n") + "\n"
        return ["schema_version": "v1.2", "period": period.lowercased() == "week" ? "week" : "day",
                "start": Self.iso.string(from: start), "end": Self.iso.string(from: now),
                "created": created.count, "done": done.count, "pending_review": pendingReview.count,
                "overdue_unclaimed": overdueUnclaimed.count, "lease_expired": leaseExpired.count,
                "waiting_human": waiting.count, "overdue_waiting": overdueWaiting.count,
                "active": activeCount, "markdown": markdown]
    }
}

private extension Array where Element == String {
    func convertToSingleStringOrArray() -> Any { self }
}
