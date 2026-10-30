// A fixed-size ring keeps a delayed human reply from making tracing unbounded.
// All access belongs to the observer's serial queue.
struct TraceBuffer<Element> {
    private var storage: [Element?]
    private var next = 0
    private(set) var count = 0
    private(set) var overwritten = 0
    init(capacity: Int) {
        precondition(capacity > 0)
        storage = Array(repeating:nil,count:capacity)
    }
    mutating func append(_ item: Element) {
        storage[next] = item
        next = (next+1) % storage.count
        if count < storage.count { count += 1 } else { overwritten += 1 }
    }
    func ordered() -> [Element] {
        let start = count == storage.count ? next : 0
        return (0..<count).map { storage[(start+$0) % storage.count]! }
    }
}
