import AppKit
import Darwin
import KuyrukCore

enum CodexAccount {
    static var executable: URL? {
        var candidates: [URL] = []
        if let desktop = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ChatGPTDesktopDriver.bundleID) {
            candidates.append(desktop.appendingPathComponent("Contents/Resources/codex-cli/bin/codex"))
        }
        candidates.append(contentsOf: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"].map(URL.init(fileURLWithPath:)))
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }
    static func allowance() async -> CodexAllowance {
        guard let executable else { return .unknown }
        return await Task.detached(priority: .utility) { (try? query(executable)) ?? .unknown }.value
    }

    static func query(_ executable: URL) throws -> CodexAllowance {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
        }
        func send(_ object: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        try send(["method": "initialize", "id": 1, "params": ["clientInfo": ["name": "kuyruk", "title": "Kuyruk", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"]]])
        var buffer = Data()
        let fd = output.fileHandleForReading.fileDescriptor
        let deadline = ProcessInfo.processInfo.systemUptime + 9
        var initialized = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 300)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { return .unknown }
            if ready == 0 { continue }
            var bytes = [UInt8](repeating: 0, count: 16_384)
            let n = Darwin.read(fd, &bytes, bytes.count)
            guard n > 0 else { return .unknown }
            buffer.append(contentsOf: bytes.prefix(n))
            guard buffer.count < 2_000_000 else { return .unknown }
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      let id = message["id"] as? Int else { continue }
                if message["error"] != nil { return .unknown }
                if id == 1 && !initialized {
                    initialized = true
                    try send(["method": "initialized"])
                    try send(["method": "account/rateLimits/read", "id": 2, "params": [:]])
                } else if id == 2, let result = message["result"] as? [String: Any] {
                    return Limits.codex(try JSONSerialization.data(withJSONObject: result), now: .now)
                }
            }
        }
        return .unknown
    }
}
