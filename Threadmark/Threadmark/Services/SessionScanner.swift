import Foundation

struct ScanProgress: Sendable {
    var phase: String
    var current: Int
    var total: Int
}

struct ScanResult: Sendable {
    var sessions: [SessionRecord]
    var bodyByID: [String: String]
    var errors: [String]
}

enum SessionScanner {
    static func scan(
        settings: AppSettings,
        includeBodies: Bool,
        cache: ScanCache = ScanCache(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) -> ScanResult {
        var errors: [String] = []
        let fm = FileManager.default

        progress?(ScanProgress(phase: "扫描 Desktop 元数据", current: 0, total: 0))
        var metas: [DesktopMeta] = []
        for dir in settings.codeSessionsDirs {
            metas.append(contentsOf: loadDesktopMetas(root: dir, cache: cache, errors: &errors))
        }

        progress?(ScanProgress(phase: "扫描 Code transcripts", current: 0, total: 0))
        let transcripts = loadTranscripts(root: settings.projectsDir, cache: cache, errors: &errors)

        progress?(ScanProgress(phase: "合并会话", current: 0, total: metas.count + transcripts.count))
        var byCLI: [String: SessionRecord] = [:]
        var orphans: [SessionRecord] = []

        // Seed from Desktop meta (preferred for title/archive/model).
        for meta in metas {
            let cli = meta.cliSessionId ?? meta.desktopSessionId.replacingOccurrences(of: "local_", with: "")
            let record = SessionRecord(
                id: cli,
                source: .desktopCodeMeta,
                title: meta.title,
                cwd: meta.cwd,
                projectName: projectName(from: meta.cwd),
                model: meta.model,
                effort: meta.effort,
                createdAt: meta.createdAt,
                lastActivityAt: meta.lastActivityAt,
                byteSize: 0,
                messageCount: nil,
                completedTurns: meta.completedTurns,
                isArchived: meta.isArchived,
                isFavorite: false,
                tags: [],
                gitBranch: nil,
                desktopSessionId: meta.desktopSessionId,
                cliSessionId: cli,
                metaURL: meta.fileURL,
                transcriptURL: nil,
                parseError: meta.parseError,
                titleSource: meta.titleSource
            )
            byCLI[cli] = record
            _ = record
        }

        // Merge transcripts.
        for t in transcripts {
            let id = t.sessionId
            if var existing = byCLI[id] {
                existing.source = .merged
                existing.transcriptURL = t.fileURL
                existing.byteSize += t.byteSize
                existing.messageCount = t.messageCount
                if existing.title.isEmpty { existing.title = t.inferredTitle ?? "" }
                if existing.cwd == nil { existing.cwd = t.cwd; existing.projectName = projectName(from: t.cwd) }
                if existing.gitBranch == nil { existing.gitBranch = t.gitBranch }
                if let ta = t.lastActivityAt {
                    if existing.lastActivityAt == nil || ta > existing.lastActivityAt! {
                        existing.lastActivityAt = ta
                    }
                }
                if existing.createdAt == nil { existing.createdAt = t.createdAt }
                if existing.model == nil { existing.model = t.model }
                byCLI[id] = existing
            } else {
                let record = SessionRecord(
                    id: id,
                    source: .codeJsonl,
                    title: t.inferredTitle ?? "",
                    cwd: t.cwd,
                    projectName: projectName(from: t.cwd),
                    model: t.model,
                    effort: nil,
                    createdAt: t.createdAt,
                    lastActivityAt: t.lastActivityAt,
                    byteSize: t.byteSize,
                    messageCount: t.messageCount,
                    completedTurns: nil,
                    isArchived: false,
                    isFavorite: false,
                    tags: [],
                    gitBranch: t.gitBranch,
                    desktopSessionId: nil,
                    cliSessionId: id,
                    metaURL: nil,
                    transcriptURL: t.fileURL,
                    parseError: t.parseError,
                    titleSource: t.inferredTitle == nil ? nil : "jsonl"
                )
                orphans.append(record)
            }
        }

        // Attach missing transcript paths by conventional location when cwd known.
        for (id, var rec) in byCLI {
            if rec.transcriptURL == nil, let cwd = rec.cwd {
                let slug = projectSlug(for: cwd)
                let candidate = settings.projectsDir
                    .appendingPathComponent(slug, isDirectory: true)
                    .appendingPathComponent("\(id).jsonl")
                if fm.fileExists(atPath: candidate.path) {
                    if let attrs = try? fm.attributesOfItem(atPath: candidate.path),
                       let size = attrs[.size] as? NSNumber {
                        rec.transcriptURL = candidate
                        rec.byteSize += size.int64Value
                        rec.source = .merged
                        byCLI[id] = rec
                    }
                }
            }
        }

        progress?(ScanProgress(phase: "扫描其他只读数据源", current: 0, total: 0))
        let bytes = settings.indexEntireConversation ? Int.max : settings.fullTextMaxBytesPerSession
        let foreign = ForeignSessionScanner.load(
            settings: settings,
            includeBodies: includeBodies,
            maxBodyBytes: bytes,
            cache: cache
        )
        errors.append(contentsOf: foreign.errors)

        // 同一原生 ID 的多个候选只保留最近一条，避免重复写入和重复列表标识。
        let unique = Dictionary((Array(byCLI.values) + orphans + foreign.sessions).map { ($0.id, $0) }) {
            ($0.lastActivityAt ?? .distantPast) >= ($1.lastActivityAt ?? .distantPast) ? $0 : $1
        }
        let sessions = unique.values.sorted {
            let left = $0.lastActivityAt ?? .distantPast
            let right = $1.lastActivityAt ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
        var bodyByID = foreign.bodies
        let limit = includeBodies ? bytes : 0
        for (index, session) in sessions.enumerated() {
            if Task.isCancelled { break }
            progress?(ScanProgress(phase: "更新索引", current: index + 1, total: sessions.count))
            if session.provider == .opencode || session.provider == .antigravity { continue }
            _ = cache.needsBody(session, limit: limit)
            guard cache.changedBodies.contains(session.id) else { continue }
            let text = TranscriptStream.index(session, limit: limit, cache: cache)
            if !text.isEmpty { bodyByID[session.id] = text }
        }

        return ScanResult(sessions: sessions, bodyByID: bodyByID, errors: errors)
    }

    // MARK: - Desktop meta

    private struct DesktopMeta: Codable {
        var desktopSessionId: String
        var cliSessionId: String?
        var title: String
        var titleSource: String?
        var cwd: String?
        var model: String?
        var effort: String?
        var createdAt: Date?
        var lastActivityAt: Date?
        var isArchived: Bool
        var completedTurns: Int?
        var fileURL: URL
        var parseError: String?
    }

    private static func loadDesktopMetas(root: URL, cache: ScanCache, errors: inout [String]) -> [DesktopMeta] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            errors.append("未找到 Desktop 会话目录: \(root.path)")
            return []
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [DesktopMeta] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            guard name.hasPrefix("local_"), name.hasSuffix(".json") else { continue }
            do {
                let meta = try cache.header(url) {
                    let data = try Data(contentsOf: url)
                    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                    let desktopId = (obj["sessionId"] as? String) ?? name.replacingOccurrences(of: ".json", with: "")
                    let cli = obj["cliSessionId"] as? String
                    let title = (obj["title"] as? String) ?? ""
                    return DesktopMeta(
                        desktopSessionId: desktopId,
                        cliSessionId: cli,
                        title: title,
                        titleSource: obj["titleSource"] as? String,
                        cwd: obj["cwd"] as? String ?? obj["originCwd"] as? String,
                        model: obj["model"] as? String,
                        effort: obj["effort"] as? String,
                        createdAt: millisDate(obj["createdAt"]),
                        lastActivityAt: millisDate(obj["lastActivityAt"]) ?? millisDate(obj["lastFocusedAt"]),
                        isArchived: (obj["isArchived"] as? Bool) ?? false,
                        completedTurns: obj["completedTurns"] as? Int,
                        fileURL: url,
                        parseError: nil
                    )
                }
                result.append(meta)
            } catch {
                errors.append("解析失败 \(url.lastPathComponent): \(error.localizedDescription)")
                result.append(DesktopMeta(
                    desktopSessionId: name,
                    cliSessionId: nil,
                    title: name,
                    titleSource: nil,
                    cwd: nil,
                    model: nil,
                    effort: nil,
                    createdAt: nil,
                    lastActivityAt: nil,
                    isArchived: false,
                    completedTurns: nil,
                    fileURL: url,
                    parseError: error.localizedDescription
                ))
            }
        }
        return result
    }

    // MARK: - Transcripts

    private struct TranscriptInfo: Codable {
        var sessionId: String
        var fileURL: URL
        var byteSize: Int64
        var cwd: String?
        var gitBranch: String?
        var model: String?
        var createdAt: Date?
        var lastActivityAt: Date?
        var messageCount: Int
        var inferredTitle: String?
        var parseError: String?
    }

    private static func loadTranscripts(root: URL, cache: ScanCache, errors: inout [String]) -> [TranscriptInfo] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            errors.append("未找到 Claude Code projects 目录: \(root.path)")
            return []
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [TranscriptInfo] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            guard url.pathExtension == "jsonl" else { continue }
            let sessionId = url.deletingPathExtension().lastPathComponent
            let info = cache.header(url) {
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                let mtime = attrs?[.modificationDate] as? Date

                var info = TranscriptInfo(
                    sessionId: sessionId,
                    fileURL: url,
                    byteSize: size,
                    cwd: nil,
                    gitBranch: nil,
                    model: nil,
                    createdAt: nil,
                    lastActivityAt: mtime,
                    messageCount: 0,
                    inferredTitle: nil,
                    parseError: nil
                )
                parseTranscriptHeader(url: url, into: &info)
                return info
            }
            result.append(info)
        }
        return result
    }

    /// Read a limited prefix of the jsonl for metadata + first user text + customTitle.
    private static func parseTranscriptHeader(url: URL, into info: inout TranscriptInfo) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            info.parseError = "无法打开文件"
            return
        }
        defer { try? handle.close() }

        let maxBytes = 512 * 1024
        let data = handle.readData(ofLength: maxBytes)
        let text = String(decoding: data, as: UTF8.self)

        var userCount = 0
        var assistantCount = 0
        var firstUser: String?
        var customTitle: String?
        var firstTs: Date?
        var lastTs: Date?

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            if let ts = parseTimestamp(obj["timestamp"]) {
                if firstTs == nil { firstTs = ts }
                lastTs = ts
            }
            if info.cwd == nil, let cwd = obj["cwd"] as? String { info.cwd = cwd }
            if info.gitBranch == nil, let b = obj["gitBranch"] as? String { info.gitBranch = b }
            if let t = obj["customTitle"] as? String, !t.isEmpty { customTitle = t }
            if let type = obj["type"] as? String {
                if type == "user" {
                    userCount += 1
                    if firstUser == nil {
                        firstUser = extractUserText(obj)
                    }
                } else if type == "assistant" {
                    assistantCount += 1
                    if info.model == nil {
                        if let msg = obj["message"] as? [String: Any], let model = msg["model"] as? String {
                            info.model = model
                        }
                    }
                } else if type == "custom-title", let t = obj["customTitle"] as? String {
                    customTitle = t
                }
            }
        }
        info.messageCount = userCount + assistantCount
        info.createdAt = firstTs
        if let lastTs {
            info.lastActivityAt = max(info.lastActivityAt ?? .distantPast, lastTs)
        }
        if let customTitle, !customTitle.isEmpty {
            info.inferredTitle = customTitle
        } else if let firstUser {
            info.inferredTitle = summarize(firstUser)
        }
    }

    // MARK: - Helpers

    private static func extractUserText(_ obj: [String: Any]) -> String? {
        if let message = obj["message"] as? [String: Any] {
            return contentToString(message["content"])
        }
        return contentToString(obj["content"]) ?? obj["text"] as? String
    }

    private static func contentToString(_ content: Any?) -> String? {
        if let s = content as? String { return s }
        if let arr = content as? [Any] {
            var parts: [String] = []
            for item in arr {
                guard let dict = item as? [String: Any] else { continue }
                let type = dict["type"] as? String
                if type == "text", let t = dict["text"] as? String {
                    parts.append(t)
                }
            }
            let joined = parts.joined(separator: " ")
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func summarize(_ text: String) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 80 { return oneLine }
        let idx = oneLine.index(oneLine.startIndex, offsetBy: 80)
        return String(oneLine[..<idx]) + "…"
    }

    static func millisDate(_ value: Int64?) -> Date? {
        guard let value else { return nil }
        let n = Double(value)
        if n > 10_000_000_000 { return Date(timeIntervalSince1970: n / 1000) }
        return Date(timeIntervalSince1970: n)
    }

    static func millisDate(_ any: Any?) -> Date? {
        if let n = any as? Int64 {
            return millisDate(Optional(n))
        }
        if let n = any as? Double {
            // Heuristic: ms vs s
            if n > 10_000_000_000 { return Date(timeIntervalSince1970: n / 1000) }
            return Date(timeIntervalSince1970: n)
        }
        if let n = any as? Int {
            let d = Double(n)
            if d > 10_000_000_000 { return Date(timeIntervalSince1970: d / 1000) }
            return Date(timeIntervalSince1970: d)
        }
        if let n = any as? NSNumber {
            return millisDate(n.doubleValue)
        }
        return nil
    }

    static func parseTimestamp(_ any: Any?) -> Date? {
        if let s = any as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: s)
        }
        return millisDate(any)
    }

    static func projectName(from cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    static func projectSlug(for cwd: String) -> String {
        // Claude Code replaces non-alphanumeric with '-'
        let mapped = cwd.map { ch -> Character in
            if ch.isLetter || ch.isNumber { return ch }
            return "-"
        }
        return String(mapped)
    }
}
