import Foundation
import SQLite3
import Testing
@testable import ShrinkersPhotoKit

@Suite struct PhotosDatabaseFactsTests {
    private func makeDatabase(_ statements: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-facts-\(UUID().uuidString).sqlite")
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
        "CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT, ZUNIFORMTYPEIDENTIFIER TEXT, ZADJUSTMENTSSTATE INTEGER DEFAULT 0);",
        "CREATE TABLE ZINTERNALRESOURCE (Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZDATALENGTH INTEGER, ZVERSION INTEGER, ZLOCALAVAILABILITY INTEGER, ZTRASHEDSTATE INTEGER, ZRESOURCETYPE INTEGER, ZDATASTORESUBTYPE INTEGER);",
    ]

    @Test func readsUneditedResourceFootprintsAndSkipsOtherRows() throws {
        let statements = schema + [
            "INSERT INTO ZASSET VALUES (1, 'AAA-1', 'public.jpeg', 0);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (1, 1, 1000, 0, 1, 0, 0, 1);",   // primary photo
            "INSERT INTO ZINTERNALRESOURCE VALUES (2, 1, 50000, 0, 1, 0, 0, 4);",  // derivative: ignore
            "INSERT INTO ZINTERNALRESOURCE VALUES (3, 1, 500, 3, 1, 0, 0, 0);",    // preview: ignore
            "INSERT INTO ZASSET VALUES (2, 'BBB-2', 'public.heic', 0);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (4, 2, 2000, 0, 1, 0, 0, 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (5, 2, 3000, 0, 1, 0, 3, 18);",  // Live Photo motion
            "INSERT INTO ZINTERNALRESOURCE VALUES (6, 2, 9999, 1, 1, 0, 3, 18);",  // wrong version: ignore
            "INSERT INTO ZASSET VALUES (3, 'CCC-3', 'public.jpeg', 0);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (7, 3, 4000, 0, 1, 0, 0, 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (8, 3, 367, 0, 1, 0, 5, 9);",    // sidecar
            "INSERT INTO ZASSET VALUES (4, 'DDD-4', 'com.apple.quicktime-movie', 0);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (9, 4, 5000, 0, 1, 0, 1, 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (10, 4, 699, 0, 1, 0, 5, 22);",   // video sidecar
            "INSERT INTO ZASSET VALUES (5, 'EEE-5', 'public.jpeg', 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (11, 5, 1000, 0, 1, 0, 0, 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (12, 5, 800, 2, 1, 0, 0, 2);",   // edited: omitted
            "INSERT INTO ZASSET VALUES (6, 'FFF-6', 'public.jpeg', 0);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (13, 6, 700, 0, 1, 0, 0, 1);",
            "INSERT INTO ZINTERNALRESOURCE VALUES (14, 6, 9000, 0, 1, 1, 0, 1);",  // trashed: ignore
            "INSERT INTO ZINTERNALRESOURCE VALUES (15, 7, 123, 0, 0, 0, 0, 1);",   // remote-only row for missing wanted
        ]
        let url = try makeDatabase(statements)
        defer { try? FileManager.default.removeItem(at: url) }

        let wanted: Set<String> = ["AAA-1", "BBB-2", "CCC-3", "DDD-4", "EEE-5", "FFF-6", "MISSING"]
        let facts = try #require(PhotosDatabaseFactsReader.readFacts(fromDatabaseAt: url, wanted: wanted))
        #expect(facts["AAA-1"] == PhotoDatabaseFacts(byteSize: 1000, uniformTypeIdentifier: "public.jpeg"))
        #expect(facts["BBB-2"] == PhotoDatabaseFacts(byteSize: 5000, uniformTypeIdentifier: "public.heic"))
        #expect(facts["CCC-3"]?.byteSize == 4367)
        #expect(facts["DDD-4"]?.byteSize == 5699)
        #expect(facts["FFF-6"]?.byteSize == 700)
        #expect(facts["EEE-5"] == nil)
        #expect(facts["MISSING"] == nil)
    }

    @Test func unreadableSchemaFallsBackToNil() throws {
        let url = try makeDatabase(["CREATE TABLE SOMETHING_ELSE (Z_PK INTEGER PRIMARY KEY);"])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PhotosDatabaseFactsReader.readFacts(fromDatabaseAt: url, wanted: ["AAA-1"]) == nil)
        #expect(PhotosDatabaseFactsReader.readFacts(
            fromDatabaseAt: url.appendingPathComponent("missing.sqlite"), wanted: ["AAA-1"]
        ) == nil)
    }

    @Test func bareUUIDStripsLibrarySuffixAndNormalizesCase() {
        #expect(PhotosDatabaseFactsReader.bareUUID("aaa-1/L0/001") == "AAA-1")
        #expect(PhotosDatabaseFactsReader.bareUUID("AAA-1") == "AAA-1")
        #expect(PhotosDatabaseFactsReader.bareUUID("") == "")
    }
}
