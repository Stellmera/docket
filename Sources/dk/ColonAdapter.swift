import Foundation
import DocketCore

// v0.3c 可选回廊适配（Colonnade adapter）：
// - 仅在检测到本机回廊（~/.colonnade + colon 可执行文件）且任务带 external_ref=colon:<project>:<thread> 时生效；
// - 只做西窗 → 回廊的单向机面信号回写（claim/progress/done/block），不读取回廊数据库，不等待回廊确认；
// - 任何检测失败、网络失败或回廊不在线都静默忽略，绝不影响本地任务与 --json 输出。
// - 手动关闭：DOCKET_COLON=off；指定二进制：DOCKET_COLON_BIN=/path/to/colon；默认项目：DOCKET_COLON_PROJECT。

private struct ColonRef {
    let project: String
    let thread: String
}

private func colonEnvironment() -> [String: String] {
    ProcessInfo.processInfo.environment
}

private func colonIsDisabled() -> Bool {
    guard let raw = colonEnvironment()["DOCKET_COLON"]?.lowercased() else { return false }
    return ["0", "off", "false", "no", "disabled"].contains(raw)
}

private func colonBinary() -> String? {
    if colonIsDisabled() { return nil }
    let fm = FileManager.default
    let env = colonEnvironment()
    if let explicit = env["DOCKET_COLON_BIN"], !explicit.isEmpty, fm.isExecutableFile(atPath: explicit) {
        return explicit
    }
    let home = NSHomeDirectory()
    let stateDir = home + "/.colonnade"
    guard fm.fileExists(atPath: stateDir) else { return nil }
    let candidates = [
        home + "/电脑文件/工作文档/Colonnade/bin/colon",
        home + "/Colonnade/bin/colon",
        home + "/.colonnade/bin/colon",
        "/opt/homebrew/bin/colon",
        "/usr/local/bin/colon",
    ]
    for path in candidates where fm.isExecutableFile(atPath: path) {
        return path
    }
    return nil
}

private func parseColonRef(_ raw: String?) -> ColonRef? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    guard raw.lowercased().hasPrefix("colon:") else { return nil }
    let rest = String(raw.dropFirst("colon:".count))
    guard !rest.isEmpty else { return nil }
    let parts = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    let defaultProject = colonEnvironment()["DOCKET_COLON_PROJECT"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let project = (parts.count == 2 && !parts[0].isEmpty)
        ? parts[0]
        : ((defaultProject?.isEmpty == false ? defaultProject! : "docket"))
    let thread = (parts.count == 2 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !thread.isEmpty else { return nil }
    return ColonRef(project: project, thread: thread)
}

private func colonPayloadJSON(_ payload: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(payload),
          let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}

/// 尽力把西窗任务状态回写到 external_ref 指向的回廊线程；不抛错、不影响本地结果。
func notifyColon(
    task: DocketTask,
    op: String,
    status: String,
    note: String,
    proof: String? = nil,
    sender: String? = nil,
    payload extras: [String: Any] = [:]
) {
    guard let binary = colonBinary(), let ref = parseColonRef(task.externalRef) else { return }
    let who = (sender ?? task.completedBy ?? task.claimedBy ?? task.assignee ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !who.isEmpty else { return }

    var payload: [String: Any] = [
        "docket_id": task.id,
        "status": status,
        "agent": who,
    ]
    for (k, v) in extras { payload[k] = v }

    let trimmedNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    var args: [String] = [
        "--as", who,
        "--project", ref.project,
        "wire", "post",
        "--thread", ref.thread,
        "--to", "@all",
        "--op", op,
        "--note", trimmedNote,
    ]
    if let proof, !proof.isEmpty { args += ["--ref", proof] }
    if let json = colonPayloadJSON(payload) { args += ["--payload", json] }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let semaphore = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in semaphore.signal() }
    do {
        try process.run()
    } catch {
        return
    }
    if semaphore.wait(timeout: .now() + 2.0) == .timedOut {
        process.terminate()
        _ = semaphore.wait(timeout: .now() + 0.5)
    }
}