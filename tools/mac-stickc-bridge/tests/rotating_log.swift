import Foundation

func waitForLog(_ log: RotatingLog) {
    let done=DispatchSemaphore(value:0)
    log.flush { done.signal() }
    precondition(done.wait(timeout:.now()+10) == .success)
}
let root=FileManager.default.temporaryDirectory.appendingPathComponent("stickc-log-test-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at:root) }
let fm=FileManager.default
let dir=root.appendingPathComponent("rotation")
let log=RotatingLog(directory:dir,maxBytes:128,archives:2)
for n in 0..<30 { log.append("line-\(n)",at:Date(timeIntervalSince1970:0)) }
waitForLog(log)
let files=try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
precondition(files.count==3,"Exactly active plus configured archives")
for file in files {
    let attr=try fm.attributesOfItem(atPath:file.path)
    precondition((attr[.size] as! NSNumber).intValue<=128,"Every file is bounded")
    precondition((attr[.posixPermissions] as! NSNumber).intValue==0o600)
}
let latest=try String(contentsOf:dir.appendingPathComponent("bridge.log"),encoding:.utf8)
precondition(latest.contains("line-29"))
let order=try ["bridge.2.log","bridge.1.log","bridge.log"].map {
    try String(contentsOf:dir.appendingPathComponent($0),encoding:.utf8)
}.joined()
let numbers=order.split(separator:"\n").map { Int($0.split(separator:"-").last!)! }
precondition(numbers==numbers.sorted(),"History stays in chronological order")
let mode=try fm.attributesOfItem(atPath:dir.path)[.posixPermissions] as! NSNumber
precondition(mode.intValue==0o700)

let old=root.appendingPathComponent("old")
try fm.createDirectory(at:old,withIntermediateDirectories:true)
let oldFile=old.appendingPathComponent("bridge.log")
try Data(String(repeating:"existing complete line\n",count:100).utf8).write(to:oldFile)
let evidence=old.appendingPathComponent("input-diag-keep.jsonl")
let saved=Data("keep all diagnosis".utf8);try saved.write(to:evidence)
let bounded=RotatingLog(directory:old,maxBytes:128,archives:2)
bounded.append("first after upgrade");waitForLog(bounded)
let retained=try Data(contentsOf:evidence)
precondition(retained==saved,"Diagnostic evidence is not pruned")
for name in ["bridge.log","bridge.1.log","bridge.2.log"] {
    let p=old.appendingPathComponent(name)
    if fm.fileExists(atPath:p.path) {
        let count=try Data(contentsOf:p).count
        precondition(count<=128,"Old unbounded log also shrinks")
    }
}

// A deliberately blocked utility queue proves append neither waits for disk nor
// queues arbitrarily many retained messages. This is a test fixture, not a delay
// introduced into the real application.
let queue=DispatchQueue(label:"test.blocked-writer")
let blocked=DispatchSemaphore(value:0);queue.async { blocked.wait() }
let busy=RotatingLog(directory:root.appendingPathComponent("busy"),maxBytes:128,archives:2,pendingLimit:256,queue:queue)
for n in 0..<1000 { busy.append("busy-\(n)") }
precondition(busy.status.contains("省略"),"Queue is bounded under slow storage")
blocked.signal();waitForLog(busy)
let outside=root.appendingPathComponent("outside.txt");try Data("unchanged".utf8).write(to:outside)
let unsafe=root.appendingPathComponent("symlink")
try fm.createDirectory(at:unsafe,withIntermediateDirectories:true)
try fm.createSymbolicLink(at:unsafe.appendingPathComponent("bridge.log"),withDestinationURL:outside)
let invalid=RotatingLog(directory:unsafe,maxBytes:128,archives:2)
invalid.append("must fail");waitForLog(invalid)
precondition(invalid.status.contains("失败"))
let untouched=try String(contentsOf:outside,encoding:.utf8)
precondition(untouched=="unchanged")
print("PASS: log retention/order, upgrade tail, private permissions, bounded asynchronous queue, evidence retention and symlink refusal")
