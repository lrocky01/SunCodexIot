import Foundation
import AppKit
import Darwin
import SQLite3

enum DesktopBackend {
    private static func info(_ pid: Int32) -> proc_bsdinfo? {
        var value = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &value, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              value.pbi_status != 5 else { return nil }
        return value
    }
    private static func path(_ pid: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
        return String(cString: bytes)
    }
    private static func isAppServer(_ pid: Int32) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 262144 else { return false }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return false }
        let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, argc < 1024 else { return false }
        var index = 4
        while index < size && bytes[index] != 0 { index += 1 } // Kernel executable path.
        while index < size && bytes[index] == 0 { index += 1 }
        var args = [String]()
        for _ in 0..<argc {
            guard index < size else { return false }
            let start = index
            while index < size && bytes[index] != 0 { index += 1 }
            guard index < size, let arg = String(bytes: bytes[start..<index], encoding: .utf8) else { return false }
            args.append(arg); index += 1
        }
        return args.dropFirst().contains("app-server") // No environment is parsed or retained.
    }
    private static func started(_ value: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: Double(value.pbi_start_tvsec) + Double(value.pbi_start_tvusec) / 1_000_000)
    }
    private static func generation(_ pid: Int32, _ value: proc_bsdinfo) -> String {
        "\(pid):\(value.pbi_start_tvsec):\(value.pbi_start_tvusec)"
    }
    private static func children(_ pid: Int32) -> [Int32]? {
        var pids = [Int32](repeating: 0, count: 256)
        let result = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard result >= 0, pids.last == 0 else { return nil }
        return pids.filter { $0 > 0 }
    }
    static func witness(peerPID: Int32) -> BackendWitness? {
        guard let peer = info(peerPID), peer.pbi_uid == getuid(), let executable = path(peerPID) else { return nil }
        let app = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard Bundle(url: app)?.bundleIdentifier == "com.openai.codex" else { return nil }
        let cli = app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path
        guard let pids = children(peerPID) else { return nil }
        var children = [(Int32, proc_bsdinfo)]()
        for pid in pids where pid > 0 {
            guard let child = info(pid), child.pbi_ppid == UInt32(peerPID), child.pbi_uid == getuid(),
                  path(pid) == cli, isAppServer(pid) else { continue }
            children.append((pid, child))
        }
        guard !children.isEmpty else { return nil }
        let identity = ([generation(peerPID, peer)] + children.sorted { $0.0 < $1.0 }.map {
            generation($0.0, $0.1)
        }).joined(separator: "/")
        return BackendWitness(generation: identity, startedAt: children.map { started($0.1) }.reduce(started(peer), max))
    }
    static func holdsWritableFile(_ pid: Int32, device: dev_t, inode: ino_t) -> Bool {
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 2048)
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard bytes > 0, Int(bytes) < descriptors.count * stride, Int(bytes) % stride == 0 else { return false }
        return descriptors.prefix(Int(bytes) / stride).contains { entry in
            guard entry.proc_fdtype == PROX_FDTYPE_VNODE else { return false }
            var file = vnode_fdinfo()
            let size = Int32(MemoryLayout<vnode_fdinfo>.size)
            return proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEINFO, &file, size) == size
                && file.pfi.fi_openflags & UInt32(FWRITE) != 0
                && file.pvi.vi_stat.vst_dev == UInt32(bitPattern: device)
                && file.pvi.vi_stat.vst_ino == inode
        }
    }
    // Current desktop builds run app-server below an Electron worker. The
    // writable vnode identifies the specific chat without attaching to stdio.
    static func witness(device: dev_t, inode: ino_t) -> BackendWitness? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        guard apps.count == 1, let app = apps.first, let bundle = app.bundleURL,
              let desktop = info(app.processIdentifier), desktop.pbi_uid == getuid(),
              let entry = app.executableURL, path(app.processIdentifier) == entry.path else { return nil }
        let cli = bundle.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path
        var parents = [app.processIdentifier]
        var cursor = 0
        var owner: BackendWitness?
        while cursor < parents.count {
            let parent = parents[cursor]
            cursor += 1
            guard let pids = children(parent), parents.count + pids.count <= 256 else { return nil }
            for pid in pids {
                guard let child = info(pid), child.pbi_ppid == UInt32(parent), child.pbi_uid == getuid(),
                      let executable = path(pid), executable.hasPrefix(bundle.path + "/") else { continue }
                if executable != cli {
                    parents.append(pid)
                    continue
                }
                guard isAppServer(pid), holdsWritableFile(pid, device: device, inode: inode),
                      let stillRunning = info(pid), generation(pid, stillRunning) == generation(pid, child),
                      stillRunning.pbi_ppid == child.pbi_ppid else { continue }
                guard owner == nil else { return nil }
                owner = BackendWitness(generation: generation(app.processIdentifier, desktop) + "/" + generation(pid, child),
                                       startedAt: max(started(desktop), started(child)))
            }
        }
        guard let current = info(app.processIdentifier),
              generation(app.processIdentifier, current) == generation(app.processIdentifier, desktop) else { return nil }
        return owner
    }
}

// Owned by the IPC background queue. Vnode callbacks only set a locked dirty flag.
final class LifecycleReader {
    static let tailLimit = 4 * 1024 * 1024
    static let lineLimit = 256 * 1024
    private let home: URL
    private let recordLimit: Int
    private var target: UUID?
    private var descriptor: Int32 = -1
    private var filePath = ""
    private var device: dev_t = 0, inode: ino_t = 0
    private var offset: Int64 = 0
    private var carry = Data(), dropping = false
    private var anchor = Data()
    private(set) var projection = LifecycleProjection()
    private(set) var modifiedAt = Date.distantPast
    private(set) var bytesRead = 0
    private var source: DispatchSourceFileSystemObject?
    private let dirtyLock = NSLock()
    private var dirty = true
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
         recordLimit: Int = LifecycleReader.lineLimit) {
        self.home = home
        self.recordLimit = min(recordLimit, Self.tailLimit)
    }
    deinit { reset() }
    func reset() {
        if let source = source { source.cancel() } else if descriptor >= 0 { close(descriptor) }
        source = nil; descriptor = -1; target = nil; filePath = ""; offset = 0
        carry.removeAll(); anchor.removeAll(); dropping = false; projection = LifecycleProjection(); modifiedAt = .distantPast
    }
    private func catalogPath(_ id: UUID) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(home.appendingPathComponent("state_5.sqlite").path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let connection = db else {
            if let db = db { sqlite3_close(db) }; return nil
        }
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 100)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT rollout_path FROM threads WHERE id=? AND originator='Codex Desktop'", -1, &statement, nil) == SQLITE_OK, let statement = statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, id.uuidString.lowercased(), -1, transient) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else { return nil }
        let candidate = URL(fileURLWithPath: String(cString: raw)).resolvingSymlinksInPath().path
        guard ["sessions", "archived_sessions"].contains(where: { candidate.hasPrefix(home.appendingPathComponent($0).resolvingSymlinksInPath().path + "/") }) else { return nil }
        return candidate
    }
    private func read(_ position: Int64, count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let n = pread(descriptor, &bytes, count, off_t(position))
        guard n == count else { throw IPCFrameError.invalidLength }
        bytesRead += n; return Data(bytes.prefix(n))
    }
    private func openTarget(_ id: UUID) throws {
        guard let path = catalogPath(id) else { throw IPCFrameError.invalidLength }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw IPCFrameError.invalidLength }
        descriptor = fd
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG, attributes.st_uid == getuid() else { throw IPCFrameError.invalidLength }
        let header = try read(0, count: Int(min(65536, attributes.st_size)))
        guard let newline = header.firstIndex(of: 10),
              let row = try JSONSerialization.jsonObject(with: header.prefix(upTo: newline)) as? [String: Any],
              row["type"] as? String == "session_meta", let payload = row["payload"] as? [String: Any],
              (payload["id"] as? String).flatMap(UUID.init(uuidString:)) == id else { throw IPCFrameError.invalidJSON }
        target = id; filePath = path; device = attributes.st_dev; inode = attributes.st_ino
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: .global(qos: .utility))
        watcher.setEventHandler { [weak self] in
            guard let self = self else { return }; self.dirtyLock.lock(); self.dirty = true; self.dirtyLock.unlock()
        }
        watcher.setCancelHandler { close(fd) }; source = watcher; watcher.resume()
        try bootstrap(size: attributes.st_size)
    }
    private func bootstrap(size: Int64) throws {
        projection = LifecycleProjection(); carry.removeAll(); dropping = false
        let start = max(0, size - Int64(Self.tailLimit))
        var data = try read(start, count: Int(size - start))
        if start > 0 {
            let preceding = try read(start - 1, count: 1)
            if preceding.first != 10 {
                if let newline = data.firstIndex(of: 10) { data.removeSubrange(...newline) }
                else { data.removeAll(); dropping = true }
            }
        }
        feed(data); offset = size
        anchor = try read(max(0, offset - 64), count: Int(min(64, offset)))
    }
    private func feed(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base=raw.baseAddress else { return }
            var cursor=0
            while cursor<raw.count {
                let newline=memchr(base.advanced(by:cursor),10,raw.count-cursor)
                let end=newline.map { base.distance(to:$0) } ?? raw.count
                if !dropping {
                    let count=end-cursor
                    if count>recordLimit-carry.count {
                        carry.removeAll(keepingCapacity:true);dropping=true;projection.invalidate()
                    } else {
                        carry.append(contentsOf:UnsafeRawBufferPointer(start:base.advanced(by:cursor),count:count))
                    }
                }
                guard newline != nil else { break }
                if !dropping, !carry.isEmpty {
                    if let row = (try? JSONSerialization.jsonObject(with: carry)) as? [String: Any] { projection.consume(row) }
                    else { projection.invalidate() }
                }
                carry.removeAll(keepingCapacity: true); dropping = false
                cursor=end+1
            }
        }
        // Never turn an incomplete trailing start/end into a state update.
    }
    func poll(_ id: UUID) -> LifecycleProjection? {
        do {
            if target != id { reset(); try openTarget(id) }
            var attributes = stat(), current = stat()
            guard descriptor >= 0, fstat(descriptor, &attributes) == 0, lstat(filePath, &current) == 0,
                  current.st_dev == device, current.st_ino == inode,
                  attributes.st_size >= offset else { reset(); return nil }
            dirtyLock.lock(); let changed = dirty; dirty = false; dirtyLock.unlock()
            let previousModified = modifiedAt
            modifiedAt = Date(timeIntervalSince1970: Double(attributes.st_mtimespec.tv_sec) + Double(attributes.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard try read(max(0, offset - 64), count: anchor.count) == anchor else { reset(); return nil }
            if attributes.st_size > offset {
                if attributes.st_size - offset > Self.tailLimit { try bootstrap(size: attributes.st_size) }
                else {
                    let bytes = try read(offset, count: Int(attributes.st_size - offset))
                    offset += Int64(bytes.count); feed(bytes)
                    anchor = try read(max(0, offset - 64), count: Int(min(64, offset)))
                }
            } else if changed && previousModified != .distantPast && previousModified != modifiedAt { reset(); return nil }
            var result = projection
            if !carry.isEmpty || dropping { result.invalidate() }
            return result
        } catch { reset(); return nil }
    }
    // The history DB supplies an offset, not an unconditional state. A single
    // SQLite snapshot must cover the exact rollout length observed by poll().
    func indexedBaseline(_ id: UUID) -> LifecycleProjection? {
        guard offset > Self.tailLimit, projection.missingBaseline else { return nil }
        return indexedTurn(id, confirming: nil)
    }

    // Only an independently confirmed normal completion may cross a desktop
    // restart. A live writer remains necessary even for read-only old chats.
    func confirmsHistoricalCompletion(_ id: UUID, candidate: LifecycleProjection,
                                      writer: BackendWitness?, now: Date) -> Bool {
        guard let writer, candidate.state == .idle, candidate.eventAt < writer.startedAt,
              writer.startedAt <= now, modifiedAt <= now.addingTimeInterval(2) else { return false }
        return indexedTurn(id, confirming: candidate) != nil
    }

    private func indexedTurn(_ id: UUID, confirming prior: LifecycleProjection?) -> LifecycleProjection? {
        guard target == id, descriptor >= 0, carry.isEmpty, !dropping else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = home.appendingPathComponent("thread_history_1.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 50)
        let sql = """
            SELECT t.turn_id, t.status, t.rollout_byte_offset, t.rollout_end_byte_offset,
                   t.completed_at, t.error_json IS NOT NULL AND t.error_json <> 'null'
            FROM thread_turns t JOIN thread_history_projection_state p ON p.thread_id=t.thread_id
            WHERE t.thread_id=? AND p.next_rollout_byte_offset=?
            ORDER BY t.rollout_ordinal DESC LIMIT 1
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, id.uuidString.lowercased(), -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(stmt, 2, offset) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW,
              let raw = sqlite3_column_text(stmt, 0), let turn = UUID(uuidString: String(cString: raw)),
              let statusText = sqlite3_column_text(stmt, 1), sqlite3_column_type(stmt, 2) == SQLITE_INTEGER else { return nil }
        let status = String(cString: statusText)
        if prior != nil && status != "completed" { return nil }
        let start = sqlite3_column_int64(stmt, 2)
        guard start > 0, start < offset else { return nil }
        let hasError = sqlite3_column_int(stmt, 5) != 0
        let expected: CodexRunState
        let bytes: Data?
        switch status {
        case "inProgress":
            guard !hasError, sqlite3_column_type(stmt, 3) == SQLITE_NULL,
                  sqlite3_column_type(stmt, 4) == SQLITE_NULL else { return nil }
            expected = .running
            bytes = try? indexedEvent(at: start, ending: false)
        case "completed", "interrupted", "failed":
            guard sqlite3_column_type(stmt, 3) == SQLITE_INTEGER, sqlite3_column_type(stmt, 4) == SQLITE_INTEGER,
                  !hasError || status == "failed" else { return nil }
            let end = sqlite3_column_int64(stmt, 3)
            guard end > start, end <= offset else { return nil }
            if prior != nil, (try? onlySettingsAfterCompletion(end)) != true { return nil }
            expected = status == "failed" ? .error : .idle
            bytes = try? indexedEvent(at: end, ending: true)
        default: return nil
        }
        guard let bytes, let row = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let payload = row["payload"] as? [String: Any],
              let kind = payload["type"] as? String else { return nil }
        if status == "completed" && kind != "task_complete" || status == "interrupted" && kind != "turn_aborted" { return nil }
        var candidate = LifecycleProjection()
        candidate.consume(row)
        if let prior, candidate.turn != prior.turn || candidate.eventAt != prior.eventAt { return nil }
        var latest = stat()
        guard candidate.turn == turn, candidate.state == expected,
              lstat(filePath, &latest) == 0, latest.st_dev == device, latest.st_ino == inode,
              latest.st_size == offset,
              modifiedAt == Date(timeIntervalSince1970: Double(latest.st_mtimespec.tv_sec) + Double(latest.st_mtimespec.tv_nsec) / 1_000_000_000)
        else { return nil }
        return candidate
    }

    // Reopening an old chat can append settings receipts without starting a
    // turn. Require complete, recognized records all the way to the watermark.
    private func onlySettingsAfterCompletion(_ end: Int64) throws -> Bool {
        let count = offset - end
        if count == 0 { return true }
        guard count > 0, count <= 65536 else { return false }
        let suffix = try read(end, count: Int(count))
        guard suffix.last == 10 else { return false }
        return suffix.dropLast().split(separator: 10, omittingEmptySubsequences: false).allSatisfy { line in
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  row["type"] as? String == "event_msg",
                  let payload = row["payload"] as? [String: Any] else { return false }
            return payload["type"] as? String == "thread_settings_applied"
        }
    }

    private func indexedEvent(at position: Int64, ending: Bool) throws -> Data? {
        if ending {
            let length = Int(min(position, 65536))
            let bytes = try read(position - Int64(length), count: length)
            guard bytes.last == 10, let newline = bytes.dropLast().lastIndex(of: 10) else { return nil }
            return Data(bytes[(newline + 1)..<(bytes.endIndex - 1)])
        }
        guard try read(position - 1, count: 1).first == 10 else { return nil }
        let bytes = try read(position, count: Int(min(offset - position, 65536)))
        guard let newline = bytes.firstIndex(of: 10) else { return nil }
        return bytes.prefix(upTo: newline)
    }

    func writerWitness() -> BackendWitness? {
        guard descriptor >= 0 else { return nil }
        return DesktopBackend.witness(device: device, inode: inode)
    }
}
