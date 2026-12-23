import Foundation
import ShrinkersCore
import Testing
@testable import ShrinkersPhotoKit

@Test func photoKitAdapterIsAvailable() {
    let adapter = PhotoKitLibraryAdapter()
    _ = adapter as any CachedLibraryLoader
    _ = adapter as any LibraryChangeTokens
}

@Test func serializedModificationDatesCountAsUnchanged() {
    let stored = Date(timeIntervalSince1970: 1_791_630_447.729065)
    let reloaded = stored.addingTimeInterval(-1.1920928955078125e-07)
    #expect(stored != reloaded)
    #expect(PhotoKitLibraryAdapter.sameModificationDate(stored, reloaded))
    #expect(!PhotoKitLibraryAdapter.sameModificationDate(stored, stored.addingTimeInterval(0.01)))
    #expect(!PhotoKitLibraryAdapter.sameModificationDate(nil, stored))
    #expect(!PhotoKitLibraryAdapter.sameModificationDate(stored, nil))
}

@Suite struct LibraryChangeGateTests {
    @Test func invalidOrMissingTokensAreTreatedAsChanged() {
        #expect(!LibraryChangeGate.isUnchanged(since: nil))
        #expect(!LibraryChangeGate.isUnchanged(since: ""))
        #expect(!LibraryChangeGate.isUnchanged(since: "not base64!"))
        #expect(!LibraryChangeGate.isUnchanged(since: Data("garbage".utf8).base64EncodedString()))
    }
}

@Suite struct PhotosScriptCodecTests {
    @Test func escapesQuotesBackslashesAndNewlines() {
        #expect(PhotosScriptCodec.escape("plain") == "plain")
        #expect(PhotosScriptCodec.escape("say \"hi\"") == "say \\\"hi\\\"")
        #expect(PhotosScriptCodec.escape("a\\b") == "a\\\\b")
        #expect(PhotosScriptCodec.escape("line1\r\nline2") == "line1\nline2")
    }

    @Test func stringLiteralJoinsLinesWithAsciiCharacter10() {
        #expect(PhotosScriptCodec.stringLiteral("hello") == "\"hello\"")
        #expect(PhotosScriptCodec.stringLiteral("") == "\"\"")
        let multi = PhotosScriptCodec.stringLiteral("one\ntwo")
        #expect(multi == "\"one\" & (ASCII character 10) & \"two\"")
    }

    @Test func keywordListLiteralQuotesEachKeyword() {
        #expect(PhotosScriptCodec.keywordListLiteral([]) == "{}")
        #expect(PhotosScriptCodec.keywordListLiteral(["a", "b \"c\""]) == "{\"a\", \"b \\\"c\\\"\"}")
    }

    @Test func readScriptCarriesIdentifierAndDelimiters() {
        let script = PhotosScriptCodec.readScript(identifier: "UUID/L0/001")
        #expect(script.contains("media item whose id is \"UUID/L0/001\""))
        #expect(script.contains("ASCII character 30"))
        #expect(script.contains("ASCII character 31"))
    }

    @Test func writeScriptSetsAllThreeFields() {
        let metadata = PhotosScriptMetadata(title: "Sunset", caption: "By the lake", keywords: ["sky", "lake"])
        let script = PhotosScriptCodec.writeScript(metadata: metadata, identifier: "ID-1")
        #expect(script.contains("set name of mi to \"Sunset\""))
        #expect(script.contains("set description of mi to \"By the lake\""))
        #expect(script.contains("set keywords of mi to {\"sky\", \"lake\"}"))
        #expect(script.contains("media item whose id is \"ID-1\""))
    }

    @Test func parsesReadOutput() {
        let raw = "Title\(PhotosScriptCodec.fieldSeparator)Caption text\(PhotosScriptCodec.fieldSeparator)one\(PhotosScriptCodec.keywordSeparator)two\n"
        let parsed = PhotosScriptCodec.parseReadOutput(raw)
        #expect(parsed.title == "Title")
        #expect(parsed.caption == "Caption text")
        #expect(parsed.keywords == ["one", "two"])
    }

    @Test func parsesEmptyFieldsAndKeywords() {
        let raw = "\(PhotosScriptCodec.fieldSeparator)\(PhotosScriptCodec.fieldSeparator)\n"
        let parsed = PhotosScriptCodec.parseReadOutput(raw)
        #expect(parsed == PhotosScriptMetadata())
        #expect(parsed.isEmpty)
        let noSeparators = PhotosScriptCodec.parseReadOutput("Only title\n")
        #expect(noSeparators.title == "Only title")
        #expect(noSeparators.caption == "")
        #expect(noSeparators.keywords.isEmpty)
        // AppleScript returns "missing value" for unset fields.
        let missing = PhotosScriptCodec.parseReadOutput(
            "missing value\(PhotosScriptCodec.fieldSeparator)missing value\(PhotosScriptCodec.fieldSeparator)missing value\n"
        )
        #expect(missing == PhotosScriptMetadata())
    }

    @Test func classifiesAppleScriptErrors() {
        #expect(PhotosAppleScriptBridge.classify("execution error: Not authorized to send Apple events to Photos. (-1743)") == .denied)
        #expect(PhotosAppleScriptBridge.classify("execution error: Photos got an error: Can't get media item 1 whose id is \"x\". (-1728)") == .itemNotFound)
        let other = PhotosAppleScriptBridge.classify("something else\nlast line")
        #expect(other == .failed("last line"))
    }
}
