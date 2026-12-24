import Foundation
import Testing
@testable import ShrinkersCore

private struct GrantedAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class FixedLoader: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(_ assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
}

@MainActor
@Suite struct CapabilitiesTests {
    private let photo = AssetSnapshot(
        localIdentifier: "p1",
        creationDate: Date(timeIntervalSince1970: 1_700_000_000),
        pixelWidth: 4032, pixelHeight: 3024,
        byteSize: 80_000_000,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
        uniformTypeIdentifier: "public.heic"
    )

    private let withoutReplacement = MachineCapabilities(
        photosReplacementAvailable: false,
        nativePhotoMetadataAvailable: false
    )

    private func makeHarness(
        capabilities: MachineCapabilities
    ) -> (flow: ShrinkersFlow, spy: ReplacementSpy, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-capabilities-\(UUID().uuidString)", isDirectory: true)
        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(
            history: history,
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true)
        )
        let flow = ShrinkersFlow(
            access: GrantedAccess(),
            loader: FixedLoader([photo]),
            services: services,
            capabilities: capabilities
        )
        return (flow, spy, root)
    }

    @Test func runtimeCapabilitiesFollowTheOSVersion() {
        let current = MachineCapabilities.current
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(current.photosReplacementAvailable == (major >= 27))
        #expect(current.nativePhotoMetadataAvailable == (major >= 27))
        #expect(MachineCapabilities.unrestricted.photosReplacementAvailable)
    }

    @Test func photosSourceWarnsAndRefusesToStartWhenReplacementIsUnavailable() async {
        let harness = makeHarness(capabilities: withoutReplacement)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        #expect(harness.flow.photosReplacementBlockedReason != nil)

        await harness.flow.requestAccessThenScan()
        #expect(harness.flow.phase == .report)
        #expect(harness.flow.photosReplacementBlockedReason != nil)

        // Compressing still works locally; marking for replacement and
        // committing must refuse without touching Photos.
        await harness.flow.compressFocused()
        #expect(harness.flow.focusedPreview != nil)
        #expect(!harness.flow.canReplaceFocused)
        harness.flow.markFocusedForReplacement()
        #expect(harness.flow.markedReplacementCount == 0)
        await harness.flow.requestCommit()
        #expect(harness.flow.phase == .report)
        #expect(harness.flow.run == nil)
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func focusedReplacementIsBlockedWithoutTouchingPhotos() async throws {
        let harness = makeHarness(capabilities: withoutReplacement)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        await harness.flow.compressFocused()
        #expect(harness.flow.focusedPreview != nil)

        harness.flow.markFocusedForReplacement()

        #expect(harness.flow.markedReplacementCount == 0)
        #expect(harness.flow.focusedPreview != nil)
        #expect(!harness.flow.canReplaceFocused)
        #expect(harness.spy.createdContexts.isEmpty)
        #expect(harness.spy.deletedIdentifierBatches.isEmpty)
    }

    @Test func folderSourceIsNeverBlocked() async {
        let harness = makeHarness(capabilities: withoutReplacement)
        defer { try? FileManager.default.removeItem(at: harness.root) }
        await harness.flow.requestAccessThenScan()
        await harness.flow.switchSource(
            access: GrantedAccess(),
            loader: FixedLoader([photo]),
            services: harness.spy.makeServices(
                history: HistoryLog(fileURL: harness.root.appendingPathComponent("FolderHistory.json")),
                stagingRoot: harness.root.appendingPathComponent("FolderStaging", isDirectory: true),
                sourceIsFolder: true
            ),
            sourceName: "Weekend"
        )
        #expect(harness.flow.sourceIsFolder)
        #expect(harness.flow.photosReplacementBlockedReason == nil)
    }
}
