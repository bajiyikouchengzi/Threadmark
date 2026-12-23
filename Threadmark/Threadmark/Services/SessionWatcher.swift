import CoreServices
import Foundation

/// 监听数据源而非应用索引目录。事件只是刷新提示，是否需要解析由文件指纹决定。
final class SessionWatcher {
    private var stream: FSEventStreamRef?
    private var watched: [String] = []
    private var pending: DispatchWorkItem?
    private var firstEvent: Date?
    private var databaseName: String?
    var onChange: (() -> Void)?

    private final class Callback {
        weak var watcher: SessionWatcher?
    }

    deinit { stop() }

    func stop() {
        pending?.cancel()
        pending = nil
        firstEvent = nil
        watched = []
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    @discardableResult
    func configure(_ settings: AppSettings) -> Bool {
        databaseName = settings.scanOpenCode ? settings.openCodeDatabaseURL.lastPathComponent : nil
        let paths = settings.watchForChanges ? Self.directories(settings) : []
        if paths == watched { return true }
        stop()
        guard !paths.isEmpty else { return true }

        let callback = Callback()
        callback.watcher = self
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<Callback>.fromOpaque(pointer!).retain()
                return pointer
            },
            release: { pointer in
                Unmanaged<Callback>.fromOpaque(pointer!).release()
            },
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let created = FSEventStreamCreate(
            nil,
            { _, context, count, paths, eventFlags, _ in
                guard let context else { return }
                let callback = Unmanaged<Callback>.fromOpaque(context).takeUnretainedValue()
                guard let watcher = callback.watcher else { return }
                let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                for index in 0..<count {
                    let flags = Int(eventFlags[index])
                    let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                    let directory = flags & kFSEventStreamEventFlagItemIsDir != 0
                    let path = String(cString: names[index])
                    if flags & rescan != 0 || directory || watcher.isRelevant(path) {
                        watcher.schedule()
                        return
                    }
                }
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.35,
            FSEventStreamCreateFlags(flags)
        ) else { return false }
        FSEventStreamSetDispatchQueue(created, .main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        watched = paths
        return true
    }

    static func directories(_ settings: AppSettings) -> [String] {
        var urls = [settings.projectsDir] + settings.codeSessionsDirs
        if settings.scanCodex {
            urls.append(settings.codexHomeURL.appendingPathComponent("sessions"))
            urls.append(settings.codexHomeURL.appendingPathComponent("archived_sessions"))
        }
        if settings.scanGrok { urls.append(settings.grokHomeURL.appendingPathComponent("sessions")) }
        if settings.scanOpenCode { urls.append(settings.openCodeDatabaseURL.deletingLastPathComponent()) }
        if settings.scanAntigravity {
            let path = PathDetector.expand(settings.antigravityHome)
            if !path.isEmpty {
                let base = URL(fileURLWithPath: path, isDirectory: true)
                let roots = settings.antigravityRoots
                if roots == [base] {
                    urls.append(base)
                } else {
                    for name in ["antigravity", "antigravity-ide", "antigravity-cli"] {
                        urls.append(base.appendingPathComponent(name, isDirectory: true))
                    }
                }
            }
        }

        let fm = FileManager.default
        let paths = urls.compactMap { url -> String? in
            // 首次启动时会话目录可能尚未创建，最多回退一级，不递归监听整个用户目录。
            var dir = url.resolvingSymlinksInPath()
            if !fm.fileExists(atPath: dir.path) { dir.deleteLastPathComponent() }
            guard dir.path != "/", dir.path != fm.homeDirectoryForCurrentUser.path,
                  fm.fileExists(atPath: dir.path) else { return nil }
            return dir.path
        }
        return Set(paths).sorted()
    }

    private func isRelevant(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if let databaseName, name == databaseName || name == databaseName + "-wal" { return true }
        if name == "usage.json" || name == "summary.json" || (name.hasPrefix("local_") && name.hasSuffix(".json")) { return true }
        return [".jsonl", ".jsonl.zst", ".db", ".db-wal", ".pb"]
            .contains(where: name.hasSuffix)
    }

    private func schedule() {
        // 写入突发时合并事件；持续输出也至多等待约三秒，避免一直推迟更新。
        let start = firstEvent ?? Date()
        firstEvent = start
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.firstEvent = nil
            self?.onChange?()
        }
        pending = item
        let delay = min(0.55, max(0, 3 + start.timeIntervalSinceNow))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
