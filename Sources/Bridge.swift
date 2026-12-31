import Foundation

private func address(_ path: String) -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: Array(path.utf8.prefix(103))) }
    return a
}

private func writeAll(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
            let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
            if n <= 0 { return }
            sent += n
        }
    }
}

/// `Jarvis --mcp <socket>`: Claude starts this and it passes messages to and from the running app.
func relay(_ path: String) -> Never {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var a = address(path)
    let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0 else { exit(1) }
    Thread.detachNewThread { readLines(fd) { writeAll(1, $0 + Data("\n".utf8)) }; exit(0) }
    readLines(0) { writeAll(fd, $0 + Data("\n".utf8)) }
    exit(0)
}

/// Serves the Mac tools to Claude (MCP over a private socket), so every action runs inside the app.
final class ToolServer: @unchecked Sendable {
    typealias Handler = @MainActor (String, [String: Any]) async -> (text: String, failed: Bool)
    private let handler: Handler

    init(path: String, handler: @escaping Handler) throws {
        self.handler = handler
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = address(path)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, listen(fd, 4) == 0 else { throw Failure("I couldn't open my tool connection.") }
        chmod(path, 0o600)
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { continue }
                Thread.detachNewThread { readLines(client) { self.handle($0, client) }; close(client) }
            }
        }
    }

    private func handle(_ line: Data, _ client: Int32) {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = request["id"], let method = request["method"] as? String else { return }
        let params = request["params"] as? [String: Any] ?? [:]
        func reply(_ body: [String: Any]) {
            var message = body
            message["jsonrpc"] = "2.0"; message["id"] = id
            if let data = try? JSONSerialization.data(withJSONObject: message) { writeAll(client, data + Data("\n".utf8)) }
        }
        switch method {
        case "initialize":
            reply(["result": ["protocolVersion": params["protocolVersion"] ?? "2025-06-18",
                              "capabilities": ["tools": [String: Any]()],
                              "serverInfo": ["name": "mac", "version": "1.0"]]])
        case "ping": reply(["result": [String: Any]()])
        case "tools/list": reply(["result": ["tools": Tools.definitions]])
        case "tools/call":
            Task { @MainActor in
                let out = await self.handler(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
                reply(["result": ["content": [["type": "text", "text": out.text]], "isError": out.failed]])
            }
        default: reply(["error": ["code": -32601, "message": "Unknown method"]])
        }
    }
}
