import Foundation

func inputFrame(flags: UInt8 = 1, event: UInt8 = 0, age: UInt8 = 0, boot: UInt32 = 1,
                id: UInt32 = 0, uptime: UInt32 = 100, x: Int8 = 0, y: Int8 = 0,
                gx: Int8 = 0, gy: Int8 = 0, version: UInt8 = 1) -> ControllerFrame {
    var data=Data([version,flags,event,age])
    for word in [boot,id,uptime] { for shift in stride(from:0,to:32,by:8) {data.append(UInt8(truncatingIfNeeded:word>>shift))} }
    for v in [x,y,gx,gy] {data.append(UInt8(bitPattern:v))}
    return ControllerFrame(data)!
}
func testController() {
    assert(ControllerFrame(Data(repeating:0,count:20)) == nil)
    var gate=ControllerGate()
    var d=gate.consume(inputFrame(event:1,id:8),enabled:true)
    assert(d.event==nil && d.ack==8, "pending click at connect is discarded")
    assert(!gate.consume(inputFrame(flags:65,uptime:120),enabled:false).aPressed)
    _=gate.consume(inputFrame(uptime:140),enabled:true)
    assert(gate.consume(inputFrame(flags:65,uptime:160),enabled:true).aPressed)
    d=gate.consume(inputFrame(event:1,id:9,uptime:180),enabled:true)
    assert(d.event==1 && d.ack==9)
    assert(gate.consume(inputFrame(event:1,id:9,uptime:200),enabled:true).event==nil)
    assert(gate.consume(inputFrame(event:1,age:15,id:10,uptime:220),enabled:true).event==nil)
    assert(!gate.consume(inputFrame(event:1,id:11,uptime:150),enabled:true).accepted)
    assert(gate.consume(inputFrame(event:1,boot:2,id:20,uptime:10),enabled:true).rebooted)
    assert(gate.consume(inputFrame(event:1,boot:2,id:20,uptime:30),enabled:true).event==nil)
    gate.reset()
    _=gate.consume(inputFrame(uptime:UInt32.max-10),enabled:true)
    assert(gate.consume(inputFrame(event:3,id:1,uptime:10),enabled:true).event==3)
    assert(ControllerMotion.velocity(inputFrame(x:8,y:-9)) == (0,0))
    let full=ControllerMotion.velocity(inputFrame(x:127,y:127))
    assert(full.0==650 && full.1 == -650)
    assert(ControllerMotion.velocity(inputFrame(flags:9,x:127,gx:100)) == (0,0))
    assert(ControllerMotion.velocity(inputFrame(flags:17,x:127)) == (0,0))
    assert(ControllerMotion.velocity(inputFrame(flags:3,gx:10,gy:-10)) == (15,-15))
    assert(ControllerMotion.velocity(inputFrame(flags:35,gx:10,gy:-10)) == (0,0))
    assert(ControllerMotion.velocity(inputFrame(flags:3,gx:20,gy:-20,version:3)) == (0,0))
    let tiltFull=ControllerMotion.velocity(inputFrame(flags:3,gx:127,gy:-127,version:3))
    assert(tiltFull == (250,-250))
    let tiltSlow=ControllerMotion.velocity(inputFrame(flags:3,gx:40,gy:-40,version:3))
    assert(tiltSlow.0>0 && tiltSlow.0<50 && tiltSlow.1 == -tiltSlow.0)
    assert(ControllerMotion.velocity(inputFrame(flags:11,gx:80,gy:80,version:3)) == (0,0))
    assert(ControllerMotion.velocity(inputFrame(flags:35,gx:80,gy:80,version:3)) == (0,0))
    assert(ControllerFrame(Data([2]+Array(repeating:0,count:19))) == nil)
    print("PASS: physical-event dedupe/expiry/reconnect/reboot, motion deadzone/PTT pause/gyro calibration")
}
func testCompletionCatalog() {
    let dir=FileManager.default.temporaryDirectory.appendingPathComponent("stickc-catalog-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer {try? FileManager.default.removeItem(at:dir)}
    let ids=(0..<4).map {_ in UUID()}
    let base=Date().addingTimeInterval(-100)
    func row(_ type: String,_ at: Date) -> String {
        let formatter=ISO8601DateFormatter();formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let obj:[String:Any]=["type":"event_msg","timestamp":formatter.string(from:at),"payload":["type":type]]
        return String(data:try! JSONSerialization.data(withJSONObject:obj),encoding:.utf8)!+"\n"
    }
    func save(_ n: Int,_ body: String,desktop: Bool = true, modified: Date = Date()) {
        let obj:[String:Any]=["type":"session_meta","payload":["originator":desktop ? "Codex Desktop":"codex_exec","source":"vscode"]]
        let header=String(data:try! JSONSerialization.data(withJSONObject:obj),encoding:.utf8)!+"\n"
        let p=dir.appendingPathComponent("rollout-test-\(ids[n].uuidString).jsonl")
        try! (header+body).write(to:p,atomically:true,encoding:.utf8)
        try! FileManager.default.setAttributes([.modificationDate:modified],ofItemAtPath:p.path)
    }
    save(0,row("task_complete",base.addingTimeInterval(20)))
    save(1,row("task_complete",base.addingTimeInterval(10)))
    save(2,row("task_complete",base.addingTimeInterval(30))+row("task_started",base.addingTimeInterval(40)))
    save(3,row("task_complete",base.addingTimeInterval(50)),desktop:false)
    let catalog=CompletionCatalog(root:dir)
    assert(catalog.scan().map{$0.id}==[ids[0],ids[1]], "active and CLI sessions excluded")
    assert(catalog.next()?.id==ids[0]);assert(catalog.next()?.id==ids[1])
    save(2,row("task_complete",base.addingTimeInterval(60)),modified:Date().addingTimeInterval(1))
    assert(catalog.next()?.id==ids[2], "new completion takes priority over rotation")
    save(2,row("task_complete",base.addingTimeInterval(60))+row("turn_aborted",base.addingTimeInterval(70)),modified:Date().addingTimeInterval(2))
    assert(!catalog.scan().contains{$0.id==ids[2]})
    save(0,row("task_complete",base.addingTimeInterval(20))+"{\"type\":",modified:Date().addingTimeInterval(3))
    assert(!catalog.scan().contains{$0.id==ids[0]}, "partial append is unknown")
    print("PASS: completion ordering, new-completion priority, active/aborted/CLI/partial-record exclusion")
}
