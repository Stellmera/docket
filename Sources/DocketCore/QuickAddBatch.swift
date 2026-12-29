import Foundation

/// v1.3 自然语言一条话建多任务：拆分、标签、项目、依赖（A 完成后做 B）。
public struct BatchTaskDraft: Equatable, Sendable {
    public var title: String
    public var dueAt: Date?
    public var recurrence: String?
    public var recurrenceMode: String?
    public var occurrenceKey: String?
    public var tags: [String]
    public var project: String?
    public var dependsOnIndexes: [Int]
    public var raw: String
    public var warnings: [String]
}

public struct BatchParseResult: Equatable, Sendable {
    public var drafts: [BatchTaskDraft]
    public var errors: [String]
    public var warnings: [String]
    public var needsConfirmation: Bool { !errors.isEmpty }
}

public enum QuickAddBatch {
    public static func parse(_ input: String) -> BatchParseResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return BatchParseResult(drafts: [], errors: [], warnings: []) }
        // 按换行 / 分号拆成独立任务段；中文引号内的分号不拆。
        let segments = splitTopLevel(trimmed)
        var drafts: [BatchTaskDraft] = []
        var errors: [String] = []
        var warnings: [String] = []

        for segmentRaw in segments {
            let segment = segmentRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if segment.isEmpty { continue }
            // 依赖语句：「A 完成后做 B」「A 做完后 B」「先 A，再 B」
            if let pair = splitDependency(segment) {
                let a = parseOne(pair.0, raw: segment)
                switch a {
                case .failure(let e): errors.append("「\(pair.0)」\(e)"); continue
                case .success(var da):
                    let idxA = drafts.count
                    drafts.append(da)
                    let b = parseOne(pair.1, raw: segment)
                    switch b {
                    case .failure(let e): errors.append("「\(pair.1)」\(e)")
                    case .success(var db):
                        db.dependsOnIndexes = [idxA]
                        drafts.append(db)
                    }
                }
            } else {
                switch parseOne(segment, raw: segment) {
                case .failure(let e): errors.append("「\(segment)」\(e)")
                case .success(let d): drafts.append(d)
                }
            }
        }
        return BatchParseResult(drafts: drafts, errors: errors, warnings: warnings)
    }

    private static func splitTopLevel(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote = false
        for ch in text {
            if ch == "「" || ch == "“" || ch == "\"" { quote.toggle(); cur.append(ch); continue }
            if (ch == "\n" || ch == "；" || ch == ";") && !quote {
                if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(cur) }
                cur = ""
            } else { cur.append(ch) }
        }
        if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(cur) }
        return out
    }

    private static func splitDependency(_ segment: String) -> (String, String)? {
        let patterns = [
            #"^(.+?)\s*(?:完成|做完|搞定|弄完)后\s*(?:再|做|开始|去)?\s*(.+)$"#,
            #"^先\s*(.+?)\s*[，,]\s*再\s*(.+)$"#,
        ]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p),
               let m = re.firstMatch(in: segment, range: NSRange(segment.startIndex..., in: segment)),
               m.numberOfRanges == 3,
               let r1 = Range(m.range(at: 1), in: segment),
               let r2 = Range(m.range(at: 2), in: segment) {
                let a = String(segment[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
                let b = String(segment[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !a.isEmpty && !b.isEmpty { return (a, b) }
            }
        }
        return nil
    }

    enum OneResult { case success(BatchTaskDraft), failure(String) }

    private static func parseOne(_ rawSegment: String, raw: String) -> OneResult {
        var text = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        // 提取 #标签 与 project:名称
        var tags: [String] = []
        var project: String?
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var kept: [String] = []
        for tok in tokens {
            if tok.hasPrefix("#"), tok.count > 1 {
                tags.append(String(tok.dropFirst()))
            } else if tok.lowercased().hasPrefix("project:") || tok.hasPrefix("项目:") {
                let prefixLen = tok.hasPrefix("项目:") ? 3 : 8
                let name = String(tok.dropFirst(prefixLen)).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { project = name }
            } else {
                kept.append(tok)
            }
        }
        if !kept.isEmpty { text = kept.joined(separator: " ") }

        let localFmt: DateFormatter = {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd HH:mm"; return f
        }()
        func apply(_ r: NaturalTimeResult) -> (Date?, String?, String?, String?) {
            let due = r.dueLocal.flatMap { localFmt.date(from: $0) }
            var recRaw: String?
            if let rec = r.recurrence {
                let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
                if let data = try? enc.encode(rec) { recRaw = String(data: data, encoding: .utf8) }
            }
            return (due, recRaw, r.recurrenceMode, r.occurrenceKey)
        }

        var title = text
        var dueAt: Date?; var recRaw: String?; var recMode: String?; var occKey: String?
        var warns: [String] = []
        let parts = text.split(whereSeparator: { $0.isWhitespace || ",，".contains($0) }).map(String.init)
        var parsed = false
        if parts.count > 1 {
            for (idx, part) in parts.enumerated() {
                let r = NaturalTimeParser.parse(part)
                if r.ok {
                    let (d, rec, mode, key) = apply(r)
                    dueAt = d; recRaw = rec; recMode = mode; occKey = key; warns = r.warnings
                    var pieces: [String] = []
                    if let rem = r.remainder, !rem.isEmpty { pieces.append(rem) }
                    let rest = parts.enumerated().filter { $0.offset != idx }.map { $0.element }.joined(separator: " ")
                    let restTrimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !restTrimmed.isEmpty { pieces.append(restTrimmed) }
                    if !pieces.isEmpty { title = pieces.joined(separator: " ") }
                    parsed = true
                    break
                }
            }
        }
        if !parsed {
            let r = NaturalTimeParser.parse(text)
            if r.ok {
                let (d, rec, mode, key) = apply(r)
                dueAt = d; recRaw = rec; recMode = mode; occKey = key; warns = r.warnings
                if let rem = r.remainder, !rem.isEmpty { title = rem }
            } else if let err = r.error, err != "no_time" {
                return .failure(r.message ?? "时间无法识别，请换一种写法")
            }
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return .failure("缺少任务标题") }
        return .success(BatchTaskDraft(title: title, dueAt: dueAt, recurrence: recRaw, recurrenceMode: recMode,
                                       occurrenceKey: occKey, tags: tags, project: project,
                                       dependsOnIndexes: [], raw: raw, warnings: warns))
    }
}
