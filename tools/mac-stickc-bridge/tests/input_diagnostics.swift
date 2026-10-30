import Foundation

func testInputDiagnostics() {
    let trace=BridgeInputDiagnostics(watchdogEnabled:false)
    var data=Data([3,5,0,0]);data.append(Data(repeating:0,count:12));data.append(contentsOf:[100,0,0,0])
    let moving=ControllerFrame(data)!
    let now=BridgeInputDiagnostics.nowUS()
    trace.input(moving,receivedUS:now,accepted:true)
    trace.pointer(moving,at:now+1000,gapUS:16667,ageMS:190,reason:"stale-or-missing")
    data[16]=0
    let stopped=ControllerFrame(data)!
    trace.input(stopped,receivedUS:now+2000,accepted:true)
    trace.pointer(stopped,at:now+3000,gapUS:16667,ageMS:1,reason:"neutral")
    let count=trace.snapshotForTesting().count
    for i in 0..<100 { trace.pointer(stopped,at:now+4000+UInt64(i),gapUS:16667,ageMS:1,reason:"neutral") }
    assert(trace.snapshotForTesting().count==count,"Idle pointer ticks must not evict motion evidence")
    assert(trace.snapshotForTesting().contains { $0["reason"] as? String == "stale-or-missing" })
    for i in 0..<9000 { trace.input(stopped,receivedUS:now+5000+UInt64(i),accepted:true) }
    assert(trace.snapshotForTesting().count==8192,"Actual logger must stay bounded")
    let directory=FileManager.default.temporaryDirectory.appendingPathComponent("stickc-diagnostics-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at:directory) }
    let saved=DispatchSemaphore(value:0)
    var result:Result<URL,Error>?
    trace.stop(directory:directory) { result=$0;saved.signal() }
    assert(saved.wait(timeout:.now()+10) == .success,"Background file writer must complete")
    guard case .success(let file)=result else { fatalError("Trace write failed") }
    let lines=try! String(contentsOf:file,encoding:.utf8).split(separator:"\n")
    assert(lines.count==8194,"Startup/finish remain present after ring wraps")
    let footer=try! JSONSerialization.jsonObject(with:Data(lines.last!.utf8)) as! [String:Any]
    assert(footer["event"] as? String == "finish" && (footer["overwritten_records"] as? Int ?? 0)>0)
    let permissions=(try! FileManager.default.attributesOfItem(atPath:file.path))[.posixPermissions] as! NSNumber
    assert(permissions.intValue==0o600,"Diagnostic payload stays private")
    let before=trace.snapshotForTesting().count
    trace.input(moving,receivedUS:now+20000,accepted:true)
    assert(trace.snapshotForTesting().count==before,"Stopped capture must not resume implicitly")
    print("PASS: optional Bridge input diagnostics, bounded motion evidence, background flush and private file permissions")
}
