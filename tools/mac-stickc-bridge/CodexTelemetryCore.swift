import Foundation
import CoreFoundation
import Darwin

enum CodexRunState: UInt8 { case unknown=0, idle=1, running=2, approval=3, input=4, error=5, notLoaded=6 }
struct WeeklyQuota {
    let remaining: UInt8
    let reset: UInt32?
    let shortWindowBlocked: Bool
    static func decode(_ result: [String:Any]) -> WeeklyQuota? {
        let bucket: [String:Any]?
        if let buckets=result["rateLimitsByLimitId"] as? [String:Any] {
            bucket=buckets["codex"] as? [String:Any]
        } else {
            let legacy=result["rateLimits"] as? [String:Any]
            bucket=legacy?["limitId"] as? String == "codex" ? legacy : nil
        }
        guard let bucket=bucket else { return nil }
        let windows=["primary","secondary"].compactMap { bucket[$0] as? [String:Any] }
        let weekly=windows.filter { ($0["windowDurationMins"] as? NSNumber)?.doubleValue == 10080 }
        guard weekly.count==1, let used=weekly[0]["usedPercent"] as? NSNumber,
              CFGetTypeID(used) != CFBooleanGetTypeID(), used.doubleValue.isFinite else { return nil }
        let reset=(weekly[0]["resetsAt"] as? NSNumber).flatMap { n -> UInt32? in
            let v=n.doubleValue
            return v.isFinite && v>=1_577_836_800 && v<=Double(UInt32.max) && v.rounded()==v ? UInt32(v) : nil
        }
        let blocked=windows.contains { w in
            guard let duration=w["windowDurationMins"] as? NSNumber, duration.intValue != 10080,
                  let percent=w["usedPercent"] as? NSNumber else { return false }
            return percent.doubleValue.isFinite && percent.doubleValue >= 100
        }
        return WeeklyQuota(remaining:UInt8(max(0,min(100,100-used.doubleValue)).rounded()),reset:reset,shortWindowBlocked:blocked)
    }
}

struct DesktopProjection {
    private(set) var revision: Int?
    private var runtime: [String:Any]?
    mutating func reset() { revision=nil;runtime=nil }
    var state: CodexRunState {
        guard let runtime=runtime, let type=runtime["type"] as? String else { return .unknown }
        switch type {
        case "idle":return .idle
        case "notLoaded":return .notLoaded
        case "systemError":return .error
        case "active":
            guard let flags=runtime["activeFlags"] as? [String] else { return .unknown }
            if flags.contains("waitingOnApproval") { return .approval }
            if flags.contains("waitingOnUserInput") { return .input }
            return flags.isEmpty ? .running : .unknown
        default:return .unknown
        }
    }
    // Retain only runtime status. History, commands and prompts are discarded.
    mutating func apply(_ change: [String:Any]) -> Bool {
        guard let next=change["revision"] as? Int, next>=0 else { reset();return false }
        if change["type"] as? String == "snapshot", let doc=change["conversationState"] as? [String:Any] {
            runtime=doc["threadRuntimeStatus"] as? [String:Any];revision=next;return true
        }
        guard change["type"] as? String == "patches", let base=change["baseRevision"] as? Int,
              base==revision, next>base, let patches=change["patches"] as? [[String:Any]] else { reset();return false }
        for patch in patches {
            guard let op=patch["op"] as? String, ["add","replace","remove"].contains(op),
                  let path=patch["path"] as? [Any] else { reset();return false }
            if path.isEmpty {
                runtime=(patch["value"] as? [String:Any])?["threadRuntimeStatus"] as? [String:Any]
            } else if path.first as? String == "threadRuntimeStatus" {
                if path.count==1 { runtime=op=="remove" ? nil : patch["value"] as? [String:Any] }
                else if path.count==2, let key=path[1] as? String, ["type","activeFlags"].contains(key) {
                    if op=="remove" { runtime?.removeValue(forKey:key) } else { runtime?[key]=patch["value"] }
                } else if path.count==3, path[1] as? String == "activeFlags", var flags=runtime?["activeFlags"] as? [String] {
                    let index=(path[2] as? Int) ?? (path[2] as? String == "-" ? flags.count : -1)
                    guard index>=0, flags.count<32 else { reset();return false }
                    if op=="add",index<=flags.count,let value=patch["value"] as? String { flags.insert(value,at:index) }
                    else if op=="remove",index<flags.count { flags.remove(at:index) }
                    else if op=="replace",index<flags.count,let value=patch["value"] as? String { flags[index]=value }
                    else { reset();return false }
                    runtime?["activeFlags"]=flags
                } else { reset();return false }
            }
        }
        revision=next;return true
    }
}

enum IPCFrameError: Error { case invalidLength, invalidJSON }
struct DesktopFramer {
    // Long desktop chats include history in the initial snapshot. A real
    // 17.2 MB snapshot exceeded the former 16 MiB limit; retain a finite cap.
    static let maximum=64*1024*1024
    private var buffer=Data()
    var hasPartialFrame:Bool { !buffer.isEmpty }
    mutating func append(_ bytes: Data) throws -> [[String:Any]] {
        buffer.append(bytes)
        var frames=[[String:Any]]()
        while buffer.count>=4 {
            let b=[UInt8](buffer.prefix(4));let n=Int(UInt32(b[0])|UInt32(b[1])<<8|UInt32(b[2])<<16|UInt32(b[3])<<24)
            guard n>0,n<=Self.maximum else { throw IPCFrameError.invalidLength }
            if buffer.count<n+4 { break }
            let start=buffer.startIndex+4
            guard let frame=try JSONSerialization.jsonObject(with:buffer.subdata(in:start..<start+n)) as? [String:Any] else { throw IPCFrameError.invalidJSON }
            frames.append(frame);buffer.removeFirst(n+4)
        }
        guard buffer.count<=Self.maximum+4 else { throw IPCFrameError.invalidLength }
        return frames
    }
}

// Honor the caller's deadline before recv; SO_RCVTIMEO alone rounds short
// read windows up to its one-second socket timeout. Zero wait still drains a
// ready chunk, retaining partial frames without treating them as messages.
struct DesktopSocketReader {
    private var framer=DesktopFramer(),frames=[[String:Any]]()
    private(set) var receivedBytes=0
    var hasPartialFrame:Bool { framer.hasPartialFrame }
    mutating func read(fd:Int32,until end:Date) throws -> [String:Any]? {
        if !frames.isEmpty { return frames.removeFirst() }
        while true {
            let remaining=max(0,min(Double(Int32.max),ceil(end.timeIntervalSinceNow*1000)))
            var descriptor=pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            let ready=Darwin.poll(&descriptor,1,Int32(remaining))
            if ready<0 && errno==EINTR { if Date()>=end { return nil };continue }
            guard ready>=0 else { throw IPCFrameError.invalidLength }
            if ready==0 { return nil }
            guard descriptor.revents & Int16(POLLIN) != 0 else { throw IPCFrameError.invalidLength }
            var bytes=[UInt8](repeating:0,count:65536)
            let count=Darwin.recv(fd,&bytes,bytes.count,0)
            if count<0 && [EAGAIN,EWOULDBLOCK,EINTR].contains(errno) {
                if Date()>=end { return nil };continue
            }
            guard count>0 else { throw IPCFrameError.invalidLength }
            receivedBytes+=count
            frames += try framer.append(Data(bytes.prefix(count)))
            if !frames.isEmpty { return frames.removeFirst() }
            if Date()>=end { return nil }
        }
    }
}

struct CodexScreenData {
    var target: UUID?
    var state: CodexRunState = .unknown
    var quota: WeeklyQuota?
    var quotaAt=Date.distantPast
    var statusAt=Date.distantPast
    func packet(now: Date=Date(), timezone: TimeZone = .current) -> Data {
        let seconds=now.timeIntervalSince1970
        let quotaFresh=now.timeIntervalSince(quotaAt)<=120 && (quota?.reset.map { Double($0)>seconds } ?? true)
        let q=quotaFresh ? quota : nil
        let confirmed=target != nil && now.timeIntervalSince(statusAt)<=15
        var flags: UInt8=8 // The public process reports this Mac's CLI login account.
        if q != nil { flags|=1 }
        if q?.reset != nil { flags|=2 }
        if q?.shortWindowBlocked == true { flags|=4 }
        if confirmed { flags|=16 }
        var data=Data([0x30,1,confirmed ? state.rawValue : 0,flags,q?.remaining ?? 255])
        for word in [q?.reset ?? 0,UInt32(max(0,min(Double(UInt32.max),seconds)))] {
            for n in stride(from:0,to:32,by:8) { data.append(UInt8(truncatingIfNeeded:word>>n)) }
        }
        let offset=Int16(timezone.secondsFromGMT(for:Date(timeIntervalSince1970:Double(q?.reset ?? UInt32(max(0,min(Double(UInt32.max),seconds))))))/60)
        data.append(UInt8(truncatingIfNeeded:offset));data.append(UInt8(truncatingIfNeeded:offset>>8))
        data.append(contentsOf:[0,0,0,0,0]);return data
    }
    func identityPacket() -> Data {
        var data=Data([0x31,1])
        if let id=target { var bytes=id.uuid;withUnsafeBytes(of:&bytes) { data.append(contentsOf:$0) } }
        else { data.append(Data(repeating:0,count:16)) }
        data.append(contentsOf:[0,0]);return data
    }
}
