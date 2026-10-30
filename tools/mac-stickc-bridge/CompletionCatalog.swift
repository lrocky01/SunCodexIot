import Foundation

enum CompletionPhase: Equatable { case active, complete, unknown }
struct CompletionSignal {
    let phase: CompletionPhase
    let at: Date
    static func decode(_ data: Data) -> CompletionSignal? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["type"] as? String == "event_msg", let p = root["payload"] as? [String: Any],
              let type = p["type"] as? String, let stamp = root["timestamp"] as? String,
              let at = parseTime(stamp) else { return nil }
        switch type {
        case "task_started", "turn_started": return CompletionSignal(phase: .active, at: at)
        case "task_complete", "turn_complete": return CompletionSignal(phase: .complete, at: at)
        case "turn_aborted", "task_failed", "error": return CompletionSignal(phase: .unknown, at: at)
        default: return nil
        }
    }
    static func parseTime(_ value: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
struct CompletedChat {
    let id: UUID
    let completedAt: Date
    let file: URL
    let modified: Date
}
// Reads only local desktop rollout lifecycle records. It neither resumes a chat
// nor stores messages, reasoning, tool output or credentials.
final class CompletionCatalog {
    private struct Cache { let modified: Date; let desktop: Bool; let signal: CompletionSignal? }
    private var cache = [URL: Cache]()
    private var lastOpened: UUID?
    private var newestSeen: Date?
    let root: URL
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")) { self.root = root }
    func scan() -> [CompletedChat] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let cutoff = Date().addingTimeInterval(-48*3600)
        var files = [(URL, Date, Int)]()
        for case let file as URL in enumerator {
            guard file.pathExtension == "jsonl", let v = try? file.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true, v.isSymbolicLink != true, let modified = v.contentModificationDate,
                  modified >= cutoff, let size = v.fileSize else { continue }
            files.append((file, modified, size))
        }
        files.sort { $0.1 > $1.1 }
        var result = [CompletedChat]()
        for (file, modified, size) in files.prefix(80) {
            let basename = file.deletingPathExtension().lastPathComponent
            guard basename.count >= 36, let id = UUID(uuidString: String(basename.suffix(36))) else { continue }
            var entry = cache[file]
            if entry?.modified != modified {
                guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                var desktop = entry?.desktop
                if desktop == nil {
                    var header = Data()
                    while header.count < 1_048_576 && !header.contains(10) {
                        guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else { break }
                        header.append(chunk)
                    }
                    let first = Data(header.prefix { $0 != 10 })
                    if let record = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
                       let payload = record["payload"] as? [String: Any] {
                        desktop = record["type"] as? String == "session_meta" && payload["originator"] as? String == "Codex Desktop" && payload["source"] is String
                    } else { desktop = false }
                }
                guard desktop == true else { cache[file] = Cache(modified: modified, desktop: false, signal: nil); continue }
                let start = max(0, size-524288)
                try? handle.seek(toOffset: UInt64(start))
                let tail = (try? handle.read(upToCount: 524288)) ?? Data()
                guard tail.last == 10 else {
                    cache[file]=Cache(modified:modified,desktop:true,signal:nil);continue
                }
                var lines = tail.split(separator: 10)
                if start > 0 && !lines.isEmpty { lines.removeFirst() }
                // No recognized lifecycle marker means unknown, never inferred idle.
                var signal: CompletionSignal?
                for line in lines { if let next = CompletionSignal.decode(Data(line)) { signal = next } }
                entry = Cache(modified: modified, desktop: true, signal: signal); cache[file] = entry
            }
            guard let e = entry, e.desktop, let signal = e.signal, signal.phase == .complete,
                  signal.at >= cutoff else { continue }
            result.append(CompletedChat(id: id, completedAt: signal.at, file: file, modified: modified))
        }
        return result.sorted { $0.completedAt > $1.completedAt }
    }
    func next() -> CompletedChat? {
        let rows = scan(); guard !rows.isEmpty else { return nil }
        let newer = newestSeen.map { rows[0].completedAt > $0 } ?? true
        let index = newer ? 0 : (lastOpened.flatMap { previous in rows.firstIndex { $0.id == previous } }.map { ($0+1) % rows.count } ?? 0)
        newestSeen=rows[0].completedAt
        let item = rows[index]
        guard (try? item.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) == item.modified else { return nil }
        lastOpened = item.id; return item
    }
}
