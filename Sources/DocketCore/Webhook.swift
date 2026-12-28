import Foundation
import CryptoKit

/// v0.9.3 出站 webhook：只发通知，不执行任务。
/// 配置：~/Library/Application Support/Docket/webhooks.json（可用 DOCKET_WEBHOOKS 覆盖，测试用）。
/// 结构：`{"webhooks":[{"url":"...","secret":"...","events":["task.completed"],"enabled":true}]}`
/// 或顶层数组；`events` 省略 = 全部事件；`enabled` 默认 true。
public struct WebhookTarget: Codable, Sendable {
    public let url: String
    public let secret: String?
    public let events: [String]?
    public let enabled: Bool?
    /// v1.2：推送预设适配器：nil/generic 原样 JSON，feishu/dingtalk 自动包装为机器人文本消息
    public let preset: String?

    public var isEnabled: Bool { enabled ?? true }
    public func subscribes(to event: String) -> Bool {
        guard isEnabled else { return false }
        guard let events, !events.isEmpty else { return true }
        return events.contains(event)
    }
}

public struct WebhookOutboxRow: Sendable {
    public let id: Int64
    public let event: String
    public let taskId: String
    public let payload: String
    public let attempts: Int
    public let nextAttemptAt: Double
}

public enum WebhookEvent {
    public static let completed = "task.completed"
    public static let failed = "task.failed"
    public static let waitingHuman = "task.waiting_human"
    // v1.2：新生命周期事件（老订阅仍只收自己声明的事件，互不影响）
    public static let created = "task.created"
    public static let claimed = "task.claimed"
    public static let submitted = "task.submitted"
    public static let leaseExpired = "task.lease_expired"
}

public enum WebhookDispatcher {
    public static let maxAttempts = 3          // 首次 + 重试 2 次
    public static let retryBackoff: [Double] = [5, 20]
    public static let timeout: TimeInterval = 3

    public static var configURL: URL {
        if let override = ProcessInfo.processInfo.environment["DOCKET_WEBHOOKS"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Docket/webhooks.json")
    }

    public static var logURL: URL {
        if let override = ProcessInfo.processInfo.environment["DOCKET_WEBHOOK_LOG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Docket/webhook.log")
    }

    public static func hasConfig() -> Bool {
        FileManager.default.fileExists(atPath: configURL.path)
    }

    public static func loadTargets() -> [WebhookTarget] {
        guard let data = try? Data(contentsOf: configURL) else { return [] }
        // 仅含 URL 的配置文件可能对同组用户可读：读入时收紧到 600（尽力而为）。
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        let decoder = JSONDecoder()
        if let wrapped = try? decoder.decode(WrappedConfig.self, from: data) {
            return wrapped.webhooks.filter { $0.isEnabled && !$0.url.isEmpty }
        }
        if let list = try? decoder.decode([WebhookTarget].self, from: data) {
            return list.filter { $0.isEnabled && !$0.url.isEmpty }
        }
        return []
    }

    private struct WrappedConfig: Codable { let webhooks: [WebhookTarget] }

    /// 同步处理当前到期的 outbox 行；调用方负责放到后台队列/独立进程，避免阻塞任务操作。
    public static func flush(store: TaskStore, now: Date = Date()) {
        let targets = loadTargets()
        guard !targets.isEmpty else { return }
        let rows: [WebhookOutboxRow]
        do {
            rows = try store.dueWebhooks(now: now, maxAttempts: maxAttempts)
        } catch {
            log("flush read outbox error: \(error.localizedDescription)")
            return
        }
        guard !rows.isEmpty else { return }

        for row in rows {
            let subscribed = targets.filter { $0.subscribes(to: row.event) }
            guard !subscribed.isEmpty else {
                try? store.markWebhookDelivered(id: row.id, attempts: row.attempts)
                continue
            }
            var firstError: String?
            var allOK = true
            for target in subscribed {
                let targetBody = Self.outboundBody(payload: row.payload, event: row.event, preset: target.preset)
                let result = post(target: target, event: row.event, outboxId: row.id, body: targetBody)
                switch result {
                case .success(let code):
                    log("event=\(row.event) task_id=\(row.taskId) outbox=\(row.id) attempt=\(row.attempts + 1) host=\(hostLabel(target.url)) status=\(code) ok=1")
                case .failure(let message):
                    allOK = false
                    if firstError == nil { firstError = message }
                    log("event=\(row.event) task_id=\(row.taskId) outbox=\(row.id) attempt=\(row.attempts + 1) host=\(hostLabel(target.url)) error=\(sanitize(message))")
                }
            }
            if allOK {
                try? store.markWebhookDelivered(id: row.id, attempts: row.attempts + 1)
            } else {
                let attempts = row.attempts + 1
                if attempts >= maxAttempts {
                    // 最后一次也失败：保留行并记 last_error，不再调度（不重复打扰）。
                    try? store.markWebhookExhausted(id: row.id, attempts: attempts, error: firstError ?? "unknown")
                    log("event=\(row.event) task_id=\(row.taskId) outbox=\(row.id) attempts=\(attempts) given_up=1")
                } else {
                    let backoff = retryBackoff[min(attempts - 1, retryBackoff.count - 1)]
                    try? store.markWebhookRetry(id: row.id, attempts: attempts, nextAttemptAt: now.timeIntervalSince1970 + backoff, error: firstError ?? "unknown")
                }
            }
        }
    }

    /// 按 target.preset 适配不同 IM 机器人；签名基于实际发出的 body。
    static func outboundBody(payload: String, event: String, preset: String?) -> Data {
        let mode = (preset ?? "generic").lowercased()
        guard mode == "feishu" || mode == "dingtalk" else { return Data(payload.utf8) }
        let text = summarize(payload: payload, event: event)
        let object: [String: Any]
        if mode == "feishu" {
            object = ["msg_type": "text", "content": ["text": text]]
        } else {
            object = ["msgtype": "text", "text": ["content": text]]
        }
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            return data
        }
        return Data(payload.utf8)
    }

    private static func summarize(payload: String, event: String) -> String {
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "西窗 Docket · \(event)"
        }
        let task = obj["task"] as? [String: Any]
        let title = (task?["title"] as? String) ?? "未命名任务"
        let id = (task?["id"] as? String) ?? ""
        let assignee = (task?["assignee"] as? String) ?? ""
        var lines = ["西窗 Docket · \(event)", "\(title)" + (id.isEmpty ? "" : " [\(id)]")]
        if !assignee.isEmpty { lines.append("执行人：\(assignee)") }
        if let status = task?["status"] as? String { lines.append("状态：\(status)") }
        return lines.joined(separator: "\n")
    }

    private enum PostResult {
        case success(Int)
        case failure(String)
    }

    private static func post(target: WebhookTarget, event: String, outboxId: Int64, body: Data) -> PostResult {
        guard let url = URL(string: target.url) else { return .failure("invalid_url") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Docket-Webhook/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(event, forHTTPHeaderField: "X-Docket-Event")
        request.setValue(String(outboxId), forHTTPHeaderField: "X-Docket-Delivery")
        if let secret = target.secret, !secret.isEmpty {
            let key = SymmetricKey(data: Data(secret.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: body, using: key)
            let hex = mac.map { String(format: "%02x", $0) }.joined()
            request.setValue("sha256=\(hex)", forHTTPHeaderField: "X-Docket-Signature")
        }
        request.httpBody = body

        let sem = DispatchSemaphore(value: 0)
        var result: PostResult = .failure("no_response")
        let task = URLSession.shared.dataTask(with: request) { _, response, error in
            if let error {
                result = .failure(error.localizedDescription)
            } else if let http = response as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode) {
                    result = .success(http.statusCode)
                } else {
                    result = .failure("http_\(http.statusCode)")
                }
            } else {
                result = .failure("no_http_response")
            }
            sem.signal()
        }
        task.resume()
        // 自定义超时兜底：URLSession 自身会按 timeoutInterval 失败；semaphore 最多等 timeout+0.5s。
        if sem.wait(timeout: .now() + timeout + 0.5) == .timedOut {
            task.cancel()
            return .failure("timeout")
        }
        return result
    }

    private static func hostLabel(_ raw: String) -> String {
        guard let comps = URLComponents(string: raw), let host = comps.host else { return "invalid-url" }
        if let port = comps.port { return "\(host):\(port)" }
        return host
    }

    private static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").prefix(160).description
    }

    private static func log(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(stamp)] \(line)\n"
        do {
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            handle.write(Data(entry.utf8))
        } catch {
            // 日志写失败不影响主流程
        }
    }
}