import Foundation
import Darwin

// dk mcp-http —— 西窗 Docket 的本机 loopback MCP 网关（v0.8 遗留 #3）。
// 只绑定 127.0.0.1，手动启动，不常驻；POST /mcp 复用 stdio MCP 的 JSON-RPC 处理逻辑。

private let httpDefaultPort: UInt16 = 47321

private func httpLog(_ text: String) {
    FileHandle.standardError.write(Data(("[mcp-http] " + text + "\n").utf8))
}

private func httpStatusText(_ code: Int) -> String {
    switch code {
    case 200: return "OK"
    case 202: return "Accepted"
    case 400: return "Bad Request"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 405: return "Method Not Allowed"
    case 413: return "Payload Too Large"
    case 500: return "Internal Server Error"
    default: return "OK"
    }
}

private func writeAll(fd: Int32, data: Data) -> Bool {
    var offset = 0
    return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
        guard let base = raw.baseAddress else { return true }
        while offset < data.count {
            let n = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
}

private func sendHTTP(fd: Int32, status: Int, body: Data, contentType: String = "application/json; charset=utf-8") {
    var head = "HTTP/1.1 \(status) \(httpStatusText(status))\r\n"
    head += "Content-Type: \(contentType)\r\n"
    head += "Content-Length: \(body.count)\r\n"
    head += "Connection: close\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "\r\n"
    _ = writeAll(fd: Int32(fd), data: Data(head.utf8) + body)
}

private struct HTTPRequest {
    var method: String
    var target: String
    var headers: [String: String]
    var body: Data
}

private func indexOfHeaderEnd(_ data: Data) -> Int? {
    let bytes = [UInt8](data)
    guard bytes.count >= 4 else { return nil }
    var i = 0
    while i + 3 < bytes.count {
        if bytes[i] == 13, bytes[i + 1] == 10, bytes[i + 2] == 13, bytes[i + 3] == 10 { return i }
        i += 1
    }
    return nil
}

private func readHTTPRequest(fd: Int32) -> HTTPRequest? {
    let maxBytes = 1_048_576
    var data = Data()
    var headerEnd: Int?
    var contentLength = 0
    var buf = [UInt8](repeating: 0, count: 8192)

    while true {
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        if n <= 0 { return nil }
        data.append(buf, count: n)
        if data.count > maxBytes { return nil }
        if headerEnd == nil, let end = indexOfHeaderEnd(data) {
            headerEnd = end
            let headText = String(decoding: data.prefix(end), as: UTF8.self)
            for line in headText.components(separatedBy: "\r\n").dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if key == "content-length" { contentLength = Int(val) ?? 0 }
                }
            }
            if contentLength < 0 || contentLength > maxBytes { return nil }
        }
        if let end = headerEnd, data.count >= end + 4 + contentLength { break }
    }

    guard let end = headerEnd else { return nil }
    let headText = String(decoding: data.prefix(end), as: UTF8.self)
    let lines = headText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
    guard parts.count >= 2 else { return nil }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        headers[key] = val
    }
    let start = data.index(data.startIndex, offsetBy: end + 4)
    let endIdx = data.index(start, offsetBy: min(contentLength, max(0, data.count - (end + 4))))
    let body = Data(data[start..<endIdx])
    return HTTPRequest(method: parts[0].uppercased(), target: parts[1], headers: headers, body: body)
}

private func jsonData(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
}

private func hostIsLoopback(_ hostHeader: String) -> Bool {
    let host = hostHeader.trimmingCharacters(in: .whitespaces).lowercased()
    // 去掉端口（IPv6 字面量如 [::1]:port 不支持，直接拒绝）
    let name = host.hasPrefix("[") ? host : host.split(separator: ":").first.map(String.init) ?? host
    return name == "127.0.0.1" || name == "localhost"
}

private func handleHTTPClient(fd: Int32, port: UInt16) {
    var tv = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    guard let req = readHTTPRequest(fd: fd) else {
        sendHTTP(fd: fd, status: 400, body: jsonData(["ok": false, "error": "bad_request"]))
        return
    }

    guard let host = req.headers["host"], hostIsLoopback(host) else {
        sendHTTP(fd: fd, status: 403, body: jsonData(["ok": false, "error": "forbidden_host"]))
        return
    }
    if let origin = req.headers["origin"], !origin.isEmpty {
        let o = origin.lowercased()
        if !(o.hasPrefix("http://127.0.0.1") || o.hasPrefix("http://localhost")) {
            sendHTTP(fd: fd, status: 403, body: jsonData(["ok": false, "error": "forbidden_origin"]))
            return
        }
    }

    let path = req.target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? req.target

    if req.method == "GET" && path == "/health" {
        let payload: [String: Any] = [
            "ok": true,
            "server": mcpServerName,
            "version": mcpServerVersion,
            "transport": "http",
            "bind": "127.0.0.1",
            "port": Int(port),
            "tools": toolDefinitions().count,
        ]
        sendHTTP(fd: fd, status: 200, body: jsonData(payload))
        return
    }

    guard path == "/mcp" || path == "/" else {
        sendHTTP(fd: fd, status: 404, body: jsonData(["ok": false, "error": "not_found"]))
        return
    }
    guard req.method == "POST" else {
        sendHTTP(fd: fd, status: 405, body: jsonData(["ok": false, "error": "method_not_allowed", "allow": "POST"]))
        return
    }
    guard !req.body.isEmpty,
          let object = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
        sendHTTP(fd: fd, status: 400, body: jsonData([
            "jsonrpc": "2.0", "id": NSNull(),
            "error": ["code": -32700, "message": "Parse error"],
        ]))
        return
    }

    if let response = handleMCPRequest(object) {
        sendHTTP(fd: fd, status: 200, body: jsonData(response))
    } else {
        // 通知（notifications/*）无响应体
        sendHTTP(fd: fd, status: 202, body: Data())
    }
}

func runMCPHTTPServer(args: [String]) -> Never {
    var port = httpDefaultPort
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--port":
            guard i + 1 < args.count, let p = UInt16(args[i + 1]), p > 0 else {
                httpLog("--port 需要 1–65535 的端口号")
                exit(1)
            }
            port = p
            i += 2
        case "--help", "-h":
            print("""
            用法：dk mcp-http [--port 47321]
            仅监听 127.0.0.1（本机回环），手动启动、前台运行；Ctrl-C 退出。
            端点：POST /mcp（JSON-RPC）、GET /health。
            """)
            exit(0)
        default:
            httpLog("未知参数：\(args[i])")
            exit(1)
        }
    }

    let serverFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard serverFD >= 0 else {
        httpLog("无法创建 socket：\(errno)")
        exit(6)
    }
    var yes: Int32 = 1
    setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    signal(SIGPIPE, SIG_IGN)

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.bind(serverFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bindResult == 0 else {
        httpLog("绑定 127.0.0.1:\(port) 失败：\(String(cString: strerror(errno)))")
        exit(6)
    }
    guard Darwin.listen(serverFD, 16) == 0 else {
        httpLog("listen 失败：\(String(cString: strerror(errno)))")
        exit(6)
    }
    httpLog("v\(mcpServerVersion) 已启动：http://127.0.0.1:\(port)/mcp（仅本机可用，Ctrl-C 退出）")

    while true {
        var clientAddr = sockaddr_in()
        var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.accept(serverFD, sa, &clientLen)
            }
        }
        if clientFD < 0 {
            if errno == EINTR { continue }
            continue
        }
        handleHTTPClient(fd: clientFD, port: port)
        Darwin.close(clientFD)
    }
}
