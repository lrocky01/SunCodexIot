import Foundation

struct ControlWrite: Equatable {
    let opcode: UInt8
    let session: UInt32?
    var payload=Data()
    var data: Data {
        if !payload.isEmpty { return payload }
        var value=Data([opcode])
        if let id=session { for n in stride(from:0,to:32,by:8) { value.append(UInt8(truncatingIfNeeded:id>>n)) } }
        return value
    }
}

// CoreBluetooth callbacks identify a characteristic, not an individual write.
// Keep exactly one request in flight so delayed errors retain their session.
struct ControlWrites {
    private(set) var active: ControlWrite?
    private var pending = [ControlWrite]()
    mutating func reset() { active = nil; pending.removeAll() }
    mutating func offer(_ command: ControlWrite) {
        if command.opcode>=0x30 { pending.removeAll { $0.opcode==command.opcode } }
        if command.opcode == 1 || command.opcode == 0x12 {
            guard active == nil && pending.isEmpty else { return } // Never queue heartbeats.
        }
        if command.opcode == 0x11 { discard(session: command.session) }
        guard active != command, !pending.contains(command), pending.count < 8 else { return }
        if command.opcode == 0x10 || command.opcode == 0x11 || command.opcode == 0x20 { pending.insert(command, at: 0) }
        else { pending.append(command) }
    }
    mutating func discard(session: UInt32?) {
        pending.removeAll { $0.opcode < 0x20 && $0.session == session }
    }
    // A native dictation session owns the control channel. An active ATT write
    // cannot be cancelled independently; remove only unsent background work.
    mutating func discardBackground() -> [ControlWrite] {
        let removed = pending.filter { $0.opcode == 1 || $0.opcode >= 0x30 }
        pending.removeAll { $0.opcode == 1 || $0.opcode >= 0x30 }
        return removed
    }
    mutating func take() -> ControlWrite? {
        guard active == nil, !pending.isEmpty else { return nil }
        let next = pending.removeFirst(); active = next; return next
    }
    mutating func complete() -> ControlWrite? {
        let done = active; active = nil; return done
    }
}

// Measure renewal from actual submission, never from an attempted offer or a
// delayed write acknowledgement. The peripheral's three-second lease is fixed.
struct PTTLeaseClock {
    private var session: UInt32?
    private var sentAt: TimeInterval?
    mutating func begin(_ id: UInt32) { session = id; sentAt = nil }
    mutating func stop() { session = nil; sentAt = nil }
    mutating func submitted(_ command: ControlWrite, at now: TimeInterval) {
        guard let session = session, command.session == session,
              command.opcode == 0x10 || command.opcode == 0x12 else { return }
        sentAt = now
    }
    func renewalDue(at now: TimeInterval) -> Bool {
        guard session != nil, let sentAt = sentAt else { return false }
        return now - sentAt >= 0.8
    }
}

struct PTTFrame {
    let phase: UInt8
    let held: Bool
    let joyReady: Bool
    let joyFault: Bool
    let session: UInt32
    let sequence: UInt32
    let uptime: UInt32
    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count == 16, b[0] == 1, b[1] <= 4, b[2] <= 1, b[3] & 0xf8 == 0 else { return nil }
        func word(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[i+$1]) << (8*$1) } }
        phase = b[1]; held = b[2] == 1; joyReady = b[3] & 1 != 0; joyFault = b[3] & 4 != 0
        session = word(4); sequence = word(8); uptime = word(12)
    }
}

enum PTTAction: Equatable { case begin(UInt32), finish(UInt32), abort, none }
struct PTTGate {
    private(set) var idleSeen = false
    private(set) var current: UInt32?
    private var lastHandled: UInt32?
    private var lastSequence: UInt32?
    private var lastUptime: UInt32?
    mutating func reset() {
        idleSeen = false; current = nil; lastHandled = nil; lastSequence = nil; lastUptime = nil
    }
    mutating func consume(_ f: PTTFrame) -> PTTAction {
        // Reject old notifications; reset after a peripheral reboot. UInt32 millisecond wrap is valid.
        if let u = lastUptime, f.uptime &- u > 0x80000000 { reset(); return .abort }
        if let q = lastSequence, f.sequence &- q > 0x80000000 { return .none }
        lastUptime = f.uptime; lastSequence = f.sequence
        if !f.held && f.phase == 0 && f.joyReady { idleSeen = true }
        if let active = current {
            guard active == f.session else { current = nil; return .abort }
            if f.phase == 4 || f.joyFault { current = nil; return .abort }
            if !f.held && f.joyReady { current = nil; return .finish(active) }
            return .none
        }
        guard idleSeen, f.held, f.phase == 1, f.session != lastHandled else { return .none }
        lastHandled = f.session; current = f.session
        return .begin(f.session)
    }
}
