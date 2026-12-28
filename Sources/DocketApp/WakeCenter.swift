import Foundation
import DocketCore

/// v0.9 到点必达：App 本机兜底调度。
/// 每轮刷新（约 20 秒）检查已到点且仍 pending/due 的 agent 任务：
/// - 未绑定原生定时：到点即记一次兜底唤醒；
/// - 已绑定原生定时：给 gracePeriod（默认 120 秒）先让原生定时跑，超时仍未认领才兜底；
/// - 每个任务只兜底一次（wakeAttempts 从 0→1），已 running/done 的不再触发。
@MainActor
final class WakeCenter {
    static let shared = WakeCenter()
    private init() {}

    @discardableResult
    func process(tasks: [DocketTask], store: TaskStore, now: Date = Date()) -> Bool {
        let candidates = WakePlanner.candidates(tasks: tasks, now: now)
        guard !candidates.isEmpty else { return false }
        var changed = false
        for task in candidates {
            do {
                if let updated = try store.recordWakeAttempt(id: task.id, at: now) {
                    changed = true
                    Notifier.shared.notifyUnclaimed(updated)
                    NSLog("Docket wake fallback: \(task.id) assignee=\(task.assignee ?? "-") nativeBound=\(task.nativeBound)")
                }
            } catch {
                NSLog("Docket wake fallback error \(task.id): \(error.localizedDescription)")
            }
        }
        return changed
    }
}
