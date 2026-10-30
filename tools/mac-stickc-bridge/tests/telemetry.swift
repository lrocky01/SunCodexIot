import Foundation
import Darwin

func testDesktopSocketReader() {
    var pair:[Int32]=[-1,-1]
    assert(socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0)
    defer { for fd in pair where fd>=0 { close(fd) } }
    var timeout=timeval(tv_sec:1,tv_usec:0)
    assert(setsockopt(pair[0],SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))==0)
    func write(_ data:Data) {
        data.withUnsafeBytes { raw in assert(Darwin.send(pair[1],raw.baseAddress,raw.count,0)==raw.count) }
    }
    func packet(_ row:[String:Any]) -> Data {
        let json=try! JSONSerialization.data(withJSONObject:row),n=UInt32(json.count)
        var data=Data((0..<4).map { UInt8(truncatingIfNeeded:n>>($0*8)) });data.append(json);return data
    }
    var reader=DesktopSocketReader()
    let start=ProcessInfo.processInfo.systemUptime
    assert(try! reader.read(fd:pair[0],until:Date().addingTimeInterval(0.025))==nil)
    assert(ProcessInfo.processInfo.systemUptime-start<0.5,"short read deadline must not wait for the one-second recv timeout")
    let snapshot:[String:Any]=["type":"snapshot","revision":1,"conversationState":["threadRuntimeStatus":["type":"active","activeFlags":["waitingOnApproval"]]]]
    let bytes=packet(snapshot)
    write(bytes.prefix(2))
    assert(try! reader.read(fd:pair[0],until:Date())==nil,"partial header is not a message")
    assert(reader.hasPartialFrame,"in-flight IPC must retain priority over file fallback")
    write(bytes.dropFirst(2))
    let row=try! reader.read(fd:pair[0],until:Date())
    assert(!reader.hasPartialFrame)
    var projection=DesktopProjection();assert(projection.apply(row!) && projection.state == .approval,"ready authoritative IPC frame is available before fallback")
    write(packet(["test":1])+packet(["test":2]))
    assert((try! reader.read(fd:pair[0],until:Date()))?["test"] as? Int == 1)
    assert((try! reader.read(fd:pair[0],until:Date()))?["test"] as? Int == 2,"buffered complete frames never wait on the socket")
    write(Data([0xff,0xff,0xff,0x7f]))
    do { _=try reader.read(fd:pair[0],until:Date());assertionFailure("oversize header must still fail before allocation") } catch { }
    var closed=DesktopSocketReader();close(pair[1]);pair[1] = -1
    do { _=try closed.read(fd:pair[0],until:Date());assertionFailure("closed socket cannot refresh an old runtime") } catch { }
    print("PASS: IPC deadline enforcement, immediate buffered snapshot priority, fragmented header, oversize and disconnect guards")
}

func testTelemetry() {
    testDesktopSocketReader()
    func limits(_ primary:Any,_ secondary:Any=NSNull()) -> [String:Any] {
        ["rateLimitsByLimitId":["codex":["primary":primary,"secondary":secondary]]]
    }
    let week:[String:Any] = ["usedPercent":81,"windowDurationMins":10080,"resetsAt":1_900_000_000]
    let short:[String:Any] = ["usedPercent":100,"windowDurationMins":300,"resetsAt":1_800_001_000]
    assert(WeeklyQuota.decode(limits(week))?.remaining==19)
    assert(WeeklyQuota.decode(limits(short,week))?.remaining==19)
    assert(WeeklyQuota.decode(limits(short,week))?.shortWindowBlocked==true)
    assert(WeeklyQuota.decode(limits(week,week))==nil,"ambiguous weekly windows must not be guessed")
    assert(WeeklyQuota.decode(limits(short))==nil)
    assert(WeeklyQuota.decode(["rateLimitsByLimitId":["other":["primary":week]]])==nil)
    assert(WeeklyQuota.decode(limits(["usedPercent":NSNull(),"windowDurationMins":10080]))==nil)
    assert(WeeklyQuota.decode(limits(["usedPercent":true,"windowDurationMins":10080]))==nil)
    assert(WeeklyQuota.decode(limits(["usedPercent":150,"windowDurationMins":10080]))?.remaining==0)
    assert(WeeklyQuota.decode(limits(["usedPercent": -5,"windowDurationMins":10080]))?.remaining==100)
    assert(WeeklyQuota.decode(["rateLimits":["limitId":"codex","primary":week]])?.remaining==19)
    var state=DesktopProjection()
    assert(state.apply(["type":"snapshot","revision":10,"conversationState":["threadRuntimeStatus":["type":"active","activeFlags":[]],"turns":["discarded content"]]]))
    assert(state.state == .running)
    assert(state.apply(["type":"patches","baseRevision":10,"revision":11,"patches":[["op":"replace","path":["turns",0],"value":"discarded content"]]]))
    assert(state.state == .running && state.revision==11)
    assert(state.apply(["type":"patches","baseRevision":11,"revision":12,"patches":[["op":"add","path":["threadRuntimeStatus","activeFlags",0],"value":"waitingOnApproval"]]]))
    assert(state.state == .approval)
    assert(state.apply(["type":"patches","baseRevision":12,"revision":13,"patches":[["op":"replace","path":["threadRuntimeStatus"],"value":["type":"active","activeFlags":["waitingOnUserInput"]]]]]))
    assert(state.state == .input)
    assert(!state.apply(["type":"patches","baseRevision":12,"revision":14,"patches":[]]))
    assert(state.state == .unknown && state.revision==nil)
    assert(state.apply(["type":"snapshot","revision":20,"conversationState":["threadRuntimeStatus":["type":"notLoaded"]]]))
    assert(state.state == .notLoaded)
    assert(state.apply(["type":"patches","baseRevision":20,"revision":21,"patches":[["op":"replace","path":[],"value":["threadRuntimeStatus":["type":"idle"]]]]]))
    assert(state.state == .idle)
    var framer=DesktopFramer()
    let row: [String:Any] = ["test":1]
    let json=try! JSONSerialization.data(withJSONObject:row)
    let framed=Data([UInt8(json.count),0,0,0])+json
    assert(try! framer.append(framed.prefix(2)).isEmpty)
    assert(try! framer.append(framed.dropFirst(2)+framed).count==2)
    // Reproduce a long-chat snapshot above the old 16 MiB ceiling, delivered
    // in normal socket-sized fragments, immediately followed by another frame.
    do {
        let snapshot:[String:Any] = ["type":"snapshot","revision":30,"conversationState":[
            "threadRuntimeStatus":["type":"active","activeFlags":[]],
            "history":String(repeating:"x",count:17*1024*1024)]]
        let bytes=try! JSONSerialization.data(withJSONObject:snapshot)
        let n=UInt32(bytes.count)
        var stream=Data((0..<4).map { UInt8(truncatingIfNeeded:n>>($0*8)) })
        stream.append(bytes);stream.append(framed)
        var large=DesktopFramer(),decoded=[[String:Any]]()
        for start in stride(from:0,to:stream.count,by:65536) {
            decoded += try! large.append(stream.subdata(in:start..<min(start+65536,stream.count)))
        }
        assert(decoded.count==2 && decoded[1]["test"] as? Int == 1)
        var projection=DesktopProjection()
        assert(projection.apply(decoded[0]) && projection.state == .running)
        var bounded=DesktopFramer()
        let excessive=UInt32(DesktopFramer.maximum+1)
        do {
            _=try bounded.append(Data((0..<4).map { UInt8(truncatingIfNeeded:excessive>>($0*8)) }))
            assertionFailure("oversize header must fail without reading its body")
        } catch { }
        var malformed=DesktopFramer()
        do { _=try malformed.append(Data([1,0,0,0,0xff]));assertionFailure("invalid JSON must fail") } catch { }
    }
    do { _=try framer.append(Data([0xff,0xff,0xff,0x7f]));assertionFailure("oversize must fail before allocation") } catch { }
    let now=Date(timeIntervalSince1970:1_800_000_000)
    let id=UUID(uuidString:"00112233-4455-4677-8899-aabbccddeeff")!
    var screen=CodexScreenData(target:id,state:.running,quota:WeeklyQuota.decode(limits(week)),quotaAt:now,statusAt:now)
    let packet=[UInt8](screen.packet(now:now,timezone:TimeZone(secondsFromGMT:28800)!))
    assert(packet.count==20 && packet[0]==0x30 && packet[2]==2 && packet[3]&19==19 && packet[4]==19)
    assert(packet[13]==0xe0 && packet[14]==1,"timezone offset is 480 minutes")
    assert(screen.identityPacket().count==20 && Array(screen.identityPacket().dropFirst(2).prefix(16)) ==
        [0x00,0x11,0x22,0x33,0x44,0x55,0x46,0x77,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff])
    assert(screen.packet(now:now.addingTimeInterval(16))[2]==0,"stale runtime must not look idle")
    assert(screen.packet(now:now.addingTimeInterval(121))[4]==255,"stale quota is unknown")
    screen.quota=WeeklyQuota(remaining:19,reset:1_799_999_999,shortWindowBlocked:false)
    assert(screen.packet(now:now)[4]==255,"reset passing never fabricates 100 percent")
    screen.target=nil
    assert(screen.packet(now:now)[2]==0 && screen.identityPacket().dropFirst(2).allSatisfy {$0==0})
    print("PASS: weekly quota selection, unknown/stale/reset handling, desktop snapshot/patch revision chain, IPC framing, screen protocol")
}
