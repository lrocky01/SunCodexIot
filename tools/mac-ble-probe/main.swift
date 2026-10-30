import Foundation
import CoreBluetooth
import Darwin
setbuf(stdout, nil)

// No CoreBluetooth manager is created for --help; building/help never scans.
if CommandLine.arguments.contains("--help") {
    print("Usage: mac-ble-probe [--seconds 300]\nCommands: ping mic mute tone on off quit\nAuto: 10 initial PINGs, then an encrypted keepalive PING every 5s.\nSupports tone-only v0.1.x and PTT/JoyC mux v0.2.x. MIC requires an open HFP input; it pauses JoyC, maximum 60s.")
    exit(0)
}
let args = Array(CommandLine.arguments.dropFirst())
var duration: Double = 300
if !args.isEmpty {
    guard args.count == 2, args[0] == "--seconds", let number = Double(args[1]),
          number.isFinite, number >= 15, number <= 3600 else {
        fputs("Expected --seconds 15..3600, or --help\n", stderr)
        exit(2)
    }
    duration = number
}

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let serviceID = CBUUID(string: "4c430001-7a83-4ab1-b0ef-c073c7587701")
    let statusID = CBUUID(string: "4c430002-7a83-4ab1-b0ef-c073c7587701")
    let controlID = CBUUID(string: "4c430003-7a83-4ab1-b0ef-c073c7587701")
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var control: CBCharacteristic?
    var status: CBCharacteristic?
    var started = false
    var finishing = false
    var autoPings = 0
    var keepalivePings = 0
    var keepaliveTicks = 0
    var notifications = 0
    var simultaneous = 0
    var baselineAck: UInt16?
    var latestAck: UInt16 = 0
    var lastNotify: Date?
    var maxGap: TimeInterval = 0
    var pingTimer: Timer?

    func start() {
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            if let self = self, !self.started { self.finish("No ready BLE service after 30s. Hold B for 3s, check Bluetooth permission and retry.", code: 1) }
        }
        DispatchQueue.global().async {
            while let line = readLine() {
                DispatchQueue.main.async { [weak self] in self?.command(line) }
            }
        }
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        switch manager.state {
        case .poweredOn:
            print("Scanning for StickC-Codex-Probe. Open pairing window: hold B for 3s.")
            manager.scanForPeripherals(withServices: [serviceID])
        case .unauthorized: finish("Bluetooth permission denied. Allow this terminal/tool in System Settings > Privacy & Security > Bluetooth.", code: 1)
        case .poweredOff: print("Turn Mac Bluetooth on.")
        case .unsupported: finish("Bluetooth LE is unsupported.", code: 1)
        default: break
        }
    }

    func centralManager(_ manager: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard peripheral == nil else { return }
        peripheral = device
        device.delegate = self
        manager.stopScan()
        print("Connecting \(device.name ?? "StickC probe") id=\(device.identifier). Accept the Mac pairing prompt if shown.")
        manager.connect(device)
    }

    func centralManager(_ manager: CBCentralManager, didConnect device: CBPeripheral) {
        device.discoverServices([serviceID])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        finish("BLE connection failed: \(String(describing: error))", code: 1)
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        if !finishing { finish("BLE disconnected: \(String(describing: error))", code: 1) }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error { finish("Service discovery failed: \(error)", code: 1); return }
        guard let service = device.services?.first(where: { $0.uuid == serviceID }) else {
            finish("Probe service missing.", code: 1); return
        }
        device.discoverCharacteristics([statusID, controlID], for: service)
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error { finish("Characteristic discovery failed: \(error)", code: 1); return }
        status = service.characteristics?.first(where: { $0.uuid == statusID })
        control = service.characteristics?.first(where: { $0.uuid == controlID })
        guard let status = status, control != nil else { finish("Probe characteristics missing.", code: 1); return }
        // Encrypted CCCD write prompts pairing when necessary. Firmware rejects unencrypted controls.
        device.setNotifyValue(true, for: status)
    }

    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error { finish("Notify/encryption failed: \(error). Reopen pairing window and retry.", code: 1); return }
        guard characteristic.isNotifying else { finish("Notifications are off.", code: 1); return }
        print("Notify enabled. Auto-send 10 PINGs, then a keepalive every 5s. Type: ping | mic | mute | tone | on | off | quit")
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error { print("Status read error: \(error)"); return }
        guard let value = characteristic.value, value.count == 20 else { print("Invalid status length"); return }
        let b = [UInt8](value)
        guard b[0] == 1 || b[0] == 2 else { finish("Unsupported protocol version \(b[0])", code: 1); return }
        let toneOnly = b[4] & 0x20 != 0
        let mux = b[4] & 0x40 != 0
        guard toneOnly != mux, (!toneOnly || (b[4] & 0x10 == 0 && b[1] != 1)) else {
            finish("Invalid/unsupported hardware profile flags", code: 1)
            return
        }
        func u16(_ n: Int) -> UInt16 { UInt16(b[n]) | UInt16(b[n+1]) << 8 }
        func u32(_ n: Int) -> UInt32 { UInt32(u16(n)) | UInt32(u16(n+2)) << 16 }
        let now = Date()
        if let previous = lastNotify { maxGap = max(maxGap, now.timeIntervalSince(previous)) }
        lastNotify = now
        notifications += 1
        if b[1] == 2 && b[2] == 3 && (b[3] == 2 || b[3] == 3) && b[4] & 7 == 7 { simultaneous += 1 }
        latestAck = u16(6)
        if !started {
            started = true
            baselineAck = latestAck
            Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                self?.finish("Connected observation time limit reached.")
            }
            pingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                guard let self = self, !self.finishing else { timer.invalidate(); return }
                if self.autoPings < 10 { self.write(1); self.autoPings += 1 }
                else {
                    self.keepaliveTicks += 1
                    if self.keepaliveTicks == 5 {
                        self.keepaliveTicks = 0
                        self.write(1)
                        self.peripheral?.readRSSI()
                        self.keepalivePings += 1
                    }
                }
            }
        }
        let source = ["MUTE", "MIC", "TONE"][min(Int(b[1]), 2)]
        let codec = b[3] == 3 ? "mSBC/16k" : (b[3] == 2 ? "CVSD/8k" : "no-audio")
        print(String(format: "seq=%u source=%@ HFP=%u audio=%@ flags=0x%02x ack=%u last=%02x peak=%u underrun=%u heap=%uKiB",
                     u32(8), source, b[2], codec, b[4], latestAck, b[5], u16(16), u32(12), u16(18)))
    }

    func peripheral(_ device: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error { print("Control write failed: \(error)") }
    }

    func peripheral(_ device: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if let error = error { print("RSSI read failed: \(error)") }
        else { print("RSSI=\(RSSI.intValue)dBm") }
    }

    func write(_ byte: UInt8) {
        guard let device = peripheral, device.state == .connected, let control = control else {
            print("Control is not ready."); return
        }
        device.writeValue(Data([byte]), for: control, type: .withResponse)
    }

    func command(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let commands: [String: UInt8] = ["ping":1, "mic":2, "mute":3, "tone":4, "on":5, "off":6]
        if text == "quit" { finish("User finished.") }
        else if let byte = commands[text] { write(byte) }
        else if !text.isEmpty { print("Commands: ping mic mute tone on off quit") }
    }

    func finish(_ message: String, code: Int32 = 0) {
        guard !finishing else { return }
        finishing = true
        central?.stopScan()
        pingTimer?.invalidate()
        print(message)
        let delta = latestAck &- (baselineAck ?? latestAck)
        print("Summary: notifications=\(notifications), HFP-TONE+encrypted BLE samples=\(simultaneous), max notify gap=\(String(format: "%.2f", maxGap))s, auto PINGs=\(autoPings), keepalive PINGs=\(keepalivePings), all-command ack delta=\(delta). Verify actual PCM separately; a MIC status alone does not prove captured speech.")
        // Best effort mute on normal quit/timeout. Ctrl-C/power loss cannot guarantee this.
        if peripheral?.state == .connected && control != nil { write(3) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let device = self.peripheral { self.central?.cancelPeripheralConnection(device) }
            exit(code)
        }
    }
}

let probe = Probe()
probe.start()
RunLoop.main.run()
