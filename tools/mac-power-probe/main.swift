import Foundation
import CoreBluetooth

// Passive ADC reader. Never subscribes to input/PTT or writes a control command.
final class PowerProbe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let expected = UUID(uuidString: UserDefaults(suiteName:"local.suncodexiot.stickc-bridge")?.string(forKey:"controllerPeripheralID") ?? "") ?? UUID(uuidString:"00000000-0000-0000-0000-000000000000")!
    let serviceID = CBUUID(string: "4c430001-7a83-4ab1-b0ef-c073c7587701")
    let powerID = CBUUID(string: "4c430006-7a83-4ab1-b0ef-c073c7587701")
    var central: CBCentralManager!
    var device: CBPeripheral?
    var power: CBCharacteristic?
    var pending = false
    var timer: Timer?
    var lastKey: String?
    let batteryRun = CommandLine.arguments.contains("--battery-run")
    var batterySince: Date?
    lazy var until = Date().addingTimeInterval(batteryRun ? 43200 : 1800)
    func start() {
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Date() > self.until { exit(0) }
            if let d = self.device, d.state == .connected, let c = self.power, !self.pending {
                self.pending = true; d.readValue(for: c)
            }
        }
    }
    func event(_ name: String) {
        let obj: [String: Any] = ["event": name, "at": ISO8601DateFormatter().string(from: Date())]
        emit(obj)
    }
    func emit(_ obj: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
            FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
        }
    }
    func connect() {
        guard central.state == .poweredOn else { return }
        if let d = central.retrievePeripherals(withIdentifiers: [expected]).first {
            device = d; d.delegate = self; central.connect(d)
        } else { central.scanForPeripherals(withServices: [serviceID]) }
    }
    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        if manager.state == .poweredOn { connect() }
        else { event("central-state-\(manager.state.rawValue)") }
    }
    func centralManager(_ manager: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard peripheral.identifier == expected else { return }
        device = peripheral; peripheral.delegate = self; manager.stopScan(); manager.connect(peripheral)
    }
    func centralManager(_ manager: CBCentralManager, didConnect peripheral: CBPeripheral) {
        pending = false; event("connected"); peripheral.discoverServices([serviceID])
    }
    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        power = nil; pending = false; event("disconnected-\(String(describing: error))")
        DispatchQueue.main.asyncAfter(deadline: .now()+3) { self.connect() }
    }
    func centralManager(_ manager: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        event("connect-failed-\(String(describing: error))")
        DispatchQueue.main.asyncAfter(deadline: .now()+3) { self.connect() }
    }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        power = nil; pending = false; peripheral.discoverServices([serviceID])
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let s = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            event("service-error"); return
        }
        peripheral.discoverCharacteristics([powerID], for: s)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        power = service.characteristics?.first(where: { $0.uuid == powerID })
        event(power == nil ? "power-characteristic-missing" : "power-reader-ready")
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == powerID else { return }
        pending = false
        guard error == nil, let data = characteristic.value, data.count == 20, data[0] == 1 else {
            event("read-error-\(String(describing: error))"); return
        }
        let a = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(a[i]) | Int(a[i+1]) << 8 }
        let ms = UInt32(a[2]) | UInt32(a[3]) << 8 | UInt32(a[4]) << 16 | UInt32(a[5]) << 24
        let key = data.base64EncodedString()
        guard key != lastKey else { return }; lastKey = key
        let supported = a[1]&0x80 != 0
        let lcdFresh = supported && a[1]&8 != 0
        emit(["at": ISO8601DateFormatter().string(from: Date()), "sample_ms": ms,
              "valid": a[1]&1 != 0, "charging": a[1]&2 != 0, "external_power": a[1]&4 != 0,
              "vbat_mv": u16(6), "charge_ma": Double(u16(8))/2,
              "discharge_ma": Double(u16(10))/2, "cpu_mhz": u16(12), "backlight_mv": u16(14),
              "hfp": a[16], "ble_flags": a[17], "source": a[18], "ptt": a[19],
              "lcd_diag_supported": supported, "lcd_registers_fresh": lcdFresh,
              "lcd_ldo2_enabled": lcdFresh && a[1]&0x10 != 0,
              "lcd_ldo3_enabled": lcdFresh && a[1]&0x20 != 0,
              "lcd_transfer_fault": supported && a[1]&0x40 != 0])
        if batteryRun {
            let quietBattery = a[1]&7 == 1 && a[16] == 3 && a[17]&7 == 7 && a[18] == 0 && a[19] == 0
            if quietBattery {
                if batterySince == nil { batterySince = Date(); event("battery-window-started") }
                if let start = batterySince, Date().timeIntervalSince(start) >= 210 {
                    event("battery-window-finished"); exit(0)
                }
            } else { batterySince = nil }
        }
    }
}
let probe = PowerProbe()
probe.start()
RunLoop.main.run()
