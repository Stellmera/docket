import Foundation

/// 界面右键「循环」菜单的既定四档（v0.7）：不循环 / 每天 / 每周 / 每月。
/// 规则字段完全沿用 `NaturalRecurrence`（与自然语言时间解析同一套 JSON），
/// 周几取任务到期日所在星期、几号取到期日的日；引擎在任务完成时生成下一期。
public enum RecurrencePreset: String, CaseIterable, Sendable {
    case none
    case daily
    case weekly
    case monthly

    private static let weekdayCodes = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    /// 「周一…周日」：Calendar 的 weekday 1=周日…7=周六。
    public static func weekdayCode(for date: Date, calendar: Calendar = .current) -> String {
        let wd = calendar.component(.weekday, from: date) // 1=Sun
        let mondayBased = (wd + 5) % 7 // 0=Mon
        return weekdayCodes[mondayBased]
    }

    public static func weekdayLabel(for date: Date, calendar: Calendar = .current) -> String {
        let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let wd = calendar.component(.weekday, from: date)
        return names[(wd + 5) % 7]
    }

    /// 菜单项标题（根据任务到期日生成「每周三」「每月26日」）。
    public func menuTitle(dueAt: Date?, calendar: Calendar = .current) -> String {
        switch self {
        case .none: return "不循环"
        case .daily: return "每天"
        case .weekly:
            guard let dueAt else { return "每周" }
            return "每\(Self.weekdayLabel(for: dueAt, calendar: calendar))"
        case .monthly:
            guard let dueAt else { return "每月" }
            return "每月\(calendar.component(.day, from: dueAt))日"
        }
    }

    /// 由任务当前规则反推是四档中的哪一档；更复杂的规则（每 2 周/多天）返回 nil（菜单里都不打勾）。
    public static func from(task: DocketTask, calendar: Calendar = .current) -> RecurrencePreset? {
        guard let raw = task.recurrence, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let rec = try? JSONDecoder().decode(NaturalRecurrence.self, from: data) else {
            return .none
        }
        guard rec.interval == 1 else { return nil }
        switch rec.freq {
        case "daily": return .daily
        case "weekly":
            guard let due = task.dueAt else { return .weekly }
            let expected = weekdayCode(for: due, calendar: calendar)
            let days = rec.byweekday ?? []
            return days == [expected] ? .weekly : nil
        case "monthly":
            guard let due = task.dueAt else { return .monthly }
            let expected = calendar.component(.day, from: due)
            return rec.bymonthday == [expected] ? .monthly : nil
        default: return nil
        }
    }

    /// 生成规则；不循环或无到期日返回 nil。
    public func makeRecurrence(dueAt: Date?, calendar: Calendar = .current) -> NaturalRecurrence? {
        switch self {
        case .none: return nil
        case .daily:
            return NaturalRecurrence(freq: "daily", interval: 1)
        case .weekly:
            guard let dueAt else { return nil }
            return NaturalRecurrence(freq: "weekly", interval: 1,
                                     byweekday: [Self.weekdayCode(for: dueAt, calendar: calendar)])
        case .monthly:
            guard let dueAt else { return nil }
            return NaturalRecurrence(freq: "monthly", interval: 1,
                                     bymonthday: [calendar.component(.day, from: dueAt)], overflow: "skip")
        }
    }

    /// 给详情浮层 / 通知用的人话摘要。
    public static func summary(for task: DocketTask, calendar: Calendar = .current) -> String? {
        guard let raw = task.recurrence, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let rec = try? JSONDecoder().decode(NaturalRecurrence.self, from: data) else { return nil }
        let every = rec.interval > 1 ? "每\(rec.interval)\(rec.freq == "weekly" ? "周" : rec.freq == "daily" ? "天" : "个月")" : ""
        switch rec.freq {
        case "daily": return "循环：每天"
        case "weekly":
            let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            let days = (rec.byweekday ?? []).compactMap { weekdayCodes.firstIndex(of: $0.lowercased()) }.map { names[$0] }
            return "循环：" + (rec.interval > 1 ? "每\(rec.interval)周" : "") + (days.isEmpty ? "每周" : days.joined(separator: "、"))
        case "monthly":
            let days = (rec.bymonthday ?? []).map { "\($0)日" }.joined(separator: "、")
            return "循环：" + (rec.interval > 1 ? "每\(rec.interval)个月" : "每月") + (days.isEmpty ? "" : " \(days)")
        default:
            return every.isEmpty ? nil : "循环：\(every)"
        }
    }

    /// 编码成落库 JSON（与自然语言解析同格式：sortedKeys）。
    public static func encode(_ rec: NaturalRecurrence) -> String? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(rec) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
