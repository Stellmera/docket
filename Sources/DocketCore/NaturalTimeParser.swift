import Foundation

/// 自然语言时间解析（D2 契约，见 docs/自然语言时间解析规则与用例.md）。
/// 纯 Foundation，不依赖外部库；所有日期按传入时区解析，输出 UTC ISO8601。
public struct NaturalRecurrence: Codable, Equatable, Sendable {
    public var freq: String
    public var interval: Int
    public var byweekday: [String]?
    public var bymonthday: [Int]?
    public var count: Int?
    public var until: String?
    public var overflow: String?

    public init(freq: String, interval: Int = 1, byweekday: [String]? = nil,
                bymonthday: [Int]? = nil, count: Int? = nil, until: String? = nil,
                overflow: String? = nil) {
        self.freq = freq
        self.interval = interval
        self.byweekday = byweekday
        self.bymonthday = bymonthday
        self.count = count
        self.until = until
        self.overflow = overflow
    }
}

public struct NaturalTimeResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let matched: String
    /// 去掉已识别时间短语后的剩余文本（v0.7：用于任务标题去重）；无剩余 / 未识别时为 nil。
    public let remainder: String?
    public let dueLocal: String?
    public let dueAt: String?
    public let recurrence: NaturalRecurrence?
    public let recurrenceMode: String?
    public let rolled: Bool
    public let warnings: [String]
    public let occurrenceKey: String?
    public let error: String?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case ok, matched, remainder, dueLocal = "due_local", dueAt = "due_at"
        case recurrence, recurrenceMode = "recurrence_mode", rolled, warnings
        case occurrenceKey = "occurrence_key", error, message
    }
}

public struct NaturalTimeParser {
    private static let numPattern = "(?:[0-9]{1,4}|[零〇一二两三四五六七八九十百廿]+)"
    private static let weekdayChar = "[一二三四五六日天1-7]"
    private static let weekdayList = "\(weekdayChar)(?:[、,，和及]?\(weekdayChar))*"

    private enum Period: String {
        case dawn = "凌晨"
        case morning = "上午"
        case noon = "中午"
        case afternoon = "下午"
        case dusk = "傍晚"
        case evening = "晚上"
        case midnight = "午夜"

        var defaultHour: Int {
            switch self {
            case .dawn: return 2
            case .morning: return 9
            case .noon: return 12
            case .afternoon: return 15
            case .dusk: return 18
            case .evening: return 20
            case .midnight: return 0
            }
        }
    }

    private struct Parsed {
        var recurrence: NaturalRecurrence?
        var recurrenceMode: String?
        var todayExplicit = false
        var thisWeekExplicit = false
        var dayOffset: Int?
        var exactYMD: (Int, Int, Int)?
        var monthDay: (Int, Int)?
        var nextMonthDay: Int?
        var nextWeekWeekday: Int?
        var thisWeekWeekday: Int?
        var bareWeekday: Int?
        var relativeDays: Int?
        var relativeWeeks: Int?
        var relativeMinutes: Int?
        var relativeHours: Int?
        var period: Period?
        var clock: (Int, Int)?
        var hasExplicitTime: Bool { clock != nil || period != nil }
    }

    public static func parse(_ raw: String, now: Date = Date(), timeZone: TimeZone = .current,
                             defaultTime: String? = nil) -> NaturalTimeResult {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if original.isEmpty {
            return failure(original, error: "no_time", message: "没有识别到时间；将按无时间待办处理")
        }

        var text = normalizeFullWidth(original)

        if let unsupported = unsupportedReason(in: text, original: original) {
            return failure(original, error: unsupported.0, message: unsupported.1)
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let nowComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let today = cal.startOfDay(for: now)
        let defaultHM = parseDefaultTime(defaultTime ?? ProcessInfo.processInfo.environment["DOCKET_DEFAULT_TIME"])

        var p = Parsed()
        var invalid: String?

        // ② 周期词（先抽，避免把「每周一上午十点」的上午当单次）
        if let rec = extractRecurrence(&text, p: &p, now: now, cal: cal, original: original) {
            p.recurrence = rec.recurrence
            p.recurrenceMode = rec.mode
            if rec.invalid { invalid = "invalid_time" }
        }
        if p.recurrenceMode == "completion" {
            text = replaceFirst("完成后", with: "", in: text)
            p.recurrenceMode = "completion"
        } else if original.contains("完成后") && p.recurrence != nil {
            p.recurrenceMode = "completion"
        }
        text = text.replacingOccurrences(of: "[（）()]", with: "", options: .regularExpression)

        // ③ 结束条件
        if p.recurrence != nil {
            if let c = extractFirst("共\\s*(\(numPattern))\\s*次", in: &text), let n = parseNumber(c) {
                if !(1...999).contains(n) { invalid = "invalid_time" }
                p.recurrence?.count = n
            }
            if let u = extractUntil(&text, now: now, cal: cal) {
                if u.bad { invalid = "invalid_time" }
                p.recurrence?.until = u.value
            }
        }

        // ④ 相对时长（先于日期，避免「3天后」被当成绝对日期）
        extractRelative(&text, p: &p)

        // ⑤ 日期短语
        extractDate(&text, p: &p, now: now, cal: cal)

        // ⑥ 时段词
        extractPeriod(&text, p: &p)

        // ⑦ 时间点
        if let clock = extractClock(&text, p: &p) {
            if clock.invalid { invalid = "invalid_time" }
            p.clock = clock.value
        }

        if invalid != nil {
            return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查")
        }

        // 没有任何时间线索
        if p.recurrence == nil && !p.hasExplicitTime && p.todayExplicit == false &&
            p.thisWeekExplicit == false && p.dayOffset == nil && p.exactYMD == nil &&
            p.monthDay == nil && p.nextMonthDay == nil && p.nextWeekWeekday == nil &&
            p.thisWeekWeekday == nil && p.bareWeekday == nil &&
            p.relativeDays == nil && p.relativeWeeks == nil &&
            p.relativeMinutes == nil && p.relativeHours == nil {
            return failure(original, error: "no_time", message: "没有识别到时间；将按无时间待办处理")
        }

        // 计算时间点（时段 + 时钟）
        var warnings = Set<String>()
        var timeHM: (Int, Int) = defaultHM
        var explicitClock = false
        if let period = p.period {
            if p.clock == nil {
                timeHM = (period.defaultHour, 0)
                warnings.insert("assumed_period_time")
            } else if let clock = p.clock {
                explicitClock = true
                switch period {
                case .dawn:
                    if clock.0 > 12 { return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查") }
                    timeHM = (clock.0 == 12 ? 0 : clock.0, clock.1)
                case .morning:
                    if clock.0 > 12 { return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查") }
                    timeHM = (clock.0, clock.1)
                case .noon:
                    if clock.0 > 12 { return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查") }
                    timeHM = (clock.0 <= 6 ? clock.0 + 12 : clock.0, clock.1)
                case .afternoon, .dusk, .evening:
                    if clock.0 > 23 { return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查") }
                    if clock.0 == 12 {
                        warnings.insert("ambiguous")
                        timeHM = (12, clock.1)
                    } else if clock.0 >= 1 && clock.0 <= 11 {
                        timeHM = (clock.0 + 12, clock.1)
                    } else {
                        timeHM = (clock.0, clock.1)
                    }
                case .midnight:
                    if clock.0 == 12 || clock.0 == 0 {
                        timeHM = (0, clock.1)
                    } else {
                        return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查")
                    }
                }
            }
        } else if let clock = p.clock {
            explicitClock = true
            timeHM = clock
        }

        // 周期任务
        if var rec = p.recurrence {
            let due = firstRecurrenceDate(rec, timeHM: timeHM, now: now, cal: cal, today: today)
            guard let due else {
                return failure(original, error: "invalid_time", message: "找不到符合规则的下一次时间，请检查规则或结束条件")
            }
            if let until = rec.until, let untilDate = parseLocalDate(until, endOfDay: true, cal: cal), due > untilDate {
                return failure(original, error: "invalid_time", message: "结束日期早于第一次触发时间，请检查")
            }
            if rec.overflow == nil && rec.freq == "monthly" {
                rec.overflow = "skip"
            }
            let key = localDateKey(due, cal: cal)
            var result = success(original, remainder: cleanRemainder(text), due: due, recurrence: rec, mode: p.recurrenceMode ?? "due",
                                 warnings: warnings.sorted(), rolled: false, key: key, timeZone: timeZone)
            // 递归的 assumed/ambiguous 同样有效
            _ = result
            return result
        }

        // 相对分钟 / 小时：保留当前时刻（秒归零）
        if let minutes = p.relativeMinutes {
            guard (1...10080).contains(minutes) else {
                return failure(original, error: "invalid_time", message: "时间跨度超出范围，请缩短到 7 天内")
            }
            guard let due = cal.date(byAdding: .minute, value: minutes, to: now) else {
                return failure(original, error: "invalid_time", message: "时间计算失败")
            }
            let dueZero = zeroSeconds(due, cal: cal)
            return success(original, remainder: cleanRemainder(text), due: dueZero, recurrence: nil, mode: nil, warnings: warnings.sorted(), rolled: false,
                           key: localDateKey(dueZero, cal: cal), timeZone: timeZone)
        }
        if let hours = p.relativeHours {
            guard (1...720).contains(hours) else {
                return failure(original, error: "invalid_time", message: "时间跨度超出范围，请缩短到 30 天内")
            }
            guard let due = cal.date(byAdding: .hour, value: hours, to: now) else {
                return failure(original, error: "invalid_time", message: "时间计算失败")
            }
            let dueZero = zeroSeconds(due, cal: cal)
            return success(original, remainder: cleanRemainder(text), due: dueZero, recurrence: nil, mode: nil, warnings: warnings.sorted(), rolled: false,
                           key: localDateKey(dueZero, cal: cal), timeZone: timeZone)
        }

        // 相对天 / 周
        if let days = p.relativeDays ?? p.relativeWeeks.map({ $0 * 7 }) {
            guard (1...365).contains(days) else {
                return failure(original, error: "invalid_time", message: "时间跨度超出范围，请缩短到 365 天内")
            }
            var due: Date?
            if p.hasExplicitTime {
                if let base = cal.date(byAdding: .day, value: days, to: today) {
                    due = atTime(base, timeHM, cal: cal)
                }
            } else {
                if let base = cal.date(byAdding: .day, value: days, to: now) {
                    due = zeroSeconds(base, cal: cal)
                }
            }
            guard let due else {
                return failure(original, error: "invalid_time", message: "时间计算失败")
            }
            return success(original, remainder: cleanRemainder(text), due: due, recurrence: nil, mode: nil, warnings: warnings.sorted(), rolled: false,
                           key: localDateKey(due, cal: cal), timeZone: timeZone)
        }

        // 日期 + 时间
        var due: Date?
        var rolled = false
        var error: (String, String)?

        if let exact = p.exactYMD {
            guard let d = makeDate(year: exact.0, month: exact.1, day: exact.2, hour: timeHM.0, minute: timeHM.1, cal: cal) else {
                return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查")
            }
            if d <= now {
                error = ("time_in_past", "这个时间已经过了，请改成之后的时间")
            }
            due = d
        } else if let md = p.monthDay {
            guard let d = resolveMonthDay(md.0, md.1, timeHM: timeHM, now: now, cal: cal) else {
                return failure(original, error: "invalid_time", message: "这个日期或时间不存在，请检查")
            }
            due = d
        } else if let nd = p.nextMonthDay {
            guard let d = resolveNextMonthDay(nd, timeHM: timeHM, now: now, cal: cal) else {
                return failure(original, error: "invalid_time", message: "下个月没有这个日期，请换一个日期")
            }
            due = d
        } else if let wd = p.nextWeekWeekday {
            let monday = mondayOfWeek(today, cal: cal)
            guard let nextMonday = cal.date(byAdding: .day, value: 7, to: monday),
                  let d0 = cal.date(byAdding: .day, value: wd, to: nextMonday) else {
                return failure(original, error: "invalid_time", message: "日期计算失败")
            }
            due = atTime(d0, timeHM, cal: cal)
        } else if let wd = p.thisWeekWeekday {
            let monday = mondayOfWeek(today, cal: cal)
            guard let d0 = cal.date(byAdding: .day, value: wd, to: monday) else {
                return failure(original, error: "invalid_time", message: "日期计算失败")
            }
            let d = atTime(d0, timeHM, cal: cal)
            if d <= now {
                error = ("time_in_past", "这个时间已经过了，请改成明天或之后的日期")
            }
            due = d
        } else if let wd = p.bareWeekday {
            let monday = mondayOfWeek(today, cal: cal)
            guard let d0 = cal.date(byAdding: .day, value: wd, to: monday) else {
                return failure(original, error: "invalid_time", message: "日期计算失败")
            }
            var d = atTime(d0, timeHM, cal: cal)
            if d <= now {
                guard let next = cal.date(byAdding: .day, value: 7, to: d) else {
                    return failure(original, error: "invalid_time", message: "日期计算失败")
                }
                d = next
            }
            due = d
        } else if p.todayExplicit {
            let d = atTime(today, timeHM, cal: cal)
            if d <= now {
                error = ("time_in_past", "这个时间已经过了，请改成明天或之后的日期")
            }
            due = d
        } else if let offset = p.dayOffset {
            guard let d0 = cal.date(byAdding: .day, value: offset, to: today) else {
                return failure(original, error: "invalid_time", message: "日期计算失败")
            }
            due = atTime(d0, timeHM, cal: cal)
        } else if p.hasExplicitTime {
            // 只有时间，没有日期
            if p.period == .midnight && p.clock == nil {
                guard let d0 = cal.date(byAdding: .day, value: 1, to: today) else {
                    return failure(original, error: "invalid_time", message: "日期计算失败")
                }
                due = atTime(d0, (0, 0), cal: cal)
            } else if let clock = p.clock, p.period == .midnight, clock.0 == 12 {
                guard let d0 = cal.date(byAdding: .day, value: 1, to: today) else {
                    return failure(original, error: "invalid_time", message: "日期计算失败")
                }
                due = atTime(d0, (0, clock.1), cal: cal)
            } else {
                var d = atTime(today, timeHM, cal: cal)
                if d <= now {
                    guard let next = cal.date(byAdding: .day, value: 1, to: d) else {
                        return failure(original, error: "invalid_time", message: "日期计算失败")
                    }
                    d = next
                    rolled = true
                }
                due = d
            }
        }

        if let error {
            return failure(original, error: error.0, message: error.1)
        }
        guard let due else {
            return failure(original, error: "no_time", message: "没有识别到时间；将按无时间待办处理")
        }
        if rolled { warnings.insert("rolled") }
        let sortedWarnings = sortWarnings(warnings)
        return success(original, remainder: cleanRemainder(text), due: due, recurrence: nil, mode: nil, warnings: sortedWarnings, rolled: rolled,
                       key: localDateKey(due, cal: cal), timeZone: timeZone)
    }

    // MARK: - Recurrence extraction

    private static func extractRecurrence(_ text: inout String, p: inout Parsed, now: Date, cal: Calendar,
                                          original: String) -> (recurrence: NaturalRecurrence, mode: String, invalid: Bool)? {
        // 每月第 N 个周 X / 工作日 / 农历等已在 unsupported 拦截。
        if let m = firstMatch("每\\s*(\(numPattern))?\\s*(?:周|星期|礼拜)\\s*(?:周|星期|礼拜)?\\s*(\(weekdayList))?", in: text),
           let full = group(m, 0, text) {
            let intervalText = group(m, 1, text)
            let wdText = group(m, 2, text)
            let interval = intervalText.flatMap(parseNumber) ?? 1
            var days = wdText.map(parseWeekdayList) ?? [mondayIndex(now, cal: cal)]
            if days.isEmpty { days = [mondayIndex(now, cal: cal)] }
            days.sort()
            text = replaceNSRange(text, m.range)
            if !(1...52).contains(interval) { return (NaturalRecurrence(freq: "weekly"), "due", true) }
            return (NaturalRecurrence(freq: "weekly", interval: interval, byweekday: days.map(weekdayCode)),
                    original.contains("完成后") ? "completion" : "due", false)
        }
        if let m = firstMatch("每\\s*(\(numPattern))?\\s*(?:天|日)", in: text), let full = group(m, 0, text) {
            _ = full
            let interval = group(m, 1, text).flatMap(parseNumber) ?? 1
            text = replaceNSRange(text, m.range)
            if !(1...365).contains(interval) { return (NaturalRecurrence(freq: "daily"), "due", true) }
            return (NaturalRecurrence(freq: "daily", interval: interval),
                    original.contains("完成后") ? "completion" : "due", false)
        }
        let monthDayList = "(?:\(numPattern)(?:[、,，和及]\\s*\(numPattern))*)"
        if let m = firstMatch("每\\s*(\(numPattern))?\\s*月\\s*(\(monthDayList))?\\s*(?:号|日)?", in: text) {
            let interval = group(m, 1, text).flatMap(parseNumber) ?? 1
            let dayText = group(m, 2, text)
            var days: [Int] = []
            if let dayText {
                let re = try? NSRegularExpression(pattern: numPattern)
                let ns = dayText as NSString
                re?.enumerateMatches(in: dayText, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
                    if let match, let n = parseNumber(ns.substring(with: match.range)) { days.append(n) }
                }
            }
            if days.isEmpty { days = [cal.component(.day, from: now)] }
            text = replaceNSRange(text, m.range)
            if !(1...12).contains(interval) || days.contains(where: { !(1...31).contains($0) }) {
                return (NaturalRecurrence(freq: "monthly"), "due", true)
            }
            return (NaturalRecurrence(freq: "monthly", interval: interval, bymonthday: days),
                    original.contains("完成后") ? "completion" : "due", false)
        }
        return nil
    }

    private static func extractUntil(_ text: inout String, now: Date, cal: Calendar) -> (value: String, bad: Bool)? {
        if let m = firstMatch("到\\s*(\\d{4})\\s*[-年]\\s*(\\d{1,2})\\s*[-月]\\s*(\\d{1,2})\\s*日?", in: text),
           let y = group(m, 1, text).flatMap({ Int($0) }),
           let mo = group(m, 2, text).flatMap({ Int($0) }),
           let d = group(m, 3, text).flatMap({ Int($0) }) {
            text = replaceNSRange(text, m.range)
            guard makeDate(year: y, month: mo, day: d, hour: 0, minute: 0, cal: cal) != nil else { return ("", true) }
            return (String(format: "%04d-%02d-%02d", y, mo, d), false)
        }
        if let m = firstMatch("到\\s*(\(numPattern))\\s*月\\s*(\(numPattern))\\s*(?:日|号)?", in: text),
           let mo = group(m, 1, text).flatMap(parseNumber),
           let d = group(m, 2, text).flatMap(parseNumber) {
            let y = cal.component(.year, from: now)
            text = replaceNSRange(text, m.range)
            guard makeDate(year: y, month: mo, day: d, hour: 0, minute: 0, cal: cal) != nil else { return ("", true) }
            return (String(format: "%04d-%02d-%02d", y, mo, d), false)
        }
        return nil
    }

    // MARK: - Date / time extraction

    private static func extractRelative(_ text: inout String, p: inout Parsed) {
        if text.contains("半小时后") {
            text = text.replacingOccurrences(of: "半小时后", with: "")
            p.relativeMinutes = 30
            return
        }
        if let m = firstMatch("(\(numPattern))\\s*分钟(?:后|之后)", in: text),
           let n = group(m, 1, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.relativeMinutes = n
            return
        }
        if let m = firstMatch("(\(numPattern))\\s*小时(?:后|之后)", in: text),
           let n = group(m, 1, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.relativeHours = n
            return
        }
        if let m = firstMatch("(\(numPattern))\\s*天(?:后|之后)", in: text),
           let n = group(m, 1, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.relativeDays = n
            return
        }
        if let m = firstMatch("(\(numPattern))\\s*周(?:后|之后)", in: text),
           let n = group(m, 1, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.relativeWeeks = n
        }
    }

    private static func extractDate(_ text: inout String, p: inout Parsed, now: Date, cal: Calendar) {
        // 2027-01-01 / 2027年1月1日
        if let m = firstMatch("(\\d{4})\\s*[-年]\\s*(\\d{1,2})\\s*[-月]\\s*(\\d{1,2})\\s*日?", in: text),
           let y = group(m, 1, text).flatMap({ Int($0) }),
           let mo = group(m, 2, text).flatMap({ Int($0) }),
           let d = group(m, 3, text).flatMap({ Int($0) }) {
            text = replaceNSRange(text, m.range)
            p.exactYMD = (y, mo, d)
            return
        }
        // 下个月 / 下月 X 号
        if let m = firstMatch("下(?:个)?月\\s*(\(numPattern))\\s*(?:号|日)", in: text),
           let d = group(m, 1, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.nextMonthDay = d
            return
        }
        // X月X日 / X月X号
        if let m = firstMatch("(\(numPattern))\\s*月\\s*(\(numPattern))\\s*(?:日|号)", in: text),
           let mo = group(m, 1, text).flatMap(parseNumber),
           let d = group(m, 2, text).flatMap(parseNumber) {
            text = replaceNSRange(text, m.range)
            p.monthDay = (mo, d)
            return
        }
        // 裸「X号」（无月份，如「4号下午联系…」）：取最近的未来该日；
        // 本月该日已过则进下月，目标月没有这一天（如 31 号遇小月）则继续向后找。
        // 负向后缀排除「4号线 / 3号楼 / 2单元 / 502室 / 4号文件」等编号用法。
        if let m = firstMatch("(\(numPattern))\\s*号(?!\\s*(?:线|楼|栋|单元|室|文件))", in: text),
           let d = group(m, 1, text).flatMap(parseNumber), (1...31).contains(d) {
            let todayStart = cal.startOfDay(for: now)
            let ym = cal.dateComponents([.year, .month], from: todayStart)
            if let firstOfMonth = cal.date(from: ym) {
                for offset in 0..<12 {
                    guard let monthDate = cal.date(byAdding: .month, value: offset, to: firstOfMonth) else { break }
                    let mc = cal.dateComponents([.year, .month], from: monthDate)
                    // makeDate 严格校验日是否存在（Calendar.date(from:) 会把超界日滚动到下月）。
                    if let candidate = makeDate(year: mc.year!, month: mc.month!, day: d,
                                                hour: 0, minute: 0, cal: cal),
                       cal.startOfDay(for: candidate) >= todayStart {
                        text = replaceNSRange(text, m.range)
                        p.exactYMD = (mc.year!, mc.month!, d)
                        return
                    }
                }
            }
        }
        // 下周X / 下星期X
        if let m = firstMatch("下(?:周|星期|礼拜)\\s*(\(weekdayChar))", in: text),
           let wd = group(m, 1, text).flatMap(parseWeekday) {
            text = replaceNSRange(text, m.range)
            p.nextWeekWeekday = wd
            return
        }
        // 本周X / 这周X
        if let m = firstMatch("(?:本|这)(?:周|星期|礼拜)\\s*(\(weekdayChar))", in: text),
           let wd = group(m, 1, text).flatMap(parseWeekday) {
            text = replaceNSRange(text, m.range)
            p.thisWeekWeekday = wd
            p.thisWeekExplicit = true
            return
        }
        // 大后天 / 后天 / 明天 / 今天
        if let m = firstMatch("大后天", in: text) {
            text = replaceNSRange(text, m.range)
            p.dayOffset = 3
            return
        }
        if let m = firstMatch("后天", in: text) {
            text = replaceNSRange(text, m.range)
            p.dayOffset = 2
            return
        }
        if let m = firstMatch("明天|明日", in: text) {
            text = replaceNSRange(text, m.range)
            p.dayOffset = 1
            return
        }
        if let m = firstMatch("今天|今日", in: text) {
            text = replaceNSRange(text, m.range)
            p.todayExplicit = true
            return
        }
        // 单独周X / 星期X / 礼拜X
        if let m = firstMatch("(?:周|星期|礼拜)\\s*(\(weekdayChar))", in: text),
           let wd = group(m, 1, text).flatMap(parseWeekday) {
            text = replaceNSRange(text, m.range)
            p.bareWeekday = wd
        }
    }

    private static func extractPeriod(_ text: inout String, p: inout Parsed) {
        // 注意顺序：先长词后短词
        let pairs: [(String, Period)] = [
            ("凌晨", .dawn), ("早上", .morning), ("早晨", .morning), ("清晨", .morning),
            ("上午", .morning), ("中午", .noon), ("下午", .afternoon), ("傍晚", .dusk),
            ("晚上", .evening), ("夜里", .evening), ("午夜", .midnight), ("半夜整", .midnight),
        ]
        for (word, period) in pairs {
            if let r = text.range(of: word) {
                text.removeSubrange(r)
                // 同义时段保留更具体者；先出现的优先（词表按长词/常用顺序）
                if p.period == nil { p.period = period }
                return
            }
        }
    }

    private static func extractClock(_ text: inout String, p: inout Parsed) -> (value: (Int, Int)?, invalid: Bool)? {
        // HH:mm(:ss)
        if let m = firstMatch("(\\d{1,2})\\s*:\\s*(\\d{1,2})(?:\\s*:\\s*\\d{1,2})?", in: text),
           let h = group(m, 1, text).flatMap({ Int($0) }),
           let mi = group(m, 2, text).flatMap({ Int($0) }) {
            text = replaceNSRange(text, m.range)
            if !(0...23).contains(h) || !(0...59).contains(mi) { return (nil, true) }
            return ((h, mi), false)
        }
        // X点 / X时 / X点半 / X点Y分
        if let m = firstMatch("(\(numPattern))\\s*(?:点|时)\\s*(?:(半)|(\(numPattern))\\s*分)?", in: text),
           let h = group(m, 1, text).flatMap(parseNumber) {
            let half = group(m, 2, text) != nil
            let minute = group(m, 3, text).flatMap(parseNumber) ?? (half ? 30 : 0)
            text = replaceNSRange(text, m.range)
            if !(0...23).contains(h) || !(0...59).contains(minute) { return (nil, true) }
            return ((h, minute), false)
        }
        return nil
    }

    // MARK: - Date resolution

    private static func firstRecurrenceDate(_ rec: NaturalRecurrence, timeHM: (Int, Int), now: Date,
                                            cal: Calendar, today: Date) -> Date? {
        let interval = max(1, rec.interval)
        switch rec.freq {
        case "daily":
            var candidate = atTime(today, timeHM, cal: cal)
            var guardCount = 0
            while candidate <= now && guardCount < 10000 {
                guard let next = cal.date(byAdding: .day, value: interval, to: candidate) else { return nil }
                candidate = next
                guardCount += 1
            }
            return candidate > now ? candidate : nil
        case "weekly":
            let weekdays = (rec.byweekday ?? []).compactMap(weekdayIndexFromCode)
            let targets = weekdays.isEmpty ? [mondayIndex(now, cal: cal)] : weekdays
            let monday = mondayOfWeek(today, cal: cal)
            for week in 0..<520 {
                for wd in targets.sorted() {
                    guard let day = cal.date(byAdding: .day, value: week * 7 + wd, to: monday) else { continue }
                    let candidate = atTime(day, timeHM, cal: cal)
                    if candidate > now { return candidate }
                }
            }
            return nil
        case "monthly":
            let days = (rec.bymonthday ?? []).filter { (1...31).contains($0) }.sorted()
            let targets = days.isEmpty ? [cal.component(.day, from: now)] : days
            let y0 = cal.component(.year, from: now)
            let m0 = cal.component(.month, from: now)
            for offset in 0..<240 {
                let monthIndex = (m0 - 1) + offset
                let y = y0 + monthIndex / 12
                let m = monthIndex % 12 + 1
                for d in targets {
                    guard let cand = makeDate(year: y, month: m, day: d, hour: timeHM.0, minute: timeHM.1, cal: cal) else { continue }
                    if cand > now { return cand }
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func resolveMonthDay(_ month: Int, _ day: Int, timeHM: (Int, Int), now: Date,
                                        cal: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let y0 = cal.component(.year, from: now)
        for offset in 0..<9 {
            let y = y0 + offset
            guard let cand = makeDate(year: y, month: month, day: day, hour: timeHM.0, minute: timeHM.1, cal: cal) else {
                continue
            }
            if cand > now { return cand }
        }
        return nil
    }

    private static func resolveNextMonthDay(_ day: Int, timeHM: (Int, Int), now: Date, cal: Calendar) -> Date? {
        guard (1...31).contains(day) else { return nil }
        let y = cal.component(.year, from: now)
        let m = cal.component(.month, from: now)
        let nextIndex = (y * 12 + (m - 1)) + 1
        let ny = nextIndex / 12
        let nm = nextIndex % 12 + 1
        return makeDate(year: ny, month: nm, day: day, hour: timeHM.0, minute: timeHM.1, cal: cal)
    }

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int,
                                 cal: Calendar) -> Date? {
        guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        comps.hour = hour; comps.minute = minute; comps.second = 0
        guard let d = cal.date(from: comps) else { return nil }
        let got = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        guard got.year == year, got.month == month, got.day == day, got.hour == hour, got.minute == minute else {
            return nil
        }
        return d
    }

    private static func atTime(_ day: Date, _ hm: (Int, Int), cal: Calendar) -> Date {
        let comps = cal.dateComponents([.year, .month, .day], from: day)
        return makeDate(year: comps.year!, month: comps.month!, day: comps.day!, hour: hm.0, minute: hm.1, cal: cal)!
    }

    private static func zeroSeconds(_ d: Date, cal: Calendar) -> Date {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return cal.date(from: c) ?? d
    }

    private static func mondayOfWeek(_ day: Date, cal: Calendar) -> Date {
        let start = cal.startOfDay(for: day)
        let wd = cal.component(.weekday, from: start) // 1=Sun ... 7=Sat
        let daysSinceMonday = (wd + 5) % 7
        return cal.date(byAdding: .day, value: -daysSinceMonday, to: start) ?? start
    }

    private static func mondayIndex(_ day: Date, cal: Calendar) -> Int {
        let wd = cal.component(.weekday, from: day)
        return (wd + 5) % 7
    }

    private static func weekdayCode(_ index: Int) -> String {
        ["mon", "tue", "wed", "thu", "fri", "sat", "sun"][max(0, min(6, index))]
    }

    private static func weekdayIndexFromCode(_ code: String) -> Int? {
        ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].firstIndex(of: code.lowercased())
    }

    private static func parseWeekday(_ token: String) -> Int? {
        switch token {
        case "一", "1": return 0
        case "二", "2": return 1
        case "三", "3": return 2
        case "四", "4": return 3
        case "五", "5": return 4
        case "六", "6": return 5
        case "日", "天", "7": return 6
        default: return nil
        }
    }

    private static func parseWeekdayList(_ token: String) -> [Int] {
        var out: [Int] = []
        for ch in token {
            let s = String(ch)
            if let d = parseWeekday(s), !out.contains(d) { out.append(d) }
        }
        return out
    }

    // MARK: - Output helpers

    private static func success(_ matched: String, remainder: String?, due: Date, recurrence: NaturalRecurrence?, mode: String?,
                                warnings: [String], rolled: Bool, key: String, timeZone: TimeZone) -> NaturalTimeResult {
        let localFmt = DateFormatter()
        localFmt.locale = Locale(identifier: "en_US_POSIX")
        localFmt.timeZone = timeZone
        localFmt.dateFormat = "yyyy-MM-dd HH:mm"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return NaturalTimeResult(
            ok: true, matched: matched,
            remainder: remainder,
            dueLocal: localFmt.string(from: due),
            dueAt: iso.string(from: due),
            recurrence: recurrence, recurrenceMode: recurrence == nil ? nil : mode,
            rolled: rolled, warnings: warnings, occurrenceKey: key,
            error: nil, message: nil
        )
    }

    private static func failure(_ matched: String, error: String, message: String) -> NaturalTimeResult {
        NaturalTimeResult(ok: false, matched: matched, remainder: nil, dueLocal: nil, dueAt: nil,
                          recurrence: nil, recurrenceMode: nil, rolled: false, warnings: [],
                          occurrenceKey: nil, error: error, message: message)
    }

    private static func sortWarnings(_ set: Set<String>) -> [String] {
        let order = ["assumed_period_time", "ambiguous", "rolled"]
        return order.filter { set.contains($0) } + set.subtracting(order).sorted()
    }

    private static func localDateKey(_ date: Date, cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private static func parseDefaultTime(_ text: String?) -> (Int, Int) {
        guard let text else { return (9, 0) }
        let parts = text.split(separator: ":")
        if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) {
            return (h, m)
        }
        return (9, 0)
    }

    /// 去掉时间短语后的标题残文清理（v0.7）：
    /// 1) 去首尾空白与标点；2) 压缩连续空白；3) 去掉行首落单的连接词（的/在/于/，）；
    /// 4) 行首是常见单字动词且后面还剩 ≥2 字时去掉动词（「开项目周会」→「项目周会」，「开会」保持）。
    static func cleanRemainder(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let junk = CharacterSet(charactersIn: " ,，。.、;；:：!！?？-—~～")
        t = t.trimmingCharacters(in: junk)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        while let first = t.first, "的在于是和跟".contains(first), t.count > 1 {
            t.removeFirst()
            t = t.trimmingCharacters(in: junk)
        }
        let verbs: [Character] = ["去","开","做","写","看","买","吃","打","约","见","交","改","查","找","问","修","洗","送","接","听","学"]
        if let first = t.first, verbs.contains(first), t.count >= 3 {
            t.removeFirst()
            t = t.trimmingCharacters(in: junk)
        }
        for two in ["参加", "准备", "处理", "安排", "整理"] where t.hasPrefix(two) && t.count >= 4 {
            t.removeFirst(2)
            t = t.trimmingCharacters(in: junk)
            break
        }
        return t.isEmpty ? nil : t
    }

    // MARK: - Unsupported / regex / number helpers

    private static func unsupportedReason(in text: String, original: String) -> (String, String)? {
        let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。.!！?？，,"))
        let exactUnsupported = ["月底", "月初", "改天", "过两天", "这两天", "有空时", "周末", "这周末",
                                "一会儿", "马上", "待会儿", "工作日", "农历", "春节前", "半夜", "睡前",
                                "下班前", "傍晚前", "下周", "下月", "下个月", "下星期", "下礼拜"]
        if exactUnsupported.contains(compact) {
            return ("unsupported", "暂不支持这个时间说法，请给出具体日期和时间（如 明天下午3点）")
        }
        let needles = ["月底", "月初", "改天", "过两天", "这两天", "有空时", "周末", "一会儿", "马上",
                       "待会儿", "农历", "春节前", "睡前", "下班前", "傍晚前"]
        for n in needles where text.contains(n) {
            return ("unsupported", "暂不支持这个时间说法，请给出具体日期和时间（如 明天下午3点）")
        }
        if text.contains("工作日") && !text.contains("每天") {
            return ("unsupported", "暂不支持工作日规则（一期不做节假日），请用每周几或具体日期")
        }
        if text.range(of: "每\\s*月\\s*第\\s*\(numPattern)\\s*个\\s*(?:周|星期|礼拜)", options: .regularExpression) != nil {
            return ("unsupported", "暂不支持每月第 N 个周几，请用每月X号或每周几")
        }
        if text.contains("半夜") && !text.contains("半夜整") {
            return ("unsupported", "「半夜」说法不确定，请写成具体时间（如 晚上11点）")
        }
        return nil
    }

    private static func normalizeFullWidth(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E {
                if let u = UnicodeScalar(scalar.value - 0xFEE0) { out.unicodeScalars.append(u) }
            } else if scalar.value == 0x3000 {
                out.append(" ")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func parseNumber(_ token: String) -> Int? {
        let t = token.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if let n = Int(t) { return n }
        let digits: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        var total = 0
        var current = 0
        var hasAny = false
        for ch in t {
            if ch == "廿" { total += 20; hasAny = true; continue }
            if let d = digits[ch] {
                current = d; hasAny = true; continue
            }
            if ch == "十" {
                if current == 0 { current = 1 }
                total += current * 10
                current = 0
                hasAny = true
                continue
            }
            if ch == "百" {
                if current == 0 { current = 1 }
                total += current * 100
                current = 0
                hasAny = true
                continue
            }
            return nil
        }
        if !hasAny { return nil }
        return total + current
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        return re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func replaceNSRange(_ text: String, _ range: NSRange, with replacement: String = "") -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    private static func group(_ m: NSTextCheckingResult, _ index: Int, _ text: String) -> String? {
        guard index < m.numberOfRanges else { return nil }
        let r = m.range(at: index)
        guard r.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: r)
    }

    private static func extractFirst(_ pattern: String, in text: inout String) -> String? {
        guard let m = firstMatch(pattern, in: text), let g = group(m, 1, text) else { return nil }
        text = replaceNSRange(text, m.range)
        return g
    }

    private static func replaceFirst(_ needle: String, with replacement: String, in text: String) -> String {
        guard let r = text.range(of: needle) else { return text }
        var out = text
        out.replaceSubrange(r, with: replacement)
        return out
    }

    private static func parseLocalDate(_ ymd: String, endOfDay: Bool, cal: Calendar) -> Date? {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return makeDate(year: y, month: m, day: d, hour: endOfDay ? 23 : 0, minute: endOfDay ? 59 : 0, cal: cal)
    }
}