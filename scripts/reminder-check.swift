import Foundation


func makeTask(id: String, title: String = "t", kind: TaskKind = .remind, due: Date?, status: TaskStatus = .pending, priority: Int = 3) -> DocketTask {
    DocketTask(id: id, title: title, kind: kind, dueAt: due, status: status, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0), priority: priority)
}

@main
struct ReminderCheck {
    static func main() {
        var pass = 0
        var fail = 0
        func check(_ cond: Bool, _ name: String) {
            if cond { pass += 1 } else { fail += 1; print("FAIL: \(name)") }
        }

        // 1) LaunchAgent label 规则
        check(LoginAgentLabel.appLabel(bundleId: "com.pengjuan.docket") == "com.pengjuan.docket.app", "label: bundle id + .app")
        check(LoginAgentLabel.appLabel(bundleId: nil) == "com.pengjuan.docket.app", "label: nil 兜底")
        check(LoginAgentLabel.appLabel(bundleId: "") == "com.pengjuan.docket.app", "label: 空串兜底")
        check(LoginAgentLabel.tickLabel(bundleId: "com.pengjuan.docket") == "com.pengjuan.docket.tick", "tick label")
        check(LoginAgentLabel.appLabel(bundleId: "com.pengjuan.docket") != "com.pengjuan.docket).app", "label 不再带右括号")
        check(LoginAgentLabel.legacyAppLabels.contains("com.pengjuan.docket).app"), "legacy label 已登记")
        check(!LoginAgentLabel.legacyAppLabels.contains(LoginAgentLabel.appLabel(bundleId: "com.pengjuan.docket")), "legacy 与新 label 不重叠")

        // 2) ReminderPlanner 规则
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let h: TimeInterval = 3600
        let tasks: [DocketTask] = [
            makeTask(id: "due1h", due: now.addingTimeInterval(-1 * h)),
            makeTask(id: "due30h", due: now.addingTimeInterval(-30 * h)),      // 超出 24h 窗口
            makeTask(id: "future", due: now.addingTimeInterval(1 * h)),
            makeTask(id: "notime", due: nil),
            makeTask(id: "running", due: now.addingTimeInterval(-1 * h), status: .running),
            makeTask(id: "done", due: now.addingTimeInterval(-1 * h), status: .done),
            makeTask(id: "failed", due: now.addingTimeInterval(-1 * h), status: .failed),
            makeTask(id: "agent", kind: .agent, due: now.addingTimeInterval(-2 * h), priority: 1),
            makeTask(id: "already", due: now.addingTimeInterval(-1 * h)),
        ]
        let alreadyKey = ReminderPlanner.key(taskId: "already", dueAt: now.addingTimeInterval(-1 * h))
        let got = ReminderPlanner.dueReminders(tasks: tasks, now: now, notifiedKeys: [alreadyKey])
        let ids = got.map(\.taskId)
        check(ids == ["agent", "due1h"], "只提醒窗口内未提醒的 pending/due，且按到期先后排序（实际：\(ids)）")
        check(got.first(where: { $0.taskId == "agent" })?.isAgent == true, "agent 任务标记 isAgent")
        check(got.first(where: { $0.taskId == "due1h" })?.isAgent == false, "remind 任务 isAgent=false")
        check(got.first(where: { $0.taskId == "agent" })?.priority == 1, "priority 透传")

        // 已全部提醒过 → 不再重复
        let allKeys = Set(tasks.compactMap { t -> String? in t.dueAt.map { ReminderPlanner.key(taskId: t.id, dueAt: $0) } })
        check(ReminderPlanner.dueReminders(tasks: tasks, now: now, notifiedKeys: allKeys).isEmpty, "同到期时间只提醒一次")

        // 顺延 30 分钟后：key 变化，新到期时间到点后会再提醒
        let deferredDue = now.addingTimeInterval(-1 * h + 30 * 60)
        let deferred = [makeTask(id: "due1h", due: deferredDue)]
        let oldKey = ReminderPlanner.key(taskId: "due1h", dueAt: now.addingTimeInterval(-1 * h))
        check(ReminderPlanner.key(taskId: "due1h", dueAt: deferredDue) != oldKey, "顺延/改期产生新 key")
        check(ReminderPlanner.dueReminders(tasks: deferred, now: now, notifiedKeys: [oldKey]).count == 1, "顺延后新到期仍会提醒")

        // 30h 窗口边界：正好 24h 内提醒，超过不提醒
        let edgeIn = [makeTask(id: "in", due: now.addingTimeInterval(-24 * h))]
        let edgeOut = [makeTask(id: "out", due: now.addingTimeInterval(-24 * h - 1))]
        check(ReminderPlanner.dueReminders(tasks: edgeIn, now: now, notifiedKeys: []).count == 1, "24h 边界内提醒")
        check(ReminderPlanner.dueReminders(tasks: edgeOut, now: now, notifiedKeys: []).isEmpty, "超过 24h 不补弹")

        // 裁剪：只保留仍存在的 (taskId, dueAt) 键
        let pruned = ReminderPlanner.pruned(["gone|1", alreadyKey, "already|999"], keeping: tasks)
        check(pruned == [alreadyKey], "pruned 只保留当前任务现存键")

        print("PASS \(pass)  FAIL \(fail)")
        exit(fail == 0 ? 0 : 1)
    }
}