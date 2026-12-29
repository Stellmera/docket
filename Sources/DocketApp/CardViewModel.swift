import AppKit
import DocketCore

/// 快速录入结果：error 非空表示拒绝；notice 是已创建后的时间解释提示。
struct QuickAddOutcome {
    let error: String?
    let notice: String?
}

/// 卡片界面的状态源。所有变更经 TaskStore 落库后 reload，
/// 再通过 onChange 通知控制器重建列表（数据量小，直接全量刷新）。
@MainActor
final class CardViewModel {
    /// 未完成区：pending / due / running / failed，按当前排序展示。
    private(set) var activeTasks: [DocketTask] = []
    /// 已完成历史区：done / skipped，按完成时间倒序。
    private(set) var completedTasks: [DocketTask] = []
    var onChange: (() -> Void)?

    let store: TaskStore
    private let sortKey = "Docket.sort.v1"

    /// v1.2 列表搜索/过滤与 v1.3 分组（本机持久，卡片与 CLI 共用同一过滤语义）。
    var searchQuery: String = "" { didSet { reload() } }
    var filterTag: String? { didSet { reload() } }
    var filterProject: String? { didSet { reload() } }
    var includeArchived: Bool = false { didSet { reload() } }
    var groupByProject: Bool {
        didSet {
            UserDefaults.standard.set(groupByProject, forKey: "Docket.groupByProject.v1")
            reload()
        }
    }

    /// 列表排序模式，持久化在本机。
    var sort: TaskSort {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: sortKey)
            reload()
        }
    }

    init(store: TaskStore) {
        self.store = store
        let raw = UserDefaults.standard.string(forKey: sortKey) ?? TaskSort.due.rawValue
        self.sort = TaskSort(rawValue: raw) ?? .due
        self.groupByProject = UserDefaults.standard.bool(forKey: "Docket.groupByProject.v1")
        reload()
    }

    var pendingCount: Int { activeTasks.count }
    var completedCount: Int { completedTasks.count }

    func reload() {
        let previousActive = activeTasks
        let previousCompleted = completedTasks
        do {
            let fetched = try store.filteredTasks(includeDone: false, sort: sort, includeArchived: includeArchived,
                                                  query: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : searchQuery,
                                                  tag: filterTag, project: filterProject)
            // v0.9.1：等人回答的任务置顶，其余保持当前排序。
            let waiting = fetched.filter { $0.status == .waitingHuman }
            // v1.0.1：待验收任务紧随等人回答之后置顶，方便人一眼处理。
            let review = fetched.filter { $0.status == .pendingReview }
            var rest = fetched.filter { $0.status != .waitingHuman && $0.status != .pendingReview }
            // v1.3：按项目分组（稳定排序：项目名升序，无项目沉底；等待/验收仍置顶）。
            if groupByProject {
                rest = rest.sorted { a, b in
                    let pa = a.project ?? "", pb = b.project ?? ""
                    if pa.isEmpty != pb.isEmpty { return !pa.isEmpty }
                    if pa != pb { return pa.localizedCompare(pb) == .orderedAscending }
                    return false
                }
            }
            var active = waiting + review + rest
            var completed: [DocketTask]
            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                completed = try store.completedTasks()
            } else {
                let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                completed = try store.completedTasks().filter { t in
                    [t.title, t.note ?? "", t.prompt ?? "", t.tags.joined(separator: " "), t.project ?? ""].joined(separator: "\n").lowercased().contains(q)
                }
            }
            // v0.9.2：给每张卡附最近一条事件，供气泡显示。
            func decorate(_ list: inout [DocketTask]) {
                for i in list.indices {
                    if let ev = try? store.latestEvent(taskId: list[i].id) {
                        list[i].latestEventKind = ev.kind
                        list[i].latestEventText = ev.text
                    }
                }
            }
            decorate(&active)
            decorate(&completed)
            activeTasks = active
            completedTasks = completed
        } catch {
            NSLog("Docket reload error: \(error.localizedDescription)")
            activeTasks = []
            completedTasks = []
        }
        if previousActive != activeTasks || previousCompleted != completedTasks {
            onChange?()
        }
    }

    /// 快速输入：支持「明天下午3点 开会」「开会 每周一上午十点」这类自然语言时间。
    /// 返回 error 时表示输入被拒绝（非法/已过/不支持），调用方在输入区提示并保留原文；
    /// 返回 notice 表示已创建但做了默认/顺延处理，需要让人看见。
    @discardableResult
    func add(title raw: String) -> QuickAddOutcome {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return QuickAddOutcome(error: nil, notice: nil) }

        let localFmt: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f
        }()
        func apply(_ parsed: NaturalTimeResult) -> (Date?, String?, String?, String?) {
            let due = parsed.dueLocal.flatMap { localFmt.date(from: $0) }
            var recRaw: String?
            if let rec = parsed.recurrence {
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys]
                if let data = try? enc.encode(rec) { recRaw = String(data: data, encoding: .utf8) }
            }
            return (due, recRaw, parsed.recurrenceMode, parsed.occurrenceKey)
        }

        // v1.3 模板：输入以 /模板id 开头，一键套用模板默认值；用户手输标题与显式时间优先。
        let template: TaskTemplate? = {
            guard trimmed.hasPrefix("/") else { return nil }
            let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
            let id = String(parts[0].dropFirst())
            return TaskTemplateStore.get(id)
        }()
        var working = trimmed
        if let template {
            let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
            working = parts.count > 1 ? parts[1] : ""
            if working.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return QuickAddOutcome(error: "套用模板 \(template.id) 时还需要写任务标题", notice: nil)
            }
        }
        // v1.3 一条话多任务：含分号/换行/依赖/标签/项目时走批量解析（原子预解析，有歧义不硬猜）。
        let looksBatch = working.contains("\n") || working.contains("；") || working.contains(";")
            || working.contains("#") || working.contains("项目:") || working.lowercased().contains("project:")
            || working.contains("完成后") || working.contains("做完后") || working.hasPrefix("先")
        if looksBatch {
            let parsed = QuickAddBatch.parse(working)
            if !parsed.errors.isEmpty {
                return QuickAddOutcome(error: "没建单：" + parsed.errors.joined(separator: "；"), notice: nil)
            }
            if !parsed.drafts.isEmpty {
                do {
                    var ids: [String] = []
                    for d in parsed.drafts {
                        let deps = d.dependsOnIndexes.compactMap { $0 < ids.count ? ids[$0] : nil }
                        let t = try store.add(title: d.title, note: template?.note, kind: template?.kind ?? .remind,
                                              dueAt: d.dueAt, prompt: template?.prompt, priority: template?.priority ?? 3,
                                              assignee: template?.assignee, recurrence: d.recurrence ?? template?.recurrence,
                                              recurrenceMode: d.recurrenceMode, occurrenceKey: d.occurrenceKey,
                                              acceptance: template?.acceptance,
                                              reviewRequired: template?.review ?? false,
                                              dependsOn: deps, tags: d.tags + (template?.tags ?? []),
                                              project: d.project ?? template?.project)
                        ids.append(t.id)
                    }
                    reload()
                    let warnCount = parsed.drafts.reduce(0) { $0 + $1.warnings.count }
                    let notice = warnCount > 0 ? "已创建 \(parsed.drafts.count) 条任务；部分时间有默认处理，可点开卡片核对。" : nil
                    return QuickAddOutcome(error: nil, notice: notice)
                } catch {
                    return QuickAddOutcome(error: "写入失败：\(error.localizedDescription)", notice: nil)
                }
            }
        }

        var title = template?.titlePrefix.map { working.hasPrefix($0) ? working : $0 + working } ?? working
        var dueAt: Date?
        var recurrenceRaw: String? = template?.recurrence
        var recurrenceMode: String?
        var occurrenceKey: String?
        var parsedWarnings: [String] = []
        var parsedDueLocal: String?

        // 先按空白/中文标点拆段，找出独立的自然语言时间片段（标题在前或在后都行）。
        let parts = working.split(whereSeparator: { $0.isWhitespace || ",，;；".contains($0) }).map(String.init)
        if parts.count > 1 {
            for (idx, part) in parts.enumerated() {
                let r = NaturalTimeParser.parse(part)
                if r.ok {
                    let (d, rec, mode, key) = apply(r)
                    dueAt = d; recurrenceRaw = rec; recurrenceMode = mode; occurrenceKey = key
                    parsedWarnings = r.warnings
                    parsedDueLocal = r.dueLocal
                    // 时间段剥离时间后的残文 + 其他段合并为标题（避免「下午处理X，找Y」只留「找Y」丢事项）。
                    var titlePieces: [String] = []
                    if let remainder = r.remainder, !remainder.isEmpty { titlePieces.append(remainder) }
                    let rest = parts.enumerated().filter { $0.offset != idx }.map { $0.element }.joined(separator: " ")
                    let restTitle = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !restTitle.isEmpty { titlePieces.append(restTitle) }
                    if !titlePieces.isEmpty {
                        title = titlePieces.joined(separator: " ")
                    } else {
                        title = template?.titlePrefix.map { working.hasPrefix($0) ? working : $0 + working } ?? working
                    }
                    break
                }
            }
        }
        if dueAt == nil && (recurrenceRaw == nil || template?.recurrence == recurrenceRaw) {
            let r = NaturalTimeParser.parse(working)
            if r.ok {
                let (d, rec, mode, key) = apply(r)
                dueAt = d; recurrenceRaw = rec; recurrenceMode = mode; occurrenceKey = key
                parsedWarnings = r.warnings
                parsedDueLocal = r.dueLocal
                // v0.7：时间短语从标题里剥离（「明天上午10点开项目周会」→「项目周会」）。
                if let remainder = r.remainder, !remainder.isEmpty {
                    title = template?.titlePrefix.map { remainder.hasPrefix($0) ? remainder : $0 + remainder } ?? remainder
                }
            } else if let err = r.error, err != "no_time" {
                return QuickAddOutcome(error: r.message ?? "时间无法识别，请换一种写法", notice: nil)
            }
            // no_time：按无时间待办处理，保持旧的快速录入行为
        }

        do {
            _ = try store.add(title: title, note: template?.note, kind: template?.kind ?? .remind,
                              dueAt: dueAt, prompt: template?.prompt, priority: template?.priority ?? 3,
                              assignee: template?.assignee, recurrence: recurrenceRaw,
                              recurrenceMode: recurrenceMode, occurrenceKey: occurrenceKey,
                              acceptance: template?.acceptance, reviewRequired: template?.review ?? false,
                              tags: template?.tags ?? [], project: template?.project)
            reload()
            let notice = makeNotice(parsedWarnings, dueLocal: parsedDueLocal)
            return QuickAddOutcome(error: nil, notice: notice)
        } catch {
            NSLog("Docket add error: \(error.localizedDescription)")
            return QuickAddOutcome(error: "写入失败：\(error.localizedDescription)", notice: nil)
        }
    }

    /// 把解析警告翻译成人话；不把机器码露给用户。
    private func makeNotice(_ warnings: [String], dueLocal: String?) -> String? {
        guard !warnings.isEmpty else { return nil }
        let hm = dueLocal?.split(separator: " ").last.map(String.init) ?? ""
        var parts: [String] = []
        if warnings.contains("assumed_period_time") {
            parts.append("没写具体时刻，已按时段默认 \(hm) 处理")
        }
        if warnings.contains("ambiguous") {
            parts.append("12 点按 \(hm) 处理")
        }
        if warnings.contains("rolled") {
            parts.append("今天的时间已过，已顺延到明天 \(hm)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "；") + "，可改。"
    }

    /// 未完成区圆圈：直接标记完成。
    func complete(id: String) {
        guard let task = activeTasks.first(where: { $0.id == id }) else { return }
        do {
            try store.setDone(id, done: task.status != .done, by: "manual")
            reload()
        } catch {
            NSLog("Docket toggle error: \(error.localizedDescription)")
        }
    }

    /// 已完成区圆圈/右键：重新打开。返回是否真正重开成功，供 UI 决定是否提示成功。
    @discardableResult
    func reopen(id: String) -> Bool {
        guard completedTasks.contains(where: { $0.id == id }) else { return false }
        do {
            try store.reopen(id: id)
            reload()
            return activeTasks.contains(where: { $0.id == id })
        } catch {
            NSLog("Docket reopen error: \(error.localizedDescription)")
            return false
        }
    }

    func setPriority(id: String, priority: Int) {
        do {
            try store.setPriority(id, priority: priority)
            reload()
        } catch {
            NSLog("Docket setPriority error: \(error.localizedDescription)")
        }
    }

    func deferTask(id: String, by interval: TimeInterval) {
        do {
            _ = try store.deferTask(id, by: interval)
            reload()
        } catch {
            NSLog("Docket defer error: \(error.localizedDescription)")
        }
    }

    func delete(id: String) {
        do {
            try store.remove(id: id)
            reload()
        } catch {
            NSLog("Docket delete error: \(error.localizedDescription)")
        }
    }

    // MARK: - 详细描述 / 循环（v0.7）

    /// 写入任务详细描述（空 = 清空）；超过 2000 字由 TaskStore 截断。
    func setDetail(id: String, text: String?) {
        do {
            try store.setNote(id: id, note: text)
            reload()
        } catch {
            NSLog("Docket setDetail error: \(error.localizedDescription)")
        }
    }

    /// v0.9.1：人工补充备忘（仅本机 App，不进入 Agent 可见载荷）。
    func setMemo(id: String, text: String?) {
        do {
            try store.setMemo(id: id, memo: text)
            reload()
        } catch {
            NSLog("Docket setMemo error: \(error.localizedDescription)")
        }
    }

    /// v1.0.1：待验收通过 / 退回（写事件并刷新）。
    @discardableResult
    func accept(id: String, note: String? = nil) -> Bool {
        do {
            _ = try store.accept(id: id, note: note, by: "human")
            reload()
            return true
        } catch {
            NSLog("Docket accept error: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func reject(id: String, reason: String) -> Bool {
        do {
            _ = try store.reject(id: id, reason: reason, by: "human")
            reload()
            return true
        } catch {
            NSLog("Docket reject error: \(error.localizedDescription)")
            return false
        }
    }

    /// v0.9.2：卡片回一句（task_events kind=comment，actor=human），不改任务状态。
    @discardableResult
    func addComment(id: String, text: String) -> Bool {
        do {
            try store.comment(taskId: id, actor: "human", text: text)
            reload()
            return true
        } catch {
            NSLog("Docket addComment error: \(error.localizedDescription)")
            return false
        }
    }

    /// 设置循环档位；无到期时间时除「不循环」外不可设，返回 false 供 UI 提示。
    @discardableResult
    func setRecurrence(id: String, preset: RecurrencePreset) -> Bool {
        guard let task = (activeTasks + completedTasks).first(where: { $0.id == id }) else { return false }
        if preset != .none && task.dueAt == nil { return false }
        let raw: String?
        if let rec = preset.makeRecurrence(dueAt: task.dueAt) {
            raw = RecurrencePreset.encode(rec)
        } else {
            raw = nil
        }
        do {
            try store.setRecurrence(id: id, recurrence: raw, mode: "due")
            reload()
            return true
        } catch {
            NSLog("Docket setRecurrence error: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - v1.2 标签 / 项目 / 归档 / 批量（App 侧）

    func setTags(id: String, tags: [String]) {
        do { _ = try store.setTags(id: id, tags: tags); reload() } catch { NSLog("Docket setTags: \(error.localizedDescription)") }
    }

    func setProject(id: String, project: String?) {
        do { _ = try store.setProject(id: id, project: project); reload() } catch { NSLog("Docket setProject: \(error.localizedDescription)") }
    }

    func setTitle(id: String, title: String) {
        do { _ = try store.setTitle(id: id, title: title); reload() } catch { NSLog("Docket setTitle: \(error.localizedDescription)") }
    }

    func setDueAt(id: String, dueAt: Date?) {
        do { _ = try store.setDueAt(id: id, dueAt: dueAt); reload() } catch { NSLog("Docket setDueAt: \(error.localizedDescription)") }
    }

    func setArchived(id: String, archived: Bool) {
        do { _ = try store.setArchived(id: id, archived: archived); reload() } catch { NSLog("Docket archive: \(error.localizedDescription)") }
    }

    /// 当前所有项目名（用于过滤/分组下拉）。
    var knownProjects: [String] {
        let all = (try? store.filteredTasks(includeDone: false, includeArchived: true)) ?? []
        return Array(Set(all.compactMap { $0.project }.filter { !$0.isEmpty })).sorted()
    }

    var knownTags: [String] {
        let all = (try? store.filteredTasks(includeDone: false, includeArchived: true)) ?? []
        return Array(Set(all.flatMap { $0.tags })).sorted()
    }

    /// 当前内存中的任务（详情浮层/编辑读取用）。
    func task(id: String) -> DocketTask? {
        (activeTasks + completedTasks).first(where: { $0.id == id })
    }
}