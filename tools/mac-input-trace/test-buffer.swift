import Foundation

@main
struct BufferTests {
    static func main() {
        var rows = TraceBuffer<Int>(capacity:3)
        assert(rows.ordered().isEmpty)
        rows.append(1);rows.append(2)
        assert(rows.ordered() == [1,2] && rows.overwritten == 0)
        rows.append(3);rows.append(4);rows.append(5)
        assert(rows.ordered() == [3,4,5] && rows.overwritten == 2)
        for value in 6...100000 { rows.append(value) }
        assert(rows.count == 3 && rows.overwritten == 99997)
        assert(rows.ordered() == [99998,99999,100000])
        print("PASS: long idle capture keeps fixed capacity and latest chronological records")
    }
}
