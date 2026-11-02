import Foundation
import CoreBluetooth
import Darwin

// Passive observer: no scanning, control writes, keys, cursor events, audio or bond changes.
// Buffer records off the delegate path; an extra observer still changes the measurement setup.
let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] {
    print("Usage: mac-input-trace [--seconds 900] [--after-motion 90]\nObserve only the known StickC input characteristic on a dedicated queue. JSONL stdout; SIGINT saves and releases this client. No control writes. --seconds accepts 10..43200; --after-motion 0 waits for manual stop. Latest 8192 records retained, startup metadata pinned.")
    exit(0)
}
var seconds = 900.0, afterMotion = 90.0
var index = 0
while index < args.count {
    guard index+1 < args.count, let n = Double(args[index+1]), n.isFinite else { exit(2) }
    switch args[index] {
    case "--seconds": guard n >= 10 && n <= 43200 else { exit(2) }; seconds = n
    case "--after-motion": guard n == 0 || (n >= 10 && n <= 43200) else { exit(2) }; afterMotion = n
    default: exit(2)
    }
    index += 2
}
func stamp() -> UInt64 { DispatchTime.now().uptimeNanoseconds/1000 }
final class ClockState {
    let lock = NSLock()
    var normal: UInt64 = 0, common: UInt64 = 0
    func set(_ isCommon: Bool) { lock.lock(); defer { lock.unlock() }; if isCommon { common=stamp() } else { normal=stamp() } }
    func ages(_ now: UInt64) -> (UInt64,UInt64) { lock.lock(); defer { lock.unlock() }; return (now >= normal ? now-normal:0, now >= common ? now-common:0) }
}
final class Trace: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let queue = DispatchQueue(label:"StickC.passive-input",qos:.userInitiated)
    let clocks = ClockState()
    let id = UUID(uuidString: UserDefaults(suiteName:"local.suncodexiot.stickc-bridge")?.string(forKey:"controllerPeripheralID") ?? "") ?? UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
    let service = CBUUID(string:"4c430001-7a83-4ab1-b0ef-c073c7587701")
    let input = CBUUID(string:"4c430005-7a83-4ab1-b0ef-c073c7587701")
    var central: CBCentralManager!, device: CBPeripheral?
    var records = TraceBuffer<[String:Any]>(capacity:8192)
    var startup: [String:Any]?
    var signals = [DispatchSourceSignal]()
    var deadline: DispatchSourceTimer?, watchdog: DispatchSourceTimer?
    var started: UInt64 = 0, motionAt: UInt64?, previousWatch: UInt64 = 0
    var finishing = false
    func record(_ row:[String:Any]) {
        guard !finishing else { return }
        var item=row; item["host_us"]=stamp()
        if row["event"] as? String == "start" { startup=item } else { records.append(item) }
    }
    func start() {
        // Queue all state mutations, including delegate calls, on this queue.
        for sig in [SIGINT,SIGTERM] {
            signal(sig,SIG_IGN)
            let source=DispatchSource.makeSignalSource(signal:sig,queue:queue)
            source.setEventHandler { self.finish("signal") }; source.resume(); signals.append(source)
        }
        for common in [false,true] {
            let timer=Timer(timeInterval:0.05,repeats:true) { _ in self.clocks.set(common) }
            RunLoop.main.add(timer,forMode:common ? .common:.default)
        }
        queue.async {
            self.started=stamp(); self.previousWatch=self.started
            self.record(["event":"start","wall_time":Date().timeIntervalSince1970,"delegate_queue":"dedicated serial","max_seconds":seconds,"after_motion_seconds":afterMotion,"scope":"Independent observer; not Bridge callback or air timestamp"])
            self.central=CBCentralManager(delegate:self,queue:self.queue)
            let timer=DispatchSource.makeTimerSource(queue:self.queue)
            timer.schedule(deadline:.now()+1,repeating:1)
            timer.setEventHandler {
                let now=stamp(), ages=self.clocks.ages(now)
                self.record(["event":"watch","queue_gap_us":now-self.previousWatch,"main_default_age_us":ages.0,"main_common_age_us":ages.1])
                self.previousWatch=now
                if afterMotion > 0,let first=self.motionAt,Double(now-first)/1e6>=afterMotion { self.finish("after motion limit") }
            }
            timer.resume();self.watchdog=timer
            let stop=DispatchSource.makeTimerSource(queue:self.queue)
            stop.schedule(deadline:.now()+seconds)
            stop.setEventHandler { self.finish("wall limit") };stop.resume();self.deadline=stop
        }
    }
    func finish(_ reason:String) {
        guard !finishing else { return }
        finishing=true
        let finish:[String:Any] = ["event":"finish","host_us":stamp(),"wall_time":Date().timeIntervalSince1970,"reason":reason,"motion_seen":motionAt != nil,"overwritten_records":records.overwritten,"retained_records":records.count]
        watchdog?.cancel();deadline?.cancel()
        // Release this client's connection only; never write CCCD false on a shared link.
        if let device=device { central.cancelPeripheralConnection(device) }
        let rows=(startup.map { [$0] } ?? []) + records.ordered() + [finish]
        DispatchQueue.global(qos:.utility).async {
            for row in rows {
                guard let data=try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]) else { continue }
                FileHandle.standardOutput.write(data);FileHandle.standardOutput.write(Data([10]))
            }
            fflush(stdout)
            // Let CoreBluetooth process connection release on its dedicated queue.
            self.queue.asyncAfter(deadline:.now()+0.5) { exit(0) }
        }
    }
    func centralManagerDidUpdateState(_ manager:CBCentralManager) {
        record(["event":"central","state":manager.state.rawValue])
        guard manager.state == .poweredOn else { return }
        guard let d=manager.retrievePeripherals(withIdentifiers:[id]).first else { finish("known device unavailable; no scan attempted");return }
        device=d;d.delegate=self;manager.connect(d)
    }
    func centralManager(_ manager:CBCentralManager,didConnect peripheral:CBPeripheral) {
        record(["event":"connect"]);peripheral.discoverServices([service])
    }
    func centralManager(_ manager:CBCentralManager,didFailToConnect peripheral:CBPeripheral,error:Error?) { record(["event":"connect-failed","error":String(describing:error)]);finish("connect failed") }
    func centralManager(_ manager:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?) {
        record(["event":"disconnect","error":String(describing:error)]);finish("disconnected")
    }
    func peripheral(_ peripheral:CBPeripheral,didDiscoverServices error:Error?) {
        guard error == nil,let svc=peripheral.services?.first(where:{$0.uuid==service}) else { finish("no service");return }
        peripheral.discoverCharacteristics([input],for:svc)
    }
    func peripheral(_ peripheral:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        guard error == nil,let c=service.characteristics?.first(where:{$0.uuid==input}) else { finish("no input");return }
        peripheral.setNotifyValue(true,for:c)
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateNotificationStateFor characteristic:CBCharacteristic,error:Error?) {
        record(["event":"notify","enabled":characteristic.isNotifying,"error":String(describing:error)])
        if error != nil || !characteristic.isNotifying { finish("subscribe failed") }
        else { fputs("READY: passive input subscribed; capture buffered until exit\n",stderr) }
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?) {
        let received=stamp()
        guard error == nil,characteristic.uuid==input,let value=characteristic.value else { return }
        let b=[UInt8](value)
        guard b.count==20,(b[0]==1 || b[0]==3) else { return }
        func word(_ i:Int)->UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[i+$1]) << (8*$1) } }
        let axes=(16..<20).map { Int(Int8(bitPattern:b[$0])) }
        if (abs(axes[0])>10 || abs(axes[1])>10 || abs(axes[2])>20 || abs(axes[3])>20),motionAt==nil { motionAt=received;fputs("MOTION: capture started\n",stderr) }
        record(["event":"input","received_us":received,"device_ms":word(12),"boot":word(4),"flags":b[1],"action":b[2],"x":axes[0],"y":axes[1],"gx":axes[2],"gy":axes[3]])
    }
}
let trace=Trace();trace.start();RunLoop.main.run()
