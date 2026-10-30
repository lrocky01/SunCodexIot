import AppKit
import SQLite3

func testScreenTitle() {
    let dir=FileManager.default.temporaryDirectory.appendingPathComponent("stickc-title-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:dir) }
    let path=dir.appendingPathComponent("state.sqlite").path
    var db:OpaquePointer?;assert(sqlite3_open(path,&db)==SQLITE_OK)
    defer { sqlite3_close(db) }
    assert(sqlite3_exec(db,"CREATE TABLE threads(id TEXT, name TEXT, title TEXT, originator TEXT)",nil,nil,nil)==SQLITE_OK)
    let id="11111111-2222-4333-8444-555555555555"
    func insert(_ name:String,_ source:String="Codex Desktop") {
        var statement:OpaquePointer?
        assert(sqlite3_prepare_v2(db,"INSERT INTO threads VALUES(?,?,'private first message',?)",-1,&statement,nil)==SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        let transient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        sqlite3_bind_text(statement,1,id,-1,transient);sqlite3_bind_text(statement,2,name,-1,transient);sqlite3_bind_text(statement,3,source,-1,transient)
        assert(sqlite3_step(statement)==SQLITE_DONE)
    }
    insert("中文 ' name")
    assert(ChatTitleCatalog.resolve("中文 ' name",path:path)?.id==UUID(uuidString:id))
    assert(ChatTitleCatalog.resolve("missing",path:path)==nil)
    insert("中文 ' name","cli")
    assert(ChatTitleCatalog.resolve("中文 ' name",path:path)==nil,"duplicates must not nominate a local chat")
    insert("CLI only","cli")
    assert(ChatTitleCatalog.resolve("CLI only",path:path)==nil)
    let bits=ScreenTitle.bitmap("SunCodexIot 示例会话")
    assert(ScreenTitle.packetLimit(withResponse:512,withoutResponse:182,rejected:false)==182)
    assert(ScreenTitle.packetLimit(withResponse:512,withoutResponse:20,rejected:false)==20)
    assert(ScreenTitle.packetLimit(withResponse:512,withoutResponse:182,rejected:true)==20)
    assert(ScreenTitle.packetLimit(withResponse:120,withoutResponse:182,rejected:false)==120)
    assert(bits.count==476 && bits.contains { $0 != 0 })
    let packets=ScreenTitle.packets(id:UUID(uuidString:id)!,bitmap:bits,generation:123)
    assert(packets.count==36 && packets.allSatisfy { $0.count==20 })
    let joined=packets.dropFirst().dropLast().reduce(Data()) { $0+$1.dropFirst(6) }
    assert(joined.prefix(476)==bits)
    let output=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent()
    try! bits.write(to:output.appendingPathComponent("title-bitmap.bin"))
    try! packets.reduce(Data(),+).write(to:output.appendingPathComponent("title-packets.bin"))
    for requested in [0,20,21,23,64,182,512] {
        let limit=min(182,max(20,requested))
        let batch=ScreenTitle.packets(id:UUID(uuidString:id)!,bitmap:bits,generation:456,maxWriteBytes:requested)
        assert(batch.first!.count==20 && batch.last!.count==20)
        assert(batch.allSatisfy { $0.count<=limit })
        assert(batch.dropFirst().dropLast().reduce(Data()) { $0+$1.dropFirst(6) }.prefix(476)==bits)
        if limit==182 {
            assert(batch.count==5)
            var framed=Data()
            for part in batch { framed.append(UInt8(part.count));framed.append(UInt8(part.count>>8));framed.append(part) }
            try! framed.write(to:output.appendingPathComponent("title-large-packets.bin"))
        }
        if limit==20 { assert(batch.count==36) }
    }
    print("PASS: read-only exact display-name lookup, duplicate/non-desktop rejection, Unicode title bitmap and bounded BLE packets")
    print("PASS: negotiated 20..182-byte packets, five-packet large title, small-packet fallback and exact raster reconstruction")
}
