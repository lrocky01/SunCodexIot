import Foundation

// This is supporting evidence, never a replacement for a valid IPC projection.
struct LifecycleProjection {
    private(set) var turn: UUID?
    private(set) var state: CodexRunState = .unknown
    private(set) var eventAt = Date.distantPast
    // Only a tail containing no lifecycle evidence may borrow a baseline.
    // A partial record, an error or an explicit invalidation must stay unknown.
    private(set) var missingBaseline = true
    private var ended = [UUID]()
    private let fractional = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()
    init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
    mutating func invalidate() { state = .unknown; missingBaseline = false }
    mutating func consume(_ row: [String: Any]) {
        guard row["type"] as? String == "event_msg", let payload = row["payload"] as? [String: Any],
              let kind = payload["type"] as? String,
              ["task_started", "task_complete", "turn_aborted", "task_failed", "error", "shutdown_complete"].contains(kind) else { return }
        missingBaseline = false
        guard let timestamp = row["timestamp"] as? String,
              let at = fractional.date(from: timestamp) ?? plain.date(from: timestamp) else { invalidate(); return }
        guard at >= eventAt else { return }
        if kind == "shutdown_complete" { eventAt = at; invalidate(); return }
        let id = (payload["turn_id"] as? String).flatMap(UUID.init(uuidString:))
        if kind == "error" {
            if id == nil || turn == nil || id == turn { eventAt = at; invalidate() }
            return // A bare error may be retried; it is not proof of completion.
        }
        guard let id = id else { eventAt = at; invalidate(); return }
        if kind == "task_started" {
            guard !ended.contains(id), id != turn else { return }
            turn = id; state = .running; eventAt = at; return
        }
        guard turn == nil || turn == id else { return } // Late end of an older turn.
        guard !ended.contains(id) else { return }
        turn = id; eventAt = at
        state = kind == "task_failed" || (kind == "task_complete" && payload["error"] != nil && !(payload["error"] is NSNull)) ? .error : .idle
        ended.append(id)
        if ended.count > 64 { ended.removeFirst(ended.count - 64) }
    }
}

struct BackendWitness: Equatable {
    let generation: String
    let startedAt: Date
}

struct LifecycleSafety {
    private var generation: String?
    private(set) var notBefore = Date.distantPast
    private var available = false
    // A silent long operation may temporarily be unknown. File inactivity must
    // not keep an unconfirmed running state alive indefinitely.
    static let activeFreshness: TimeInterval = 60
    mutating func observe(_ witness: BackendWitness?, now: Date) {
        guard let witness = witness else {
            available = false; notBefore = max(notBefore, now); return
        }
        if let previous = generation, previous != witness.generation { notBefore = max(notBefore, now) }
        generation = witness.generation
        notBefore = max(notBefore, witness.startedAt); available = true
    }
    func resolve(_ projection: LifecycleProjection, modifiedAt: Date, now: Date, ownerFresh: Bool) -> CodexRunState {
        guard available, ownerFresh, projection.eventAt >= notBefore,
              projection.eventAt <= now.addingTimeInterval(2), modifiedAt <= now.addingTimeInterval(2) else { return .unknown }
        if projection.state == .running && now.timeIntervalSince(modifiedAt) > Self.activeFreshness { return .unknown }
        return projection.state
    }
}

struct IPCResyncGate {
    private var requested = false
    mutating func reset() { requested = false }
    mutating func needsRetry(hadBaseline: Bool) -> Bool {
        // Initial following already requested a snapshot. Repeated patches
        // without one must not repeatedly serialize the same 514 MB snapshot.
        guard hadBaseline, !requested else { return false }
        requested = true; return true
    }
}
