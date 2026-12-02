import Foundation

// Transport adapters only. The tested methods are extracted from main.swift.
enum RadioState: Int { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
enum DeviceState { case disconnected, connecting, connected }
final class CBCharacteristic { var isNotifying = true }
final class CBPeripheral {
    let identifier: UUID
    var state = DeviceState.disconnected
    weak var delegate: AnyObject?
    var serviceQueries=0
    init(_ id: UUID) { identifier=id }
    func discoverServices(_ services: [String]) { serviceQueries += 1 }
}
final class CBCentralManager {
    var state = RadioState.poweredOn
    var devices=[CBPeripheral]()
    var connects=0, cancels=0, scans=0, stops=0
    func retrievePeripherals(withIdentifiers ids: [UUID]) -> [CBPeripheral] { devices.filter { ids.contains($0.identifier) } }
    func scanForPeripherals(withServices services: [String]) { precondition(state == .poweredOn); scans += 1 }
    func stopScan() { precondition(state == .poweredOn); stops += 1 }
    func connect(_ device: CBPeripheral) { precondition(state == .poweredOn);connects += 1;device.state = .connecting }
    func cancelPeripheralConnection(_ device: CBPeripheral) { precondition(state == .poweredOn);cancels += 1;device.state = .disconnected }
}
// Callbacks are delivered explicitly to exercise fallback, reset and late completion.
final class HFPWarmup {
    static var instances = [HFPWarmup]()
    static var automatic = true
    var stopped = false
    var completion: ((Bool, String) -> Void)?
    var serviceCompletion: ((Bool) -> Void)?
    init(address: String) { Self.instances.append(self) }
    func start(_ callback: @escaping (Bool, String) -> Void) {
        completion = callback
        if Self.automatic { DispatchQueue.main.async { callback(true, "rendering") } }
    }
    func stop() { stopped = true }
    func reconnectService(_ callback: @escaping (Bool) -> Void) { serviceCompletion = callback }
    static func reset(automatic: Bool = true) {
        instances = []
        Self.automatic = automatic
    }
}
struct FakeGate { var resets=0;mutating func reset() {resets += 1} }
struct FakeWrites { var active=true;mutating func reset() {active=false} }
final class Panel {
    var audio: Bool?=true, control: Bool?=true
    func updateLinks(audio: Bool?,control: Bool?) {self.audio=audio;self.control=control}
}
final class Bridge {
    let serviceID="test"
    var expectedID=UUID(uuidString:"11111111-2222-4333-8444-555555555555")!
    var controllerAddress="02:00:00:00:00:01"
    // PRODUCTION_BINDING_CHECK
    var central: CBCentralManager! = CBCentralManager()
    var peripheral: CBPeripheral?
    var control: CBCharacteristic?=CBCharacteristic(),status: CBCharacteristic?=CBCharacteristic()
    var ptt: CBCharacteristic?=CBCharacteristic(),input: CBCharacteristic?=CBCharacteristic()
    var terminating=false,armed=true,finishing=true
    var hfpWarmup: HFPWarmup?, bleAllowed=false
    var hfpRecovery: HFPWarmup?
    var nextHFPRecovery = Date.distantPast
    var lastHFPService: UInt8?
    var session: UInt32?
    var audioSetupLimit: TimeInterval = 9, controlSetupLimit: TimeInterval = 18
    var connectionGeneration: UInt64=0
    var reconnectWork: DispatchWorkItem?
    var gate=FakeGate(),inputGate=FakeGate(),writes=FakeWrites()
    var inputFrame: String?="old",aPressTarget: String?="old",aPressHadDraft: Bool?=true,latestFrame: String?="old"
    var lastInput=Date(),lastStatus=Date(),lastPTT=Date(),lastPing=Date(),notificationsReadyAt=Date()
    var audioCode: UInt8=3,lastAudioLog: UInt8=3,lastGyroFlags: UInt8?=4
    var lastIdentityPacket: Data?=Data([1]),lastScreenWrite=Date(),titleLargeRejected=true,titleRetryAt=Date()
    var panel: Panel?=Panel()
    var aborts=[String](),logs=[String](),titlePreparations=0,presentation=""
    func abort(_ reason: String) { aborts.append(reason) }
    func log(_ line: String) { logs.append(line) }
    func label(_ line: String) {presentation=line}
    func prepareTitle() {titlePreparations += 1}
    // PRODUCTION_CONNECTION_METHODS
}
func pump(_ seconds: TimeInterval=0.02) { RunLoop.current.run(until:Date().addingTimeInterval(seconds)) }
func wait(_ description: String,_ condition: () -> Bool) {
    let end=Date().addingTimeInterval(2)
    while !condition() && Date()<end {pump(0.005)}
    precondition(condition(),description)
}
func device(_ b: Bridge) -> CBPeripheral {
    let p=CBPeripheral(b.expectedID);p.state = .connected;p.delegate=b
    b.peripheral=p;b.central.devices=[p];return p
}

do {
    HFPWarmup.reset()
    let b=Bridge()
    let p=device(b),manager=b.central!
    manager.state = .resetting;b.centralManagerDidUpdateState(manager)
    precondition(b.peripheral==nil && p.delegate==nil && b.control==nil && b.status==nil && b.ptt==nil && b.input==nil)
    precondition(b.inputFrame==nil && b.aPressTarget==nil && b.aPressHadDraft==nil && b.latestFrame==nil)
    precondition(!b.writes.active && b.gate.resets==1 && b.inputGate.resets==1)
    precondition(b.lastStatus == .distantPast && b.lastInput == .distantPast && b.notificationsReadyAt == .distantFuture)
    precondition(b.panel?.control==false && b.panel?.audio==nil && b.lastIdentityPacket==nil)
    precondition(b.aborts.count==1 && b.armed && b.finishing,"clear transport without bypassing audio-finish or user enable state")
    precondition(manager.cancels==0 && manager.stops==0 && HFPWarmup.instances.count==0,"no radio APIs while manager unavailable")
    manager.state = .poweredOn;b.centralManagerDidUpdateState(manager)
    wait("reconnect after resetting") {manager.connects==1}
    precondition(HFPWarmup.instances.count==1 && b.peripheral === p)
    b.centralManagerDidUpdateState(manager);pump()
    precondition(manager.connects==1 && HFPWarmup.instances.count==1,"duplicate poweredOn does not duplicate connections")
    p.state = .connected;b.centralManager(manager,didConnect:p)
    precondition(p.serviceQueries==1)
    let other=CBPeripheral(b.expectedID);other.state = .disconnected
    b.centralManager(manager,didDisconnectPeripheral:other,error:nil)
    b.centralManager(CBCentralManager(),didConnect:p)
    precondition(b.peripheral === p && p.serviceQueries==1,"stale manager/peripheral callbacks ignored")
    p.state = .connecting;b.centralManager(manager,didDisconnectPeripheral:p,error:nil)
    precondition(b.peripheral === p,"late disconnect must not erase new connecting attempt")
    b.terminating=true
    print("PASS: resetting clears handles, write/input state and stale UI; poweredOn reconnects HFP first; stale callbacks isolated")
}
do {
    HFPWarmup.reset()
    let b=Bridge();_ = device(b)
    for state: RadioState in [.poweredOff,.unauthorized,.unsupported,.unknown] {
        b.central.state=state;b.centralManagerDidUpdateState(b.central)
        precondition(b.peripheral==nil && b.reconnectWork==nil)
    }
    precondition(HFPWarmup.instances.count==0)
    b.central.state = .poweredOn;b.retryConnection(after:0.01)
    b.central.state = .poweredOff;b.centralManagerDidUpdateState(b.central);pump(0.04)
    precondition(HFPWarmup.instances.count==0 && b.reconnectWork==nil,"pending retry invalidated on radio loss")
    b.terminating=true
    print("PASS: poweredOff/unauthorized/unsupported/unknown clear state without polling or granting permissions; stale retries canceled")
}
do {
    HFPWarmup.reset(automatic: false)
    let b=Bridge(), manager=b.central!
    let p=CBPeripheral(b.expectedID)
    manager.devices=[p]; b.openHFPThenBLE()
    let stale = HFPWarmup.instances[0]
    b.centralManager(manager,didDiscover:p,advertisementData:[:],rssi:0)
    precondition(manager.connects==0,"late discovery must not bypass HFP")
    manager.state = .resetting; b.centralManagerDidUpdateState(manager)
    manager.state = .poweredOn; b.centralManagerDidUpdateState(manager)
    precondition(stale.stopped && manager.connects==0 && HFPWarmup.instances.count==2)
    stale.completion?(true, "late audio callback")
    precondition(manager.connects==0,"stale readiness must not start BLE")
    let active=HFPWarmup.instances[1]
    active.completion?(true, "rendering")
    precondition(manager.connects==1 && !active.stopped)
    b.stopHFPWarmup("encrypted controls ready")
    precondition(active.stopped && b.hfpWarmup==nil && manager.connects==1)
    b.terminating=true
    print("PASS: target output gates BLE; only current generation can connect; encrypted readiness releases audio")

}
do {
    HFPWarmup.reset()
    let b=Bridge();_ = device(b);b.lastStatus = .distantPast
    b.resumeBluetooth();wait("wake recovery") {b.central.connects==1}
    precondition(b.central.cancels==1 && b.aborts.count==1)
    b.lastStatus=Date();b.peripheral?.state = .connected
    b.resumeBluetooth();pump();precondition(b.central.cancels==1,"fresh healthy link is preserved")
    b.terminating=true;b.invalidateBLE("test end",cancel:false)
    b.retryConnection(after:0);b.centralManagerDidUpdateState(b.central);b.resumeBluetooth();pump()
    precondition(b.central.connects==1 && b.reconnectWork==nil,"shutdown never starts reconnect")
    print("PASS: Mac wake recovers stale handles, preserves fresh links and cannot reconnect during shutdown")
}
do {
    HFPWarmup.reset(automatic: false)
    let b=Bridge()
    b.audioSetupLimit=0.03
    b.openHFPThenBLE(); b.resumeBluetooth()
    precondition(HFPWarmup.instances.count==1 && b.central.scans==0)
    let attempt=HFPWarmup.instances[0]
    wait("voice setup fallback") {b.central.scans==1}
    precondition(attempt.stopped && b.bleAllowed)
    attempt.completion?(true,"late audio"); b.resumeBluetooth()
    precondition(b.central.scans==1 && HFPWarmup.instances.count==1)
    b.centralManager(b.central,didDiscover:CBPeripheral(b.expectedID),advertisementData:[:],rssi:0)
    precondition(b.central.connects==1,"joystick available after audio timeout")
    print("PASS: bounded audio setup, single BLE fallback, no late warmup on a healthy BLE link")
}
do {
    HFPWarmup.reset(automatic: false)
    let b=Bridge()
    b.openHFPThenBLE()
    let attempt=HFPWarmup.instances[0]
    attempt.completion?(false,"cannot open target")
    precondition(b.central.scans==1 && attempt.stopped,"explicit failure allows immediate BLE")
    b.invalidateBLE("test radio recovery",cancel:false)
    b.controlSetupLimit=0.02
    b.openHFPThenBLE()
    let next=HFPWarmup.instances[1]
    next.completion?(true,"target rendering")
    wait("release audio when BLE never subscribes") {next.stopped}
    precondition(b.bleAllowed && b.hfpWarmup==nil && b.central.scans==2)
    print("PASS: explicit failure preserves BLE; slow BLE cannot hold audio indefinitely")
}

do {
    HFPWarmup.reset()
    let b = Bridge(), now = Date()
    let p = device(b)
    b.finishing = false
    b.updateHFPService(0, controlReady: false, now: now)
    b.notificationsReadyAt = .distantFuture
    b.updateHFPService(0, controlReady: true, now: now)
    precondition(HFPWarmup.instances.isEmpty, "wait for encrypted notifications")
    b.notificationsReadyAt = now
    b.session = 1
    b.updateHFPService(0, controlReady: true, now: now)
    precondition(HFPWarmup.instances.isEmpty, "do not interfere with native dictation")
    b.session = nil
    b.updateHFPService(0, controlReady: true, now: now)
    let first = HFPWarmup.instances[0]
    precondition(first.serviceCompletion != nil && first.completion == nil, "request Classic only, without opening SCO")
    b.updateHFPService(0, controlReady: true, now: now.addingTimeInterval(20))
    precondition(HFPWarmup.instances.count == 1, "single flight")
    first.serviceCompletion?(false)
    b.updateHFPService(0, controlReady: true, now: now.addingTimeInterval(5))
    precondition(HFPWarmup.instances.count == 1, "transient failures are rate limited")
    b.updateHFPService(0, controlReady: true, now: now.addingTimeInterval(15))
    let second = HFPWarmup.instances[1]
    second.serviceCompletion?(true)
    b.updateHFPService(3, controlReady: true, now: now.addingTimeInterval(16))
    b.updateHFPService(3, controlReady: true, now: now.addingTimeInterval(30))
    precondition(HFPWarmup.instances.count == 2 && b.lastHFPService == 3, "idle SCO must not trigger reconnect")
    precondition(b.peripheral === p && b.central.cancels == 0 && b.central.connects == 0)
    b.updateHFPService(0, controlReady: true, now: now.addingTimeInterval(31))
    let latest = HFPWarmup.instances[2]
    b.invalidateBLE("test disconnect", cancel: false)
    latest.serviceCompletion?(false)
    precondition(latest.stopped && b.hfpRecovery == nil && b.lastHFPService == nil)
    print("PASS: BLE-only wake retries HFP independently; no SCO, no BLE reset and no stale recovery")
}

do {
    HFPWarmup.reset()
    let b = Bridge()
    for invalid in ["", "not-an-address", "00:00:00:00:00:00"] {
        b.controllerAddress = invalid
        b.openHFPThenBLE()
    }
    b.controllerAddress = "02:00:00:00:00:01"
    let original = device(b)
    b.expectedID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    b.finishing = false
    b.updateHFPService(0, controlReady: true, now: Date())
    precondition(b.peripheral === original && HFPWarmup.instances.isEmpty)
    b.peripheral = nil
    b.openHFPThenBLE()
    precondition(HFPWarmup.instances.isEmpty && b.central.connects == 0 && b.central.scans == 0)
    precondition(b.presentation == "Configure your controller binding first")
    print("PASS: unconfigured public builds cannot open HFP or BLE")
}
