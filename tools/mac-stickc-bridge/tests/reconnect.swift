import Foundation

// Transport adapters only. The tested methods are extracted from main.swift.
enum RadioState: Int { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
enum DeviceState { case disconnected, connecting, connected }
final class CBCharacteristic {}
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
let kIOReturnSuccess: Int32 = 0
final class IOBluetoothDevice {
    static let lock=NSLock()
    static var count=0
    static var blocked: DispatchSemaphore?
    static var result: Int32=0
    init?(addressString: String) {}
    func openConnection() -> Int32 {
        Self.lock.lock();Self.count += 1
        let block=Self.blocked,value=Self.result;Self.blocked=nil;Self.lock.unlock()
        if let block=block { precondition(block.wait(timeout:.now()+3) == .success) }
        return value
    }
    static var calls: Int { lock.lock();defer {lock.unlock()};return count }
    static func reset(result: Int32=0, blocked: DispatchSemaphore?=nil) {
        lock.lock();defer {lock.unlock()};count=0;Self.result=result;Self.blocked=blocked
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
    var terminating=false,openingHFP=false,armed=true,finishing=true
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
    IOBluetoothDevice.reset()
    let b=Bridge()
    let p=device(b),manager=b.central!
    manager.state = .resetting;b.centralManagerDidUpdateState(manager)
    precondition(b.peripheral==nil && p.delegate==nil && b.control==nil && b.status==nil && b.ptt==nil && b.input==nil)
    precondition(b.inputFrame==nil && b.aPressTarget==nil && b.aPressHadDraft==nil && b.latestFrame==nil)
    precondition(!b.writes.active && b.gate.resets==1 && b.inputGate.resets==1)
    precondition(b.lastStatus == .distantPast && b.lastInput == .distantPast && b.notificationsReadyAt == .distantFuture)
    precondition(b.panel?.control==false && b.panel?.audio==nil && b.lastIdentityPacket==nil)
    precondition(b.aborts.count==1 && b.armed && b.finishing,"clear transport without bypassing audio-finish or user enable state")
    precondition(manager.cancels==0 && manager.stops==0 && IOBluetoothDevice.calls==0,"no radio APIs while manager unavailable")
    manager.state = .poweredOn;b.centralManagerDidUpdateState(manager)
    wait("reconnect after resetting") {manager.connects==1}
    precondition(IOBluetoothDevice.calls==1 && b.peripheral === p)
    b.centralManagerDidUpdateState(manager);pump()
    precondition(manager.connects==1 && IOBluetoothDevice.calls==1,"duplicate poweredOn does not duplicate connections")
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
    IOBluetoothDevice.reset()
    let b=Bridge();_ = device(b)
    for state: RadioState in [.poweredOff,.unauthorized,.unsupported,.unknown] {
        b.central.state=state;b.centralManagerDidUpdateState(b.central)
        precondition(b.peripheral==nil && b.reconnectWork==nil)
    }
    precondition(IOBluetoothDevice.calls==0)
    b.central.state = .poweredOn;b.retryConnection(after:0.01)
    b.central.state = .poweredOff;b.centralManagerDidUpdateState(b.central);pump(0.04)
    precondition(IOBluetoothDevice.calls==0 && b.reconnectWork==nil,"pending retry invalidated on radio loss")
    b.terminating=true
    print("PASS: poweredOff/unauthorized/unsupported/unknown clear state without polling or granting permissions; stale retries canceled")
}
do {
    let blocked=DispatchSemaphore(value:0);IOBluetoothDevice.reset(blocked:blocked)
    let b=Bridge(),p=CBPeripheral(UUID(uuidString:"11111111-2222-4333-8444-555555555555")!)
    b.central.devices=[p];b.openHFPThenBLE()
    wait("HFP open started") {IOBluetoothDevice.calls==1}
    b.central.state = .resetting;b.centralManagerDidUpdateState(b.central)
    b.central.state = .poweredOn;b.centralManagerDidUpdateState(b.central)
    precondition(b.central.connects==0 && IOBluetoothDevice.calls==1)
    blocked.signal();wait("fresh HFP open after old completion") {b.central.connects==1}
    precondition(IOBluetoothDevice.calls==2,"old-generation HFP success is not reused")
    b.terminating=true
    print("PASS: delayed HFP completion cannot authorize BLE for a newer transport generation; one HFP call in flight")
}
do {
    IOBluetoothDevice.reset()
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
    IOBluetoothDevice.reset(result:1)
    let b=Bridge();b.openHFPThenBLE();wait("failed HFP schedules retry") {b.reconnectWork != nil}
    precondition(b.central.connects==0 && b.central.scans==0,"no BLE until HFP succeeds")
    b.central.state = .poweredOff;b.centralManagerDidUpdateState(b.central)
    precondition(b.reconnectWork==nil);b.terminating=true
    print("PASS: HFP failure retains existing retry cadence; no BLE-first fallback or overlapping connects")
}

do {
    IOBluetoothDevice.reset()
    let b=Bridge()
    for value in ["","not-an-address","00:00:00:00:00:00"] {
        b.controllerAddress=value;b.openHFPThenBLE();pump()
    }
    b.controllerAddress="02:00:00:00:00:01"
    b.expectedID=UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
    b.openHFPThenBLE();pump()
    precondition(IOBluetoothDevice.calls==0 && b.central.connects==0 && b.central.scans==0)
    precondition(b.presentation=="Configure your controller binding first")
    print("PASS: unconfigured public builds never open a developer device or start a connection")
}
