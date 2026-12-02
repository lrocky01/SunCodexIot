import Foundation
import Darwin

// Only initialize/initialized and account/rateLimits/read are sent to this
// owned public stdio child. It never loads, resumes or starts a conversation.
final class CodexQuotaReader {
    var onQuota: ((WeeklyQuota?) -> Void)?
    private let queue=DispatchQueue(label:"StickC.quota")
    private var process: Process?
    private var output: FileHandle?, input: FileHandle?
    private var buffer=Data(), serial=0, generation=0
    private var pending=[Int:(String,Date)]()
    private var initialized=false
    private var executable: URL?
    func start(executable: URL) { queue.async { self.executable=executable;self.launch(executable) } }
    func refresh() { queue.async {
        guard let process=self.process,process.isRunning else {
            self.onQuota?(nil)
            self.stopOwned()
            if let executable=self.executable { self.launch(executable) }
            return
        }
        if self.pending.values.contains(where: { Date().timeIntervalSince($0.1)>15 }) {
            self.onQuota?(nil);self.stopOwned();self.launch(process.executableURL!);return
        }
        if self.initialized && self.pending.isEmpty { self.request("account/rateLimits/read") }
    } }
    func stop() { queue.async { self.stopOwned() } }
    private func stopOwned() {
        generation+=1;output?.readabilityHandler=nil
        try? input?.close();try? output?.close();input=nil;output=nil
        if process?.isRunning == true { process?.terminate() }
        process=nil;pending.removeAll();initialized=false;buffer.removeAll()
    }
    private func launch(_ executable: URL) {
        guard process==nil else { return }
        let p=Process(),read=Pipe(),write=Pipe()
        p.executableURL=executable;p.arguments=["app-server","--listen","stdio://"]
        p.standardInput=write;p.standardOutput=read;p.standardError=FileHandle.nullDevice
        p.currentDirectoryURL=FileManager.default.homeDirectoryForCurrentUser
        generation+=1;let token=generation
        read.fileHandleForReading.readabilityHandler={ [weak self] handle in
            let data=handle.availableData
            self?.queue.async { [weak self] in
                guard let self=self,self.generation==token else { return }
                self.consume(data)
            }
        }
        do { try p.run();process=p;output=read.fileHandleForReading;input=write.fileHandleForWriting
            request("initialize",params:["clientInfo":["name":"stickc_status","title":"StickC read-only quota","version":"0.6.0"],"capabilities":["experimentalApi":false]])
        } catch { read.fileHandleForReading.readabilityHandler=nil;onQuota?(nil) }
    }
    private func send(_ row:[String:Any]) {
        guard var data=try? JSONSerialization.data(withJSONObject:row) else { return }
        data.append(10);do { try input?.write(contentsOf:data) } catch { onQuota?(nil);stopOwned() }
    }
    private func request(_ method:String,params:[String:Any]=[:]) {
        guard ["initialize","account/rateLimits/read"].contains(method) else { return }
        serial+=1;pending[serial]=(method,Date());send(["id":serial,"method":method,"params":params])
    }
    private func consume(_ data:Data) {
        guard !data.isEmpty else { onQuota?(nil);stopOwned();return }
        buffer.append(data)
        guard buffer.count<=1_048_576 else { onQuota?(nil);stopOwned();return }
        while let newline=buffer.firstIndex(of:10) {
            let line=buffer.prefix(upTo:newline);buffer.removeSubrange(...newline)
            guard let row=try? JSONSerialization.jsonObject(with:line) as? [String:Any] else { continue }
            if let id=row["id"] as? Int,let (method,_)=pending.removeValue(forKey:id) {
                guard let result=row["result"] as? [String:Any] else { onQuota?(nil);continue }
                if method=="initialize" { initialized=true;send(["method":"initialized","params":[:]]);request("account/rateLimits/read") }
                else { onQuota?(WeeklyQuota.decode(result)) }
            } else if row["method"] as? String == "account/rateLimits/updated", let params=row["params"] as? [String:Any] {
                onQuota?(WeeklyQuota.decode(params))
            } else if let id=row["id"] {
                // This observer never performs app-server requests from the server.
                send(["id":id,"error":["code":-32601,"message":"read-only quota observer"]])
            }
        }
    }
}

// Background-only desktop status with one target and a strict IPC revision chain.
// If the desktop does not listen on the old socket, verify the rollout writer directly.
final class DesktopIPCObserver {
    var onState: ((UUID,CodexRunState) -> Void)?
    var onEvidence: ((String) -> Void)?
    private let lock=NSLock()
    private var desired: UUID?, stopped=false
    private let queue=DispatchQueue(label:"StickC.desktop-status",qos:.utility)
    private var fd:Int32 = -1
    private var client="initializing-client",owner:String?
    private var subscribed:UUID?, projection=DesktopProjection()
    private var socketReader=DesktopSocketReader()
    private let lifecycle=LifecycleReader()
    // New desktop rollouts can serialize a single tool result larger than 256 KiB.
    private let localLifecycle=LifecycleReader(recordLimit: LifecycleReader.tailLimit)
    private var safety=LifecycleSafety(), resync=IPCResyncGate()
    private var localTarget: UUID?, localSafety = LifecycleSafety()
    private var peerPID:Int32=0
    private var ownerChecked=Date.distantPast, lastPublish=Date.distantPast
    private var lastEvidence=""
    func start() { queue.async { self.run() } }
    func follow(_ id:UUID?) { lock.lock();desired=id;lock.unlock() }
    func stop() { lock.lock();stopped=true;lock.unlock() }
    private func selection() -> (UUID?,Bool) { lock.lock();defer { lock.unlock() };return (desired,stopped) }
    private func send(_ row:[String:Any]) throws {
        guard fd>=0 else { throw IPCFrameError.invalidLength }
        let bytes=try JSONSerialization.data(withJSONObject:row);let n=UInt32(bytes.count)
        var data=Data((0..<4).map { UInt8(truncatingIfNeeded:n>>($0*8)) });data.append(bytes)
        try data.withUnsafeBytes { raw in
            var offset=0
            while offset<raw.count {
                let count=Darwin.send(fd,raw.baseAddress!.advanced(by:offset),raw.count-offset,0)
                if count<0 && errno==EINTR { continue }
                guard count>0 else { throw IPCFrameError.invalidLength };offset+=count
            }
        }
    }
    private func read(until end:Date) throws -> [String:Any]? {
        try socketReader.read(fd:fd,until:end)
    }
    private func drainReady(_ id:UUID) throws {
        // Give already-arrived IPC data first priority, without waiting for a
        // dropped giant snapshot. Bound work even under a continuous stream.
        for _ in 0..<64 {
            guard selection().0==id,!selection().1 else { return }
            let before=socketReader.receivedBytes
            if let row=try read(until:Date()) { try consume(row,id:id) }
            else if socketReader.receivedBytes==before { break }
        }
    }
    private func following(_ enabled:Bool,id:UUID,owner:String) throws {
        try send(["type":"broadcast","method":"thread-stream-following-changed","sourceClientId":client,
                  "targetClientIds":[owner],"version":1,"params":["hostId":"local","conversationId":id.uuidString.lowercased(),"following":enabled]])
    }
    private func consume(_ row:[String:Any],id:UUID) throws {
        if row["type"] as? String == "client-discovery-request",let request=row["requestId"] {
            try send(["type":"client-discovery-response","requestId":request,"response":["canHandle":false]]);return
        }
        guard row["method"] as? String == "thread-stream-state-changed",
              row["sourceClientId"] as? String == owner,
              let targets=row["targetClientIds"] as? [String],targets.contains(client),
              let params=row["params"] as? [String:Any],params["hostId"] as? String == "local",
              (params["conversationId"] as? String).flatMap(UUID.init(uuidString:))==id,
              let change=params["change"] as? [String:Any] else { return }
        guard row["version"] as? Int == 11 else { projection.reset();publish(id,force:true);return }
        let hadBaseline=projection.revision != nil
        guard projection.apply(change) else {
            if resync.needsRetry(hadBaseline:hadBaseline),let owner=owner {
                try following(false,id:id,owner:owner);try following(true,id:id,owner:owner)
            }
            publish(id,force:true)
            return
        }
        if change["type"] as? String == "snapshot" { resync.reset() }
        publish(id,force:true)
    }
    private func publish(_ id:UUID,force:Bool=false) {
        guard selection().0==id,!selection().1 else { return }
        let now=Date()
        guard force || now.timeIntervalSince(lastPublish)>=1 else { return }
        // IPC events remain immediate. File/process I/O is background-only and
        // bounded to once a second, only while an IPC baseline is missing.
        var state=CodexRunState.unknown,source="unknown",turn="none"
        let ownerFresh=owner != nil && now.timeIntervalSince(ownerChecked)<10
        if ownerFresh,projection.revision != nil {
            state=projection.state;source="ipc"
        } else if ownerFresh {
            guard !socketReader.hasPartialFrame else { return } // Finish in-flight IPC before considering file evidence.
            guard now.timeIntervalSince(lastPublish)>=1 else { return }
            safety.observe(DesktopBackend.witness(peerPID:peerPID),now:now)
            if let candidate=lifecycle.poll(id) {
                state=safety.resolve(candidate,modifiedAt:lifecycle.modifiedAt,now:now,ownerFresh:true)
                turn=candidate.turn?.uuidString.lowercased() ?? "none"
            }
            if state != .unknown { source="lifecycle" }
        }
        lastPublish=now
        report(id,state:state,source:source,turn:turn)
    }
    private func report(_ id: UUID, state: CodexRunState, source: String, turn: String) {
        guard selection().0==id,!selection().1 else { return }
        let evidence="Screen runtime source=\(source) state=\(state.rawValue) target=\(id.uuidString.lowercased()) turn=\(turn)"
        if evidence != lastEvidence { onEvidence?(evidence);lastEvidence=evidence }
        onState?(id,state)
    }
    private func publishLocal(_ id: UUID) {
        if localTarget != id {
            localTarget = id
            localSafety = LifecycleSafety()
        }
        let tail = localLifecycle.poll(id)
        let writer = localLifecycle.writerWitness()
        let indexed = writer != nil && tail?.missingBaseline == true ? localLifecycle.indexedBaseline(id) : nil
        let candidate = indexed ?? tail
        let now = Date()
        localSafety.observe(writer, now: now)
        var state = candidate.map {
            localSafety.resolve($0, modifiedAt: localLifecycle.modifiedAt, now: now, ownerFresh: writer != nil)
        } ?? .unknown
        var source = indexed == nil ? "desktop-rollout" : "desktop-turn-index"
        if state == .unknown, let candidate,
           localLifecycle.confirmsHistoricalCompletion(id, candidate: candidate, writer: writer, now: now) {
            state = .idle
            source = "desktop-verified-completion"
        }
        report(id, state: state, source: state == .unknown ? "unknown" : source,
               turn: candidate?.turn?.uuidString.lowercased() ?? "none")
    }
    private func request(_ method:String,params:[String:Any],version:Int,id:UUID) throws -> [String:Any] {
        guard ["initialize","thread-owner-discovery"].contains(method) else { throw IPCFrameError.invalidJSON }
        let request=UUID().uuidString
        try send(["type":"request","requestId":request,"sourceClientId":client,"version":version,"method":method,"params":params,"timeoutMs":3000])
        let end=Date().addingTimeInterval(4)
        while let row=try read(until:end) {
            if row["type"] as? String == "response",row["requestId"] as? String == request { return row }
            try consume(row,id:id)
        }
        throw IPCFrameError.invalidLength
    }
    private func connect() throws -> Bool {
        let path=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/ipc/ipc.sock").path
        var info=stat()
        guard lstat(path,&info)==0 else {
            if errno == ENOENT { return false }
            throw IPCFrameError.invalidLength
        }
        guard info.st_uid==getuid(),info.st_mode & S_IFMT == S_IFSOCK else { throw IPCFrameError.invalidLength }
        fd=socket(AF_UNIX,SOCK_STREAM,0);guard fd>=0 else { throw IPCFrameError.invalidLength }
        var timeout=timeval(tv_sec:1,tv_usec:0),one:Int32=1
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,socklen_t(MemoryLayout<Int32>.size))
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        let pathBytes=Array(path.utf8)+[0]
        guard pathBytes.count<=MemoryLayout.size(ofValue:address.sun_path) else { throw IPCFrameError.invalidLength }
        withUnsafeMutableBytes(of:&address.sun_path) { raw in raw.copyBytes(from:pathBytes) }
        let result=withUnsafePointer(to:&address) { p in p.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard result==0 else {
            let failure = errno
            close(fd); fd = -1
            if failure == ENOENT || failure == ECONNREFUSED { return false }
            throw IPCFrameError.invalidLength
        }
        var pid:Int32=0,length=socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&length)==0,pid>0 else { throw IPCFrameError.invalidLength }
        peerPID=pid
        return true
    }
    private func cleanup() {
        if fd>=0 {
            if let id=subscribed,let owner=owner { try? following(false,id:id,owner:owner) }
            close(fd)
        }
        fd = -1;subscribed=nil;owner=nil;ownerChecked = .distantPast;peerPID=0
        client="initializing-client";projection.reset();resync.reset();lifecycle.reset();socketReader=DesktopSocketReader()
        localTarget=nil;localSafety=LifecycleSafety();localLifecycle.reset()
    }
    private func run() {
        while !selection().1 {
            guard let id=selection().0 else {
                if localTarget != nil { cleanup() }
                Thread.sleep(forTimeInterval:0.3)
                continue
            }
            do {
                guard try connect() else {
                    publishLocal(id)
                    Thread.sleep(forTimeInterval:1)
                    continue
                }
                if localTarget != nil {
                    localTarget=nil;localSafety=LifecycleSafety();localLifecycle.reset()
                }
                let initRow=try request("initialize",params:["clientType":"stickc-status-observer"],version:0,id:id)
                guard initRow["resultType"] as? String == "success",let result=initRow["result"] as? [String:Any],let assigned=result["clientId"] as? String else { throw IPCFrameError.invalidJSON }
                client=assigned
                var discovery=Date.distantPast
                while selection().0==id && !selection().1 {
                    if Date().timeIntervalSince(discovery)>=5 {
                        let row=try request("thread-owner-discovery",params:["hostId":"local","conversationId":id.uuidString.lowercased()],version:1,id:id)
                        let next=row["resultType"] as? String == "success" ? row["handledByClientId"] as? String : nil
                        let changed=next != owner
                        if changed {
                            if let owner=owner { try following(false,id:id,owner:owner) }
                            projection.reset();resync.reset();lifecycle.reset();owner=next;subscribed=nil;lastPublish = .distantPast
                            if let next=next { try following(true,id:id,owner:next);subscribed=id }
                        }
                        discovery=Date();ownerChecked=discovery
                        if changed {
                            try drainReady(id)
                            publish(id)
                        }
                    }
                    if let row=try read(until:Date().addingTimeInterval(0.4)) { try consume(row,id:id) }
                    publish(id)
                }
            } catch { onState?(id,.unknown) }
            cleanup()
            if !selection().1 { Thread.sleep(forTimeInterval:1) }
        }
        cleanup()
    }
}
