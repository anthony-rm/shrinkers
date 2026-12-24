import Foundation
import Testing
@testable import ShrinkersCore

private func videoStats(bytes: Int64, duration: TimeInterval = 60, width: Int = 3840, height: Int = 2160, audio: Bool = true) -> MediaFacts {
    MediaFacts(duration: duration, pixelWidth: width, pixelHeight: height, byteSize: bytes, hasAudio: audio)
}

@Suite struct VerificationRulesTests {
    @Test func goodVideoCopyPasses() {
        let original = videoStats(bytes: 200_000_000)
        let copy = videoStats(bytes: 40_000_000)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: copy).isEmpty)
    }

    @Test func copyMustBeStrictlySmaller() {
        let original = videoStats(bytes: 200_000_000)
        let equal = videoStats(bytes: 200_000_000)
        let bigger = videoStats(bytes: 200_000_001)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: equal)
            == [.notSmaller(originalBytes: 200_000_000, copyBytes: 200_000_000)])
        #expect(VerificationRules.failures(kind: .video, original: original, copy: bigger)
            == [.notSmaller(originalBytes: 200_000_000, copyBytes: 200_000_001)])
    }

    @Test func emptyCopyFails() {
        let original = videoStats(bytes: 200_000_000)
        let empty = videoStats(bytes: 0)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: empty) == [.emptyCopy])
    }

    @Test func durationToleranceIsQuarterSecond() {
        let original = videoStats(bytes: 200_000_000, duration: 60)
        let atTolerance = videoStats(bytes: 40_000_000, duration: 60.25)
        let beyond = videoStats(bytes: 40_000_000, duration: 60.26)
        let shorter = videoStats(bytes: 40_000_000, duration: 59.5)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: atTolerance).isEmpty)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: beyond)
            == [.durationMismatch(original: 60, copy: 60.26)])
        #expect(VerificationRules.failures(kind: .video, original: original, copy: shorter)
            == [.durationMismatch(original: 60, copy: 59.5)])
    }

    @Test func dimensionsMustMatch() {
        let original = videoStats(bytes: 200_000_000)
        let copy = videoStats(bytes: 40_000_000, width: 1920, height: 1080)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: copy)
            == [.dimensionMismatch(originalWidth: 3840, originalHeight: 2160, copyWidth: 1920, copyHeight: 1080)])
    }

    @Test func audioMustSurviveWhenOriginalHadIt() {
        let original = videoStats(bytes: 200_000_000, audio: true)
        let copy = videoStats(bytes: 40_000_000, audio: false)
        #expect(VerificationRules.failures(kind: .video, original: original, copy: copy) == [.audioMissing])

        let silentOriginal = videoStats(bytes: 200_000_000, audio: false)
        #expect(VerificationRules.failures(kind: .video, original: silentOriginal, copy: copy).isEmpty)
    }

    @Test func photoIgnoresDurationAndAudio() {
        let original = MediaFacts(pixelWidth: 4032, pixelHeight: 3024, byteSize: 12_000_000)
        let copy = MediaFacts(duration: 99, pixelWidth: 4032, pixelHeight: 3024, byteSize: 2_000_000, hasAudio: false)
        #expect(VerificationRules.failures(kind: .photo, original: original, copy: copy).isEmpty)
    }

    @Test func photoDimensionsMustMatch() {
        let original = MediaFacts(pixelWidth: 4032, pixelHeight: 3024, byteSize: 12_000_000)
        let copy = MediaFacts(pixelWidth: 2016, pixelHeight: 1512, byteSize: 2_000_000)
        #expect(VerificationRules.failures(kind: .photo, original: original, copy: copy)
            == [.dimensionMismatch(originalWidth: 4032, originalHeight: 3024, copyWidth: 2016, copyHeight: 1512)])
    }

    @Test func multipleFailuresAreAllReported() {
        let original = videoStats(bytes: 200_000_000, audio: true)
        let copy = MediaFacts(duration: 30, pixelWidth: 1920, pixelHeight: 1080, byteSize: 300_000_000, hasAudio: false)
        let failures = VerificationRules.failures(kind: .video, original: original, copy: copy)
        #expect(failures.count == 4)
        #expect(failures.contains(.notSmaller(originalBytes: 200_000_000, copyBytes: 300_000_000)))
        #expect(failures.contains(.dimensionMismatch(originalWidth: 3840, originalHeight: 2160, copyWidth: 1920, copyHeight: 1080)))
        #expect(failures.contains(.durationMismatch(original: 60, copy: 30)))
        #expect(failures.contains(.audioMissing))
    }

    @Test func readableReasonsAreNeverEmpty() {
        let failures: [VerificationFailure] = [
            .copyMissing,
            .emptyCopy,
            .notSmaller(originalBytes: 2, copyBytes: 2),
            .durationMismatch(original: 1, copy: 2),
            .dimensionMismatch(originalWidth: 1, originalHeight: 1, copyWidth: 2, copyHeight: 2),
            .audioMissing,
            .unreadable("bad file"),
        ]
        for failure in failures {
            #expect(!failure.readableReason.isEmpty)
        }
    }
}

@Suite struct EncodingTargetsTests {
    @Test func videoBitrateMatchesEstimatorFamily() {
        let bitrate = EncodingTargets.videoBitrate(preset: .balanced, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 30)
        // 3840 × 2160 × 30 fps × 0.028 bits per pixel per frame
        #expect(bitrate == 6_967_296)
    }

    @Test func bitrateScalesWithFrameRateAndPreset() {
        let thirty = EncodingTargets.videoBitrate(preset: .balanced, pixelWidth: 1920, pixelHeight: 1080, framesPerSecond: 30)
        let sixty = EncodingTargets.videoBitrate(preset: .balanced, pixelWidth: 1920, pixelHeight: 1080, framesPerSecond: 60)
        #expect(sixty == thirty * 2)
        let keep = EncodingTargets.videoBitrate(preset: .keep4K, pixelWidth: 1920, pixelHeight: 1080, framesPerSecond: 30)
        let max = EncodingTargets.videoBitrate(preset: .max, pixelWidth: 1920, pixelHeight: 1080, framesPerSecond: 30)
        #expect(keep > thirty)
        #expect(thirty > max)
    }

    @Test func bitrateIsClamped() {
        let tiny = EncodingTargets.videoBitrate(preset: .max, pixelWidth: 64, pixelHeight: 64, framesPerSecond: 24)
        #expect(tiny == EncodingTargets.minimumVideoBitrate)
        let huge = EncodingTargets.videoBitrate(preset: .keep4K, pixelWidth: 16384, pixelHeight: 16384, framesPerSecond: 120)
        #expect(huge == EncodingTargets.maximumVideoBitrate)
        let unknownFPS = EncodingTargets.videoBitrate(preset: .balanced, pixelWidth: 3840, pixelHeight: 2160, framesPerSecond: 0)
        #expect(unknownFPS == 6_967_296)
    }

    @Test func photoQualitiesOrderWithPresets() {
        #expect(EncodingTargets.photoQuality(preset: .keep4K) > EncodingTargets.photoQuality(preset: .balanced))
        #expect(EncodingTargets.photoQuality(preset: .balanced) > EncodingTargets.photoQuality(preset: .max))
        for preset in Preset.allCases {
            #expect((0...1).contains(EncodingTargets.photoQuality(preset: preset)))
        }
    }

    @Test func photoOutputFormatMapping() {
        #expect(PhotoOutputFormat.heic.outputTypeIdentifier(forOriginal: "public.jpeg") == "public.heic")
        #expect(PhotoOutputFormat.jpeg.outputTypeIdentifier(forOriginal: "public.heic") == "public.jpeg")
        #expect(PhotoOutputFormat.matchOriginal.outputTypeIdentifier(forOriginal: "public.heic") == "public.heic")
        #expect(PhotoOutputFormat.matchOriginal.outputTypeIdentifier(forOriginal: "public.heif") == "public.heic")
        #expect(PhotoOutputFormat.matchOriginal.outputTypeIdentifier(forOriginal: "public.jpeg") == "public.jpeg")
        #expect(PhotoOutputFormat.matchOriginal.outputTypeIdentifier(forOriginal: "public.png") == "public.jpeg")
        #expect(PhotoOutputFormat.matchOriginal.outputTypeIdentifier(forOriginal: nil) == "public.jpeg")
        #expect(PhotoOutputFormat.heic.fileExtension(forOriginal: nil) == "heic")
        #expect(PhotoOutputFormat.jpeg.fileExtension(forOriginal: nil) == "jpg")
    }
}

@Suite struct MetadataVerificationTests {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func base() -> ItemMetadata {
        ItemMetadata(
            creationDate: date,
            location: PhotoLocation(latitude: 46.2, longitude: 6.14),
            isFavorite: true,
            isHidden: false,
            hasAdjustments: false,
            modificationDate: date,
            albums: [AlbumMembership(id: "album-1", title: "Trip")],
            title: "Sunset",
            caption: "By the lake",
            keywords: ["sky", "lake"]
        )
    }

    @Test func identicalMetadataPasses() {
        #expect(MetadataVerification.failures(expected: base(), actual: base()).isEmpty)
    }

    @Test func keywordOrderDoesNotMatter() {
        var actual = base()
        actual.keywords = ["lake", "sky"]
        #expect(MetadataVerification.failures(expected: base(), actual: actual).isEmpty)
    }

    @Test func dateAndLocationTolerances() {
        var actual = base()
        actual.creationDate = date.addingTimeInterval(0.5)
        #expect(MetadataVerification.failures(expected: base(), actual: actual).isEmpty)
        actual.creationDate = date.addingTimeInterval(2)
        #expect(MetadataVerification.failures(expected: base(), actual: actual) == [.creationDateMismatch])

        actual = base()
        actual.location = PhotoLocation(latitude: 46.200_000_5, longitude: 6.14)
        #expect(MetadataVerification.failures(expected: base(), actual: actual).isEmpty)
        actual.location = PhotoLocation(latitude: 46.3, longitude: 6.14)
        #expect(MetadataVerification.failures(expected: base(), actual: actual) == [.locationMismatch])
    }

    @Test func nilDatesAndLocationsMatchOnlyNil() {
        var expected = base()
        expected.creationDate = nil
        expected.location = nil
        var actual = base()
        actual.creationDate = nil
        actual.location = nil
        #expect(MetadataVerification.failures(expected: expected, actual: actual).isEmpty)

        actual.creationDate = date
        actual.location = PhotoLocation(latitude: 46.2, longitude: 6.14)
        let issues = MetadataVerification.failures(expected: expected, actual: actual)
        #expect(issues == [.creationDateMismatch, .locationMismatch])
    }

    @Test func flagsAndAlbumsAreChecked() {
        var actual = base()
        actual.isFavorite = false
        actual.isHidden = true
        actual.albums = []
        let issues = MetadataVerification.failures(expected: base(), actual: actual)
        #expect(issues.contains(.favoriteMismatch))
        #expect(issues.contains(.hiddenMismatch))
        #expect(issues.contains(.albumMissing("Trip")))
    }

    @Test func extraAlbumsOnTheCopyAreFine() {
        var actual = base()
        actual.albums.append(AlbumMembership(id: "album-2", title: "Favorites"))
        #expect(MetadataVerification.failures(expected: base(), actual: actual).isEmpty)
    }

    @Test func scriptedFieldsMustMatch() {
        var actual = base()
        actual.title = "Other"
        actual.caption = "Changed"
        actual.keywords = ["sky"]
        let issues = MetadataVerification.failures(expected: base(), actual: actual)
        #expect(issues == [.titleMismatch, .captionMismatch, .keywordsMismatch])
    }

    @Test func missingAlbumReasonNamesTheAlbum() {
        var actual = base()
        actual.albums = []
        let issue = MetadataVerification.failures(expected: base(), actual: actual).first
        #expect(issue == .albumMissing("Trip"))
        #expect(issue?.readableReason.contains("Trip") == true)
    }

    @Test func liveStateMatchesCapturedMetadata() {
        let metadata = base()
        let matching = LiveOriginalState(
            exists: true,
            modificationDate: metadata.modificationDate,
            isFavorite: metadata.isFavorite,
            hasAdjustments: metadata.hasAdjustments,
            isHidden: metadata.isHidden
        )
        #expect(matching.matches(metadata))

        var missing = matching
        missing.exists = false
        #expect(!missing.matches(metadata))

        var unstarred = matching
        unstarred.isFavorite = false
        #expect(!unstarred.matches(metadata))

        var edited = matching
        edited.hasAdjustments = true
        #expect(!edited.matches(metadata))

        var modified = matching
        modified.modificationDate = date.addingTimeInterval(5)
        #expect(!modified.matches(metadata))
    }

    @Test func liveStateWithoutExpectedModificationDateIgnoresIt() {
        var metadata = base()
        metadata.modificationDate = nil
        let state = LiveOriginalState(
            exists: true,
            modificationDate: date.addingTimeInterval(50),
            isFavorite: true,
            hasAdjustments: false,
            isHidden: false
        )
        #expect(state.matches(metadata))
    }
}

@Suite struct HistoryLogTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-history-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("History.json")
    }

    private func replaced(source: Int64, result: Int64, id: String = "a") -> HistoryEntry {
        HistoryEntry(
            completedAt: Date(timeIntervalSince1970: 1_700_000_000),
            assetIdentifier: id,
            kind: "video",
            preset: "balanced",
            sourceBytes: source,
            resultBytes: result,
            outcome: .replaced,
            copyIdentifier: "copy-\(id)",
            pixelWidth: 3840,
            pixelHeight: 2160,
            duration: 60,
            creationDate: Date(timeIntervalSince1970: 1_690_000_000)
        )
    }

    private func kept(source: Int64, reason: String, id: String = "b") -> HistoryEntry {
        HistoryEntry(
            assetIdentifier: id,
            kind: "photo",
            preset: "balanced",
            sourceBytes: source,
            resultBytes: source,
            outcome: .kept,
            reason: reason
        )
    }

    @Test func missingFileReadsAsEmpty() throws {
        let log = HistoryLog(fileURL: tempURL())
        #expect(try log.entries().isEmpty)
    }

    @Test func appendKeepsEarlierEntriesAndRoundTripsFields() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let log = HistoryLog(fileURL: url)
        let first = replaced(source: 200_000_000, result: 30_000_000, id: "one")
        try log.append(first)
        try log.append(kept(source: 12_000_000, reason: "Verification failed.", id: "two"))

        let entries = try log.entries()
        #expect(entries.count == 2)
        #expect(entries[0].assetIdentifier == "one")
        #expect(entries[0].outcome == .replaced)
        #expect(entries[0].sourceBytes == 200_000_000)
        #expect(entries[0].resultBytes == 30_000_000)
        #expect(entries[0].savedBytes == 170_000_000)
        #expect(entries[0].copyIdentifier == "copy-one")
        #expect(abs(entries[0].completedAt.timeIntervalSince(first.completedAt)) < 0.01)
        #expect(entries[1].assetIdentifier == "two")
        #expect(entries[1].outcome == .kept)
        #expect(entries[1].reason == "Verification failed.")
        #expect(entries[1].savedBytes == 0)
    }

    @Test func corruptFileThrowsInsteadOfOverwriting() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let log = HistoryLog(fileURL: url)
        #expect(throws: (any Error).self) { try log.entries() }
        #expect(throws: (any Error).self) { try log.append(replaced(source: 10, result: 5)) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "not json")
    }

    @Test func totalsCountReplacedAndKeptSeparately() {
        let entries = [
            replaced(source: 200_000_000, result: 30_000_000, id: "a"),
            replaced(source: 100_000_000, result: 20_000_000, id: "b"),
            kept(source: 50_000_000, reason: "kept", id: "c"),
        ]
        let totals = HistoryTotals.compute(entries)
        #expect(totals.replacedCount == 2)
        #expect(totals.keptCount == 1)
        #expect(totals.savedBytes == 250_000_000)
        #expect(totals.compressedSourceBytes == 300_000_000)
        #expect(totals.compressedResultBytes == 50_000_000)
    }
}

@Suite struct ReviewSessionTests {
    @Test func fingerprintIsStableAndOrderIndependent() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = AssetSnapshot(localIdentifier: "a", creationDate: date, byteSize: 10, modificationDate: date)
        let b = AssetSnapshot(localIdentifier: "b", creationDate: date, byteSize: 20, modificationDate: date)
        #expect(ReviewFingerprint.make(for: [a, b]) == ReviewFingerprint.make(for: [b, a]))
    }

    @Test func fingerprintChangesWhenLibraryChanges() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = AssetSnapshot(localIdentifier: "a", creationDate: date, byteSize: 10, modificationDate: date)
        var changedSize = a
        changedSize.byteSize = 11
        var changedModification = a
        changedModification.modificationDate = date.addingTimeInterval(1)
        let extra = AssetSnapshot(localIdentifier: "b", creationDate: date, byteSize: 10, modificationDate: date)
        let base = ReviewFingerprint.make(for: [a])
        #expect(base != ReviewFingerprint.make(for: [changedSize]))
        #expect(base != ReviewFingerprint.make(for: [changedModification]))
        #expect(base != ReviewFingerprint.make(for: [a, extra]))
    }

    @Test func sessionStoreRoundTripsAndClears() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ReviewSessionStore(fileURL: dir.appendingPathComponent("ReviewSession.json"))
        #expect(store.load() == nil)

        let session = ReviewSession(
            fingerprint: "abc",
            keptIdentifiers: ["a", "b"],
            savedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        store.save(session)
        let loaded = store.load()
        #expect(loaded?.fingerprint == "abc")
        #expect(loaded?.keptIdentifiers == ["a", "b"])

        store.clear()
        #expect(store.load() == nil)
    }

    @Test func legacySessionWithoutKeepsDecodesEmpty() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-session-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("ReviewSession.json")
        let legacy = Data(#"{"fingerprint":"abc","decisions":{"a":"compress","b":"keep"},"savedAt":1700000000}"#.utf8)
        try legacy.write(to: url)
        let store = ReviewSessionStore(fileURL: url)
        let loaded = store.load()
        #expect(loaded?.fingerprint == "abc")
        #expect(loaded?.keptIdentifiers == [])
    }
}
