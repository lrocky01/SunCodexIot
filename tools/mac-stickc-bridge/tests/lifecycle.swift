import Foundation
import SQLite3
import Darwin

func testLifecycle() {
    let a=UUID(),b=UUID(),c=UUID(),now=Date(timeIntervalSince1970:1_800_000_000)
    let formatter=ISO8601DateFormatter();formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    func event(_ kind:String,_ id:UUID?,_ seconds:Double=0,error:Any?=nil) -> [String:Any] {
        var payload:[String:Any]=["type":kind]
        if let id=id { payload["turn_id"]=id.uuidString }
        if let error=error { payload["error"]=error }
        return ["type":"event_msg","timestamp":formatter.string(from:now.addingTimeInterval(seconds)),"payload":payload]
    }
    var state=LifecycleProjection()
    state.consume(event("task_started",a));assert(state.state == .running)
    state.consume(event("turn_aborted",a,1));assert(state.state == .idle)
    state.consume(event("task_started",a,2));assert(state.state == .idle,"duplicate start cannot resurrect a cancelled turn")
    state.consume(event("task_started",b,3));assert(state.state == .running)
    state.consume(event("task_complete",a,4));assert(state.state == .running && state.turn==b,"late old completion must not end new turn")
    state.consume(event("task_complete",b,5,error:["message":"synthetic failure"]));assert(state.state == .error)
    state.consume(event("task_complete",b,6));assert(state.state == .error,"duplicate success cannot erase a failure")
    state.consume(event("task_started",c,7));assert(state.state == .running)
    state.consume(event("turn_aborted",nil,8));assert(state.state == .unknown,"unattributed cancellation cannot leave running")
    state.consume(event("task_complete",c,9));assert(state.state == .idle)
    state.consume(event("task_started",UUID(),-1));assert(state.state == .idle,"older timestamps are ignored")
    var failed=LifecycleProjection();failed.consume(event("task_failed",a));assert(failed.state == .error)
    var uncertain=LifecycleProjection();uncertain.consume(event("task_started",a))
    uncertain.consume(event("error",a,1));assert(uncertain.state == .unknown,"retryable error is not successful completion")
    uncertain.consume(event("shutdown_complete",nil,2));assert(uncertain.state == .unknown)
    uncertain.consume(["type":"response_item","timestamp":formatter.string(from:now),"payload":["type":"task_started","turn_id":b.uuidString]])
    assert(uncertain.turn==a && uncertain.state == .unknown,"message content cannot become a lifecycle event")
    var malformed=LifecycleProjection();malformed.consume(event("task_started",a))
    malformed.consume(["type":"event_msg","timestamp":"broken","payload":["type":"task_complete","turn_id":a.uuidString]])
    assert(malformed.state == .unknown)

    var safety=LifecycleSafety(),active=LifecycleProjection()
    active.consume(event("task_started",a))
    let first=BackendWitness(generation:"desktop:1/backend:2",startedAt:now.addingTimeInterval(-30))
    safety.observe(first,now:now)
    assert(safety.resolve(active,modifiedAt:now,now:now,ownerFresh:true) == .running)
    assert(safety.resolve(active,modifiedAt:now,now:now,ownerFresh:false) == .unknown)
    assert(safety.resolve(active,modifiedAt:now,now:now.addingTimeInterval(61),ownerFresh:true) == .unknown,"silent file must not renew running forever")
    safety.observe(nil,now:now.addingTimeInterval(1))
    assert(safety.resolve(active,modifiedAt:now,now:now.addingTimeInterval(1),ownerFresh:true) == .unknown,"backend death invalidates immediately")
    safety.observe(first,now:now.addingTimeInterval(2))
    assert(safety.resolve(active,modifiedAt:now,now:now.addingTimeInterval(2),ownerFresh:true) == .unknown,"liveness recovery does not revive old start")
    active.consume(event("task_started",b,3))
    assert(safety.resolve(active,modifiedAt:now.addingTimeInterval(3),now:now.addingTimeInterval(3),ownerFresh:true) == .running)
    let second=BackendWitness(generation:"desktop:1/backend:3",startedAt:now.addingTimeInterval(4))
    safety.observe(second,now:now.addingTimeInterval(5))
    assert(safety.resolve(active,modifiedAt:now.addingTimeInterval(5),now:now.addingTimeInterval(5),ownerFresh:true) == .unknown,"backend restart rejects persisted old turn")
    active.consume(event("task_complete",b,3.5))
    assert(safety.resolve(active,modifiedAt:now.addingTimeInterval(5),now:now.addingTimeInterval(5),ownerFresh:true) == .unknown,"old completion also cannot claim idle after restart")
    active.consume(event("task_started",c,6))
    assert(safety.resolve(active,modifiedAt:now.addingTimeInterval(6),now:now.addingTimeInterval(6),ownerFresh:true) == .running)
    var bridgeRestart=LifecycleSafety();bridgeRestart.observe(second,now:now.addingTimeInterval(7))
    assert(bridgeRestart.resolve(active,modifiedAt:now.addingTimeInterval(6),now:now.addingTimeInterval(7),ownerFresh:true) == .running,"companion restart can recover a post-backend-start turn")
    var desktopRestart=LifecycleSafety();desktopRestart.observe(BackendWitness(generation:"desktop:4/backend:5",startedAt:now.addingTimeInterval(10)),now:now.addingTimeInterval(11))
    assert(desktopRestart.resolve(active,modifiedAt:now.addingTimeInterval(11),now:now.addingTimeInterval(11),ownerFresh:true) == .unknown,"desktop restart rejects older turn even if file touched recently")
    var resync=IPCResyncGate()
    for _ in 0..<100 { assert(!resync.needsRetry(hadBaseline:false)) }
    assert(resync.needsRetry(hadBaseline:true));assert(!resync.needsRetry(hadBaseline:true))
    resync.reset();assert(resync.needsRetry(hadBaseline:true))

    let home=FileManager.default.temporaryDirectory.appendingPathComponent("stickc-lifecycle-test-\(UUID().uuidString)")
    let sessions=home.appendingPathComponent("sessions")
    try! FileManager.default.createDirectory(at:sessions,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    defer { try? FileManager.default.removeItem(at:home) }
    var db:OpaquePointer?;assert(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path,&db)==SQLITE_OK)
    assert(sqlite3_exec(db,"CREATE TABLE threads(id TEXT,rollout_path TEXT,originator TEXT)",nil,nil,nil)==SQLITE_OK)
    let file=sessions.appendingPathComponent("fixture.jsonl"),thread=UUID()
    let sql="INSERT INTO threads VALUES('\(thread.uuidString.lowercased())','\(file.path)','Codex Desktop')"
    assert(sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK);sqlite3_close(db)
    func line(_ row:[String:Any]) -> Data { var data=try! JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]);data.append(10);return data }
    let header=line(["type":"session_meta","payload":["id":thread.uuidString.lowercased()]])
    func append(_ bytes:Data) { let f=try! FileHandle(forWritingTo:file);try! f.seekToEnd();try! f.write(contentsOf:bytes);try! f.close() }
    try! (header+line(event("task_started",a))).write(to:file)
    let reader=LifecycleReader(home:home)
    assert(reader.poll(thread)?.state == .running)
    let initialBytes=reader.bytesRead
    for _ in 0..<20 { assert(reader.poll(thread)?.state == .running) }
    assert(reader.bytesRead-initialBytes <= 20*64,"unchanged file reads only the bounded anchor, never repeats a full tail scan")
    let cancelled=line(event("turn_aborted",a,1))
    append(cancelled.dropLast());assert(reader.poll(thread)?.state == .unknown,"half cancellation must not keep running")
    append(Data([10]));assert(reader.poll(thread)?.state == .idle)
    append(line(event("task_started",b,2)));assert(reader.poll(thread)?.state == .running)
    append(line(event("task_complete",a,3)));assert(reader.poll(thread)?.state == .running)
    append(line(event("task_complete",b,4,error:["message":"synthetic failure"])));assert(reader.poll(thread)?.state == .error)
    append(line(event("task_started",c,5)));assert(reader.poll(thread)?.state == .running)
    append(Data(repeating:UInt8(ascii:"x"),count:LifecycleReader.lineLimit+1));assert(reader.poll(thread)?.state == .unknown)
    append(Data([10])+line(event("task_complete",c,6)));assert(reader.poll(thread)?.state == .idle)
    let next=UUID(),unicode=line(["type":"response_item","payload":["text":"边界测试🌞","type":"message"]])
    append(line(event("task_started",next,7)));assert(reader.poll(thread)?.state == .running)
    for byte in unicode {
        append(Data([byte]))
        let result=reader.poll(thread)
        assert(result?.state == (byte==10 ? .running : .unknown),"split UTF-8 and fragmented JSON must not be published early")
    }
    let end=line(event("turn_aborted",next,8))
    for chunk in [end.prefix(1),end.dropFirst().prefix(9),end.dropFirst(10)] { append(Data(chunk));_ = reader.poll(thread) }
    assert(reader.poll(thread)?.state == .idle)
    try! header.write(to:file);assert(reader.poll(thread)==nil,"truncation clears prior terminal state")
    assert(reader.poll(thread)?.state == .unknown)
    let replacement=sessions.appendingPathComponent("replacement.jsonl")
    try! (line(["type":"session_meta","payload":["id":UUID().uuidString]])+line(event("task_started",a))).write(to:replacement)
    try! FileManager.default.removeItem(at:file);try! FileManager.default.moveItem(at:replacement,to:file)
    assert(reader.poll(thread)==nil);assert(reader.poll(thread)==nil,"replaced file with wrong session identity rejected")
    reader.reset()
    try! header.write(to:file)
    let large=try! FileHandle(forWritingTo:file);try! large.seek(toOffset:8*1024*1024)
    try! large.write(contentsOf:Data([10])+line(event("task_started",a)));try! large.close()
    let beforeLarge=reader.bytesRead
    assert(reader.poll(thread)?.state == .running)
    assert(reader.bytesRead-beforeLarge <= LifecycleReader.tailLimit+65536+200,"sparse multi-MB file only reads bounded tail and identity")
    reader.reset()
    print("PASS: lifecycle cancel/failure/late-turn/duplicate, backend and desktop restart, freshness, bounded resync")
    print("PASS: read-only identity-bound tail, partial/oversized records, incremental reads, truncate and replacement rejection")
}
