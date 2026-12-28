import Foundation

/// v0.9 到点必达：决定哪些到点的 agent 任务需要西窗本机兜底唤醒（纯函数，便于自测）。
/// 规则：
/// - 仅 kind=agent、pending/due、有 due_at，且已到点（只补发 maxAge 内的，默认 24h）；
/// - 未绑定原生定时：到点即兜底；
/// - 已绑定原生定时：到点后先给 gracePeriod（默认 120s）让原生定时先跑；超时仍未 claim/done 才兜底；
/// - 每个任务只兜底一次（wakeAttempts == 0）；已被原生定时 claim/done 的不再触发。
public enum WakePlanner {
    public static let defaultGracePeriod: TimeInterval = 120
    public static let defaultMaxAge: TimeInterval = 24 * 3600

    public static func candidates(
        tasks: [DocketTask],
        now: Date = Date(),
        gracePeriod: TimeInterval = defaultGracePeriod,
        maxAge: TimeInterval = defaultMaxAge
    ) -> [DocketTask] {
        tasks.filter { task in
            guard task.kind == .agent else { return false }
            guard task.status == .pending || task.status == .due else { return false }
            guard let due = task.dueAt else { return false }
            guard task.wakeAttempts == 0 else { return false }
            let overdue = now.timeIntervalSince(due)
            guard overdue >= 0, overdue <= maxAge else { return false }
            if task.nativeBound && overdue < gracePeriod { return false }
            return true
        }.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture)
        }
    }
}
