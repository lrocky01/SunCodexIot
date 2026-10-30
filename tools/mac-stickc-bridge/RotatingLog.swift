import Foundation

// Only routine app logs use this writer. Input diagnostics and saved investigation
// evidence have separate lifetimes and are never pruned here.
final class RotatingLog {
    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/StickCBridge")
    }
    let directory: URL
    private let maxBytes: Int
    private let archives: Int
    private let pendingLimit: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pendingBytes = 0
    private var dropped = 0
    private var errorText: String?
    private var handle: FileHandle?
    private var size = 0
    private let formatter = ISO8601DateFormatter()

    init(directory: URL = RotatingLog.defaultDirectory, maxBytes: Int = 2*1024*1024,
         archives: Int = 3, pendingLimit: Int = 256*1024,
         queue: DispatchQueue = DispatchQueue(label: "StickC.routine-log", qos: .utility)) {
        precondition(maxBytes >= 64 && archives >= 1 && pendingLimit >= 64)
        self.directory=directory;self.maxBytes=maxBytes;self.archives=archives
        self.pendingLimit=pendingLimit;self.queue=queue
    }
    var status: String {
        lock.lock();defer { lock.unlock() }
        if let errorText=errorText { return "日志写入失败：\(errorText)" }
        return "日常日志最多8MB；诊断记录保留"+(dropped>0 ? "（繁忙时省略\(dropped)条）":"")
    }
    func append(_ message: String, at date: Date = Date()) {
        // Reserve before enqueueing, so a slow/full disk cannot grow the queue
        // without bound or block Bluetooth callbacks and the pointer timer.
        let cost=min(message.utf8.count,16384)+64
        lock.lock()
        guard errorText == nil,pendingBytes+cost<=pendingLimit else { dropped+=1;lock.unlock();return }
        pendingBytes+=cost;lock.unlock()
        let bounded=message.utf8.count<=16384 ? message:"[oversized log message omitted]"
        queue.async { [self] in
            defer { lock.lock();pendingBytes-=cost;lock.unlock() }
            lock.lock();let failed=errorText != nil;lock.unlock()
            guard !failed else { return }
            do {
                let data=Data("\(formatter.string(from:date)) \(bounded)\n".utf8)
                guard data.count<=maxBytes else { lock.lock();dropped+=1;lock.unlock();return }
                try prepare()
                if size+data.count>maxBytes { try rotate() }
                try handle?.write(contentsOf:data);size+=data.count
            } catch {
                try? handle?.close();handle=nil
                lock.lock();errorText=error.localizedDescription;lock.unlock()
            }
        }
    }
    // Queue barrier without main-thread waiting or a new control-path delay.
    func flush(_ completion: @escaping () -> Void) { queue.async { completion() } }
    private func url(_ archive: Int = 0) -> URL {
        directory.appendingPathComponent(archive==0 ? "bridge.log":"bridge.\(archive).log")
    }
    private func prepare() throws {
        guard handle == nil else { return }
        let fm=FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        for n in 0...archives {
            let file=url(n)
            guard fm.fileExists(atPath:file.path) else { continue }
            let attributes=try fm.attributesOfItem(atPath:file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw NSError(domain:"StickCLog",code:1,userInfo:[NSLocalizedDescriptionKey:"日志目标不是普通文件"])
            }
            // A previous unbounded version may have left a larger file. The
            // installer backs it up first; retain a complete-line bounded tail.
            if ((attributes[.size] as? NSNumber)?.intValue ?? 0) > maxBytes {
                let read=try FileHandle(forReadingFrom:file)
                let end=try read.seekToEnd()
                try read.seek(toOffset:end-UInt64(maxBytes))
                var tail=try read.readToEnd() ?? Data();try read.close()
                if let newline=tail.firstIndex(of:10) { tail=tail.suffix(from:tail.index(after:newline)) }
                else { tail=Data() }
                try tail.write(to:file,options:.atomic)
            }
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        }
        if !fm.fileExists(atPath:url().path) {
            guard fm.createFile(atPath:url().path,contents:nil,attributes:[.posixPermissions:0o600]) else {
                throw NSError(domain:"StickCLog",code:2,userInfo:[NSLocalizedDescriptionKey:"无法创建日志"])
            }
        }
        handle=try FileHandle(forWritingTo:url());size=Int(try handle!.seekToEnd())
    }
    private func rotate() throws {
        try handle?.close();handle=nil
        let fm=FileManager.default
        if fm.fileExists(atPath:url(archives).path) { try fm.removeItem(at:url(archives)) }
        if archives>1 {
            for n in stride(from:archives-1,through:1,by:-1) {
                if fm.fileExists(atPath:url(n).path) { try fm.moveItem(at:url(n),to:url(n+1)) }
            }
        }
        if fm.fileExists(atPath:url().path) { try fm.moveItem(at:url(),to:url(1)) }
        try prepare()
    }
    deinit { try? handle?.close() }
}
