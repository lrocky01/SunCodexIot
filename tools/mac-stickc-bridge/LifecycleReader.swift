import Foundation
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
    static func witness(peerPID: Int32) -> BackendWitness? {
        guard let peer = info(peerPID), peer.pbi_uid == getuid(), let executable = path(peerPID) else { return nil }
        let app = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard Bundle(url: app)?.bundleIdentifier == "com.openai.codex" else { return nil }
        let cli = app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path
        var pids = [Int32](repeating: 0, count: 256)
        guard proc_listchildpids(peerPID, &pids, Int32(pids.count * MemoryLayout<Int32>.size)) > 0,
              pids.last == 0 else { return nil }
        var children = [(Int32, proc_bsdinfo)]()
        for pid in pids where pid > 0 {
            guard let child = info(pid), child.pbi_ppid == UInt32(peerPID), child.pbi_uid == getuid(),
                  path(pid) == cli, isAppServer(pid) else { continue }
            children.append((pid, child))
        }
        guard !children.isEmpty else { return nil }
        func started(_ value: proc_bsdinfo) -> TimeInterval { Double(value.pbi_start_tvsec) + Double(value.pbi_start_tvusec) / 1_000_000 }
        let generation = (["\(peerPID):\(peer.pbi_start_tvsec):\(peer.pbi_start_tvusec)"] + children.sorted { $0.0 < $1.0 }.map {
            "\($0.0):\($0.1.pbi_start_tvsec):\($0.1.pbi_start_tvusec)"
        }).joined(separator: "/")
        return BackendWitness(generation: generation, startedAt: Date(timeIntervalSince1970: ([started(peer)] + children.map { started($0.1) }).max()!))
    }
}

// Owned by the IPC background queue. Vnode callbacks only set a locked dirty flag.
final class LifecycleReader {
    static let tailLimit = 4 * 1024 * 1024
    static let lineLimit = 256 * 1024
    private let home: URL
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
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")) { self.home = home }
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
                    if count>Self.lineLimit-carry.count {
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
}
