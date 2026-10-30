import Foundation

enum ComposerClickAction: Equatable { case acceptPrediction, sendDraft, retry, unavailable }
enum ComposerClickPolicy {
    static func action(draftAtPress: Bool?, draftNow: Bool?) -> ComposerClickAction {
        guard let before = draftAtPress, let now = draftNow else { return .unavailable }
        // A draft appearing during a press must never turn acceptance into submission.
        if before != now { return .retry }
        return now ? .sendDraft : .acceptPrediction
    }
}

struct ControllerFrame {
    let version: UInt8
    let flags: UInt8, event: UInt8, age: UInt8
    let boot: UInt32, eventID: UInt32, uptime: UInt32
    let x: Int8, y: Int8, gx: Int8, gy: Int8
    var blocked: Bool { flags & 8 != 0 }
    var aDown: Bool { flags & 64 != 0 }
    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count == 20, (b[0] == 1 || b[0] == 3), b[1] & 128 == 0, b[2] <= 3 else { return nil }
        func word(_ n: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[n+$1]) << (8*$1) } }
        version = b[0]; flags = b[1]; event = b[2]; age = b[3]; boot = word(4); eventID = word(8); uptime = word(12)
        x = Int8(bitPattern: b[16]); y = Int8(bitPattern: b[17]); gx = Int8(bitPattern: b[18]); gy = Int8(bitPattern: b[19])
    }
}
struct ControllerDecision {
    var event: UInt8?
    var ack: UInt32?
    var aPressed = false
    var accepted = false
    var rebooted = false
}
struct ControllerGate {
    private var boot: UInt32?, lastUptime: UInt32?
    private var seen = [UInt32]()
    private var aWasDown = false
    mutating func reset() { boot = nil; lastUptime = nil; seen.removeAll(); aWasDown = false }
    mutating func consume(_ f: ControllerFrame, enabled: Bool) -> ControllerDecision {
        var d = ControllerDecision()
        let first = boot != f.boot
        if first { d.rebooted = boot != nil; reset(); boot = f.boot }
        if let u = lastUptime, f.uptime &- u > 0x80000000 { return d }
        lastUptime = f.uptime; d.accepted = true
        d.aPressed = !first && enabled && f.aDown && !aWasDown
        aWasDown = f.aDown
        if f.event != 0 {
            d.ack = f.eventID
            if !seen.contains(f.eventID) {
                seen.append(f.eventID); if seen.count > 32 { seen.removeFirst() }
                if !first && enabled && f.age <= 12 { d.event = f.event }
            }
        }
        return d
    }
}
struct ControllerMotion {
    static func velocity(_ f: ControllerFrame) -> (Double, Double) {
        guard !f.blocked, f.flags & 1 != 0, f.flags & 16 == 0 else { return (0, 0) }
        func stick(_ v: Int8) -> Double {
            let a = abs(Int(v)); guard a > 10 else { return 0 }
            return (v < 0 ? -1.0 : 1.0) * 650 * pow(min(1, Double(a-10)/117), 1.7)
        }
        func gyro(_ v: Int8) -> Double {
            if f.version == 3 {
                let a=abs(Int(v));guard a>20 else { return 0 } // 0.1 degree units, 2 degree neutral zone.
                return (v<0 ? -1.0:1.0)*250*pow(min(1,Double(a-20)/107),1.3)
            }
            return abs(Int(v)) <= 1 ? 0 : Double(v) * 1.5
        }
        let fine = f.flags & 2 != 0 && f.flags & 32 == 0
        return (stick(f.x) + (fine ? gyro(f.gx) : 0), -stick(f.y) + (fine ? gyro(f.gy) : 0))
    }
}
