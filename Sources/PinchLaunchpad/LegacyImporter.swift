import Foundation
import SQLite3

struct LegacyApp {
    let title: String
    let bundleID: String
}

enum LegacyItem {
    case app(LegacyApp)
    case folder(String, [LegacyApp])
}

/// 读取旧版启动台（Dock 维护的 SQLite 数据库）的页面、文件夹和顺序。只读，不改原文件。
enum LegacyImporter {
    static var databasePath: String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_DIR, &buffer, buffer.count) > 0 else { return nil }
        let path = String(cString: buffer) + "com.apple.dock.launchpad/db/db"
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    static func read(path: String? = nil) -> [[LegacyItem]]? {
        guard let path = path ?? databasePath else { return nil }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        var handle: OpaquePointer?
        guard sqlite3_open_v2("file:\(encoded)?immutable=1", &handle,
                              SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(db) }

        struct Row {
            let id: Int64
            let type: Int32
            let appTitle: String?
            let bundleID: String?
            let groupTitle: String?
        }

        func text(_ stmt: OpaquePointer, _ column: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, column) else { return nil }
            return String(cString: c)
        }

        func children(of parent: Int64) -> [Row] {
            let sql = """
            SELECT i.rowid, i.type, a.title, a.bundleid, g.title, i.uuid
            FROM items i
            LEFT JOIN apps a ON a.item_id = i.rowid
            LEFT JOIN groups g ON g.item_id = i.rowid
            WHERE i.parent_id = ?
            ORDER BY i.ordering
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, parent)
            var rows: [Row] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                // 暂存页（HOLDINGPAGE）不是用户可见的页面。
                if let uuid = text(stmt, 5), uuid.hasPrefix("HOLDINGPAGE") { continue }
                rows.append(Row(id: sqlite3_column_int64(stmt, 0), type: sqlite3_column_int(stmt, 1),
                                appTitle: text(stmt, 2), bundleID: text(stmt, 3), groupTitle: text(stmt, 4)))
            }
            return rows
        }

        var root: Int64 = 1
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT value FROM dbinfo WHERE key='launchpad_root'", -1, &stmt, nil) == SQLITE_OK,
           let stmt {
            if sqlite3_step(stmt) == SQLITE_ROW, let value = text(stmt, 0), let id = Int64(value) { root = id }
            sqlite3_finalize(stmt)
        }

        // 条目类型：2 文件夹，3 页，4 应用。
        var pages: [[LegacyItem]] = []
        for page in children(of: root) where page.type == 3 {
            var items: [LegacyItem] = []
            for item in children(of: page.id) {
                if item.type == 4, let id = item.bundleID {
                    items.append(.app(LegacyApp(title: item.appTitle ?? "", bundleID: id)))
                } else if item.type == 2 {
                    var apps: [LegacyApp] = []
                    for folderPage in children(of: item.id) where folderPage.type == 3 {
                        for app in children(of: folderPage.id) where app.type == 4 {
                            if let id = app.bundleID { apps.append(LegacyApp(title: app.appTitle ?? "", bundleID: id)) }
                        }
                    }
                    items.append(.folder(item.groupTitle ?? "", apps))
                }
            }
            if !items.isEmpty { pages.append(items) }
        }
        return pages.isEmpty ? nil : pages
    }
}
