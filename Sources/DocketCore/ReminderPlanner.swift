import Foundation

/// 需要弹「到点提醒」的任务快照（纯值类型，便于脚本/单测独立验证）。
public struct DueReminder: Equatable, Sendable {
    public let key: String
    public let taskId: String
    public let title: String
    public let dueAt: Date
    public let priority: Int
    public let isAgent: Bool

    public init(key: String, taskId: String, title: String, dueAt: Date, priority: Int, isAgent: Bool) {
        self.key = key
        self.taskId = taskId
        self.title = title
        self.dueAt = dueAt
        self.priority = priority
        self.isAgent = isAgent
    }
}

/// 到点提醒的去重与筛选规则（v0.5.0）：
/// - 只提醒 pending / due 且有 due_at 的任务；running / failed / done / skipped 不提醒；
/// - 只在「已到点」之后提醒，且只补发 maxAge 窗口内的到期任务（默认 24 小时），
///   避免升级后首次启动把很久以前的逾期任务一次性弹一堆；
/// - 同一条任务同一到期时间只提醒一次（key = taskId|dueEpoch），
///   顺延 / 改期 / 循环生成的新一期都会产生新的 key，从而在各自到点时再提醒。
public enum ReminderPlanner {
    public static let defaultMaxAge: TimeInterval = 24 * 3600

    public static func key(taskId: String, dueAt: Date) -> String {
        "\(taskId)|\(Int(dueAt.timeIntervalSince1970))"
    }

    public static func dueReminders(
        tasks: [DocketTask],
        now: Date,
        notifiedKeys: Set<String>,
        maxAge: TimeInterval = defaultMaxAge
    ) -> [DueReminder] {
        var result: [DueReminder] = []
        for task in tasks {
            guard task.status == .pending || task.status == .due else { continue }
            guard let due = task.dueAt else { continue }
            guard due <= now else { continue }
            guard now.timeIntervalSince(due) <= maxAge else { continue }
            let k = key(taskId: task.id, dueAt: due)
            guard !notifiedKeys.contains(k) else { continue }
            result.append(DueReminder(
                key: k,
                taskId: task.id,
                title: task.title,
                dueAt: due,
                priority: task.priority,
                isAgent: task.kind == .agent
            ))
        }
        return result.sorted { ($0.dueAt, $0.key) < ($1.dueAt, $1.key) }
    }

    /// 已提醒记录只保留当前任务仍存在的 key，防止集合无限增长。
    public static func pruned(_ notifiedKeys: Set<String>, keeping tasks: [DocketTask]) -> Set<String> {
        var valid = Set<String>()
        for task in tasks {
            if let due = task.dueAt {
                valid.insert(key(taskId: task.id, dueAt: due))
            }
        }
        return notifiedKeys.intersection(valid)
    }
}