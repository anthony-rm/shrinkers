import Foundation
import SQLite3
import ShrinkersCore
import Testing
@testable import ShrinkersPhotoKit

@Suite struct PhotosDatabaseMetadataTests {
    private func makeDatabase(_ statements: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-metadata-\(UUID().uuidString).sqlite")
        var handle: OpaquePointer?
        try #require(sqlite3_open(url.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        for sql in statements {
            var error: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(handle, sql, nil, nil, &error)
            if result != SQLITE_OK {
                let message = error.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(error)
                throw NSError(domain: "test", code: Int(result), userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        return url
    }

    private let schema = [
        "CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT);",
        "CREATE TABLE ZADDITIONALASSETATTRIBUTES (Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZTITLE TEXT);",
        "CREATE TABLE ZASSETDESCRIPTION (Z_PK INTEGER PRIMARY KEY, ZASSETATTRIBUTES INTEGER, ZLONGDESCRIPTION TEXT);",
        "CREATE TABLE Z_1KEYWORDS (Z_1ASSETATTRIBUTES INTEGER, Z_53KEYWORDS INTEGER);",
        "CREATE TABLE ZKEYWORD (Z_PK INTEGER PRIMARY KEY, ZTITLE TEXT);",
    ]

    @Test func readsTitleCaptionAndKeywords() throws {
        let statements = schema + [
            "INSERT INTO ZASSET VALUES (1, 'AAA-1');",
            "INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES (10, 1, 'Sunset');",
            "INSERT INTO ZASSETDESCRIPTION VALUES (20, 10, 'By the lake');",
            "INSERT INTO ZKEYWORD VALUES (30, 'sky');",
            "INSERT INTO ZKEYWORD VALUES (31, 'lake');",
            "INSERT INTO Z_1KEYWORDS VALUES (10, 30);",
            "INSERT INTO Z_1KEYWORDS VALUES (10, 31);",
            "INSERT INTO ZASSET VALUES (2, 'BBB-2');",
            "INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES (11, 2, NULL);",
            "INSERT INTO ZASSET VALUES (3, 'CCC-3');",
        ]
        let url = try makeDatabase(statements)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try #require(PhotosDatabaseMetadataReader.readMetadata(
            fromDatabaseAt: url, wanted: ["AAA-1", "BBB-2", "CCC-3", "MISSING"]
        ))
        #expect(result["AAA-1"]?.title == "Sunset")
        #expect(result["AAA-1"]?.caption == "By the lake")
        #expect(Set(result["AAA-1"]?.keywords ?? []) == ["sky", "lake"])
        #expect(result["BBB-2"] == PhotosScriptMetadata())
        #expect(result["CCC-3"] == PhotosScriptMetadata())
        #expect(result["MISSING"] == nil)
    }

    @Test func missingSchemaReturnsNil() throws {
        let url = try makeDatabase(["CREATE TABLE SOMETHING_ELSE (Z_PK INTEGER PRIMARY KEY);"])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PhotosDatabaseMetadataReader.readMetadata(fromDatabaseAt: url, wanted: ["AAA-1"]) == nil)
        #expect(PhotosDatabaseMetadataReader.readMetadata(
            fromDatabaseAt: url.appendingPathComponent("missing.sqlite"), wanted: ["AAA-1"]
        ) == nil)
    }
}
