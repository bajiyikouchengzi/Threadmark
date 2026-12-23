import Foundation

/// 逐行消费 JSONL，压缩文件直接读取解压管道；不落盘原始日志或工具输出。
enum TranscriptStream {
    static func index(_ record: SessionRecord, limit: Int, cache: ScanCache) -> String {
        var parts: [TranscriptTurn] = []
        let usage = read(record, bodyLimit: limit, collectUsage: true) { parts.append($0) }
        cache.recordUsage(usage, id: record.id)
        return cache.body(parts, id: record.id)
    }

    static func read(
        _ record: SessionRecord,
        bodyLimit: Int,
        collectUsage: Bool,
        onTurn: (TranscriptTurn) -> Void
    ) -> [UsageSample] {
        var reader = UsageReader(record)
        if let url = record.transcriptURL {
            lines(url) { data, endOffset in
                guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                if collectUsage { reader.consume(row, provider: record.provider) }
                if endOffset <= bodyLimit, let turn = TranscriptText.visibleTurn(row, provider: record.provider) {
                    onTurn(turn)
                }
            }
        }
        if collectUsage, record.provider == .grok, let meta = record.metaURL {
            reader.loadGrok(meta.deletingLastPathComponent().appendingPathComponent("usage.json"))
        }
        return collectUsage ? reader.samples : []
    }

    static func allTurns(_ session: SessionRecord) -> [TranscriptTurn] {
        if session.provider == .opencode {
            return TranscriptText.turns(for: session, maxBytes: .max)
        }
        var turns: [TranscriptTurn] = []
        _ = read(session, bodyLimit: .max, collectUsage: false) { turns.append($0) }
        return turns
    }

    private static func lines(_ url: URL, consume: (Data, Int) -> Void) {
        let process = Process()
        let file: UnsafeMutablePointer<FILE>?
        if url.path.hasSuffix(".zst") {
            guard let zstd = BinaryLocator.zstd else { return }
            let pipe = Pipe()
            process.executableURL = zstd
            process.arguments = ["-dc", "-q", "--", url.path]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return }
            file = fdopen(dup(pipe.fileHandleForReading.fileDescriptor), "r")
            try? pipe.fileHandleForReading.close()
        } else {
            file = fopen(url.path, "r")
        }
        guard let file else { return }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        var offset = 0
        defer {
            free(line)
            fclose(file)
            if process.isRunning {
                if Task.isCancelled { process.terminate() }
                process.waitUntilExit()
            }
        }
        while !Task.isCancelled {
            let length = getline(&line, &capacity, file)
            guard length > 0, let line else { break }
            offset += length
            autoreleasepool {
                consume(Data(bytesNoCopy: line, count: length, deallocator: .none), offset)
            }
        }
    }
}
