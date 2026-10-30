import Foundation
import SQLite3

struct SelectedChat: Equatable { let id: UUID; let title: String }
// Exact display-name matching only. Duplicate names (including non-desktop
// rows) are ambiguous. Open the existing database read-only; never migrate it.
enum ChatTitleCatalog {
    static func resolve(_ title: String, path: String = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/state_5.sqlite").path) -> SelectedChat? {
        guard !title.isEmpty,title.count<=512 else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_NOMUTEX,nil)==SQLITE_OK,let db=db else {
            if let db=db { sqlite3_close(db) };return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db,100)
        let sql="SELECT id,originator FROM threads WHERE CASE WHEN name IS NOT NULL AND name<>'' THEN name ELSE title END = ? LIMIT 2"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&statement,nil)==SQLITE_OK,let statement=statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement,1,title,-1,transient)==SQLITE_OK,
              sqlite3_step(statement)==SQLITE_ROW,
              let raw=sqlite3_column_text(statement,0),let id=UUID(uuidString:String(cString:raw)),
              let source=sqlite3_column_text(statement,1),String(cString:source)=="Codex Desktop",
              sqlite3_step(statement)==SQLITE_DONE else { return nil }
        return SelectedChat(id:id,title:title)
    }
}
