import Foundation

struct Case: Codable {
    let n: Int
    let input: String
    let base: String
    let due_local: String?
    let due_at: String?
    let error: String?
    let warnings: [String]
    let raw_mark: String
    let rec: String
}

func baseDate(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "Asia/Shanghai")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

@main
struct NLCheck {
    static func main() throws {
    let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "scripts/nl-cases.json"
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let cases = try JSONDecoder().decode([Case].self, from: data)
    let tz = TimeZone(identifier: "Asia/Shanghai")!
    var failures: [String] = []
    for c in cases {
        let r = NaturalTimeParser.parse(c.input, now: baseDate(c.base), timeZone: tz)
        if let expectedError = c.error {
            if r.ok || r.error != expectedError {
                failures.append("#\(c.n) \(c.input) expected error \(expectedError), got ok=\(r.ok) error=\(r.error ?? "nil") due=\(r.dueLocal ?? "nil")")
            }
            continue
        }
        if !r.ok {
            failures.append("#\(c.n) \(c.input) expected \(c.due_local!) got error=\(r.error ?? "nil") msg=\(r.message ?? "")")
            continue
        }
        if r.dueLocal != c.due_local {
            failures.append("#\(c.n) \(c.input) due_local expected \(c.due_local!) got \(r.dueLocal ?? "nil")")
        }
        if let expUTC = c.due_at, r.dueAt != expUTC {
            failures.append("#\(c.n) \(c.input) due_at expected \(expUTC) got \(r.dueAt ?? "nil")")
        }
        for w in c.warnings where !r.warnings.contains(w) {
            failures.append("#\(c.n) \(c.input) missing warning \(w), got \(r.warnings)")
        }
    }
    if failures.isEmpty {
        print("PASS \(cases.count) cases")
    } else {
        print("FAIL \(failures.count)/\(cases.count):")
        print(failures.joined(separator: "\n"))
        exit(1)
    }
    }
}
