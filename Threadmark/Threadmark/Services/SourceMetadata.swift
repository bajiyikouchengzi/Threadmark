import Foundation

enum SourceChange: Sendable {
    case title(String)
    case archive(Bool)

    var description: String {
        switch self {
        case .title(let value): return "设置标题「\(value)」"
        case .archive(let archived): return archived ? "归档会话" : "取消归档"
        }
    }

    func apply(to record: SessionRecord, settings: AppSettings) throws {
        let source = try ManagedSource(record, settings: settings)
        if case .title(let title) = self {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.utf8.count <= 1024, !title.contains("\0") else {
                throw ManagementError("标题不能为空或超过 1024 字节。")
            }
        }
        switch record.provider.management {
        case .rollout:
            // 官方归档可能涉及子会话。仅在状态库可核验且没有关联时允许归档。
            if case .archive = self {
                guard let path = source.database else {
                    throw ManagementError("缺少可核对父子关系的状态库，请使用本机归档。")
                }
                try SessionDatabase(url: path, record: record).checkCodexArchive()
            }
            guard !AppPaths.testing else { throw ManagementError("测试环境禁止连接真实 Codex。") }
            try CodexMetadataClient.send(self, id: record.nativeSessionID, home: settings.codexHomeURL)
        case .directory:
            guard case .title(let title) = self, let meta = record.metaURL else {
                throw ManagementError("Grok 仅支持本机归档。")
            }
            try updateGrok(meta, title: title, id: record.nativeSessionID)
        case .sessionRows, .conversation:
            guard let path = source.database else { throw ManagementError("缺少可写入的会话摘要库。") }
            let db = try SessionDatabase(url: path, record: record)
            try db.update(self)
            try db.commit()
        case .claudeFiles:
            throw ManagementError.unsafe
        }
    }

    private func updateGrok(_ url: URL, title: String, id: String) throws {
        let stamp = ScanCache.stamp(url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(date) >= 120 else { throw ManagementError.active }
        let bytes = try Data(contentsOf: url)
        guard var json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let info = json["info"] as? [String: Any], info["id"] as? String == id,
              json["generated_title"] is String else { throw ManagementError.unsafe }
        json["generated_title"] = title
        let updated = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .prettyPrinted])
        guard ScanCache.stamp(url) == stamp else { throw TrashError.sourceChanged(url.path) }
        try updated.write(to: url, options: .atomic)
    }
}

/// 仅发送初始化、改名或归档请求。绝不使用会级联永久删除的 thread/delete。
enum CodexMetadataClient {
    static func request(_ change: SourceChange, id: String) -> [String: Any] {
        let method: String
        var params = ["threadId": id]
        switch change {
        case .title(let title):
            method = "thread/name/set"
            params["name"] = title
        case .archive(let archived):
            method = archived ? "thread/archive" : "thread/unarchive"
        }
        return ["id": 2, "method": method, "params": params]
    }

    static func send(_ change: SourceChange, id: String, home: URL) throws {
        let candidates = [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex"
        ]
        guard !AppPaths.testing,
              let binary = candidates.first(where: FileManager.default.isExecutableFile) else {
            throw ManagementError("未找到可用的 Codex CLI，请使用本机整理。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = home.path
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            if process.isRunning { process.terminate() }
        }

        func write(_ message: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: message) + Data([10])
            try input.fileHandleForWriting.write(contentsOf: data)
        }

        var buffer = Data()
        func waitForResponse(_ number: Int) throws {
            while buffer.count < 8_388_608 {
                if let next = buffer.firstIndex(of: 10) {
                    let line = buffer[..<next]
                    buffer = Data(buffer[buffer.index(after: next)...])
                    guard let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          response["id"] as? Int == number else { continue }
                    guard response["error"] == nil, response["result"] != nil else {
                        throw ManagementError("Codex 未确认修改，请检查客户端版本和会话状态。")
                    }
                    return
                }
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
            }
            throw ManagementError("未收到 Codex 确认，请刷新并核对来源，不要重复执行。")
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let client = ["name": "threadmark", "title": "Threadmark", "version": version ?? "unknown"]
        try write(["method": "initialize", "id": 1, "params": ["clientInfo": client]])
        try waitForResponse(1)
        try write(["method": "initialized", "params": [String: String]()])
        try write(request(change, id: id))
        try waitForResponse(2)
    }
}
