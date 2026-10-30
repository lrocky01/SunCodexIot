import Foundation

// Optional, local-only timing capture. No additional Bluetooth client or control
// writes, no composer text, no change to pointer pacing or the 180ms stop guard.
final class BridgeInputDiagnostics {
    static func nowUS() -> UInt64 { DispatchTime.now().uptimeNanoseconds/1000 }
    private let lock = NSLock()
    private let writer = DispatchQueue(label:"StickC.input-diagnostics",qos:.utility)
    private var records = TraceBuffer<[String:Any]>(capacity:8192)
    private var active = true
    private var lastMainUS: UInt64
    private var lastWatchUS = BridgeInputDiagnostics.nowUS()
    private var lastWatchReportUS = BridgeInputDiagnostics.nowUS()
    private var watchPeakUS: UInt64 = 0
    private var previousMoving = false
    private var watchdog: DispatchSourceTimer?
    private let startUS = BridgeInputDiagnostics.nowUS()
    private let startWall = Date().timeIntervalSince1970

    init(watchdogEnabled: Bool = true) {
        lastMainUS = BridgeInputDiagnostics.nowUS()
        if watchdogEnabled {
            let timer = DispatchSource.makeTimerSource(queue:writer)
            timer.schedule(deadline:.now()+0.05,repeating:0.05,leeway:.milliseconds(5))
            timer.setEventHandler { [weak self] in self?.checkMain() }
            watchdog=timer;timer.resume()
        }
    }
    private func checkMain() {
        let now=Self.nowUS()
        lock.lock();defer { lock.unlock() }
        guard active else { return }
        let watchGap=now >= lastWatchUS ? now-lastWatchUS:0
        lastWatchUS=now;watchPeakUS=max(watchPeakUS,watchGap)
        let mainGap=now >= lastMainUS ? now-lastMainUS:0
        if now >= lastWatchReportUS,now-lastWatchReportUS>=1000000 {
            records.append(["event":"watch","host_us":now,"main_gap_us":mainGap,"watch_gap_peak_us":watchPeakUS])
            lastWatchReportUS=now;watchPeakUS=0
        }
        if mainGap>50000 { records.append(["event":"main-gap","host_us":now,"gap_us":mainGap,"watch_gap_us":watchGap]) }
    }
    func mainPulse(at now: UInt64) -> UInt64 {
        lock.lock();defer { lock.unlock() }
        let gap=now >= lastMainUS ? now-lastMainUS:0
        lastMainUS=now
        return gap
    }
    func input(_ frame: ControllerFrame, receivedUS: UInt64, accepted: Bool) {
        lock.lock();defer { lock.unlock() }
        guard active else { return }
        records.append(["event":"input","host_us":receivedUS,"received_us":receivedUS,
                        "device_ms":frame.uptime,"boot":frame.boot,"flags":frame.flags,"action":frame.event,
                        "x":Int(frame.x),"y":Int(frame.y),"gx":Int(frame.gx),"gy":Int(frame.gy),"accepted":accepted])
    }
    func pointer(_ frame: ControllerFrame?, at now: UInt64, gapUS: UInt64,
                 ageMS: Double, reason: String, outputCostUS: UInt64 = 0) {
        let velocity=frame.map { ControllerMotion.velocity($0) } ?? (0,0)
        let moving=abs(velocity.0)+abs(velocity.1)>0.01
        lock.lock();defer { lock.unlock() }
        guard active else { return }
        let record=moving || previousMoving
        previousMoving=moving
        guard record else { return }
        var row:[String:Any]=["event":"pointer","host_us":now,"tick_gap_us":gapUS,
                              "input_age_ms":ageMS,"reason":reason,"output_cost_us":outputCostUS]
        if let frame=frame { row["device_ms"]=frame.uptime;row["boot"]=frame.boot }
        // Only input rows are accepted by the independent cadence analyzer.
        row["vx"]=velocity.0;row["vy"]=velocity.1
        records.append(row)
    }
    func snapshotForTesting() -> [[String:Any]] {
        lock.lock();defer { lock.unlock() };return records.ordered()
    }
    func stop(directory: URL, completion: @escaping (Result<URL,Error>)->Void) {
        lock.lock()
        guard active else { lock.unlock();completion(.failure(NSError(domain:"StickCTrace",code:1)));return }
        active=false
        let rows=records.ordered(),overwritten=records.overwritten
        lock.unlock()
        watchdog?.cancel();watchdog=nil
        let start:[String:Any]=["event":"start","host_us":startUS,"wall_time":startWall,
                               "scope":"Actual Bridge callback/timer and move-call timing; not radio air time or observed OS cursor motion"]
        let finish:[String:Any]=["event":"finish","host_us":Self.nowUS(),"wall_time":Date().timeIntervalSince1970,
                                "overwritten_records":overwritten,"retained_records":rows.count]
        writer.async {
            do {
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let url=directory.appendingPathComponent("input-diag-\(UUID().uuidString.lowercased()).jsonl")
                guard FileManager.default.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600]) else {
                    throw NSError(domain:"StickCTrace",code:2)
                }
                let handle=try FileHandle(forWritingTo:url)
                defer { try? handle.close() }
                for row in [start]+rows+[finish] {
                    let data=try JSONSerialization.data(withJSONObject:row,options:[.sortedKeys])
                    try handle.write(contentsOf:data);try handle.write(contentsOf:Data([10]))
                }
                completion(.success(url))
            } catch { completion(.failure(error)) }
        }
    }
}
