import Darwin
import Foundation
import SQLite3

enum LegacyLaunchpadLayout {
    struct Entry {
        let id: Int64
        let parent: Int64
        let title: String?
        let bundleID: String?
    }

    enum ImportError: LocalizedError {
        case missingDatabase, unsupportedSchema, noMatchingApps
        var errorDescription: String? {
            switch self {
            case .missingDatabase: "未找到旧版启动台数据库 db。"
            case .unsupportedSchema: "文件不包含可识别的旧版启动台布局。"
            case .noMatchingApps: "旧布局中的应用在当前系统中均未找到。"
            }
        }
    }

    static var defaultDatabaseDirectory: URL? {
        let key = Int32(_CS_DARWIN_USER_DIR)
        let length = confstr(key, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(key, &buffer, length) > 0 else { return nil }
        let directory = URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
            .appendingPathComponent("com.apple.dock.launchpad/db", isDirectory: true)
        let file = directory.appendingPathComponent("db")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return directory
    }

    static func read(from location: URL) throws -> [Entry] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory)
        else { throw ImportError.missingDatabase }
        let file = isDirectory.boolValue ? location.appendingPathComponent("db") : location
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw ImportError.missingDatabase
        }

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
            SELECT i.rowid, i.parent_id, g.title, a.bundleid
            FROM items i
            LEFT JOIN groups g ON g.item_id = i.rowid
            LEFT JOIN apps a ON a.item_id = i.rowid
            ORDER BY i.parent_id, i.ordering, i.rowid
            LIMIT 10000
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ImportError.unsupportedSchema
        }
        var rows: [Entry] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append(Entry(id: sqlite3_column_int64(statement, 0),
                                  parent: sqlite3_column_int64(statement, 1),
                                  title: sqlite3_column_text(statement, 2).map { String(cString: $0) },
                                  bundleID: sqlite3_column_text(statement, 3).map { String(cString: $0) }))
            default: throw ImportError.unsupportedSchema
            }
        }
    }
}
