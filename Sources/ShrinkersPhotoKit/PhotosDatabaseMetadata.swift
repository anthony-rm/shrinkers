import Foundation
import SQLite3
import ShrinkersCore

/// Read-only shortcut for the three metadata fields PhotoKit cannot expose
/// (title, caption, keywords). They live in Photos.sqlite, so reading them
/// takes milliseconds instead of the ~1 s Photos automation round trip per
/// item. Anything unexpected (no database, missing schema, missing row) returns
/// nothing and the caller falls back to AppleScript.
enum PhotosDatabaseMetadataReader {
    private static let sqlPrefix = """
        SELECT z.ZUUID, COALESCE(a.ZTITLE, ''), COALESCE(d.ZLONGDESCRIPTION, ''),
               COALESCE(group_concat(k.ZTITLE, char(31)), '')
        FROM ZASSET z
        LEFT JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK
        LEFT JOIN ZASSETDESCRIPTION d ON d.ZASSETATTRIBUTES = a.Z_PK
        LEFT JOIN Z_1KEYWORDS j ON j.Z_1ASSETATTRIBUTES = a.Z_PK
        LEFT JOIN ZKEYWORD k ON k.Z_PK = j.Z_53KEYWORDS
        WHERE z.ZUUID IN (
        """

    private static let chunkSize = 400

    /// Metadata for the requested identifiers from the library database that
    /// best matches this Photos collection. Empty when nothing usable is found.
    static func scriptMetadata(forIdentifiers identifiers: [String]) -> [String: PhotosScriptMetadata] {
        let wanted = Set(identifiers.map(PhotosDatabaseFactsReader.bareUUID).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [:] }
        var best: (score: Int, metadata: [String: PhotosScriptMetadata])?
        for library in PhotosDatabaseFactsReader.candidateLibraries() {
            let databaseURL = library.appendingPathComponent("database/Photos.sqlite")
            guard FileManager.default.fileExists(atPath: databaseURL.path),
                  let metadata = readMetadata(fromDatabaseAt: databaseURL, wanted: wanted),
                  !metadata.isEmpty else { continue }
            if metadata.count > (best?.score ?? 0) {
                best = (metadata.count, metadata)
            }
            if metadata.count == wanted.count { break }
        }
        return best?.metadata ?? [:]
    }

    static func readMetadata(
        fromDatabaseAt databaseURL: URL,
        wanted: Set<String>
    ) -> [String: PhotosScriptMetadata]? {
        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let database = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 2_000)

        let sorted = wanted.sorted()
        var result: [String: PhotosScriptMetadata] = [:]
        var offset = 0
        while offset < sorted.count {
            let chunk = Array(sorted[offset..<min(offset + chunkSize, sorted.count)])
            offset += chunk.count
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = sqlPrefix + placeholders + ") GROUP BY z.Z_PK"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                  let query = statement else {
                return result.isEmpty ? nil : result
            }
            defer { sqlite3_finalize(query) }
            for (index, value) in chunk.enumerated() {
                sqlite3_bind_text(query, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            while true {
                let step = sqlite3_step(query)
                if step == SQLITE_ROW {
                    guard let uuidText = sqlite3_column_text(query, 0) else { continue }
                    let uuid = String(cString: uuidText).uppercased()
                    let title = columnText(query, 1)
                    let caption = columnText(query, 2)
                    let keywords = parseKeywords(columnText(query, 3))
                    result[uuid] = PhotosScriptMetadata(title: title, caption: caption, keywords: keywords)
                } else if step == SQLITE_DONE {
                    break
                } else {
                    return result.isEmpty ? nil : result
                }
            }
        }
        return result
    }

    private static func columnText(_ query: OpaquePointer, _ index: Int32) -> String {
        guard let text = sqlite3_column_text(query, index) else { return "" }
        let value = String(cString: text)
        return value == "missing value" ? "" : value
    }

    private static func parseKeywords(_ raw: String) -> [String] {
        raw.components(separatedBy: PhotosScriptCodec.keywordSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "missing value" }
    }
}
