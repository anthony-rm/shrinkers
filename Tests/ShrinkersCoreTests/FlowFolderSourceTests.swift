import Foundation
import ShrinkersCore
import Testing

private struct SourceAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class SourceLoader: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(_ assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
}

@MainActor
@Suite struct FlowFolderSourceTests {
    @Test func switchSourceScansFolderAndRunsQueue() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = AssetSnapshot(
            localIdentifier: "photo-1",
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 80_000_000,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: "public.heic"
        )
        let flow = ShrinkersFlow(access: SourceAccess(), loader: SourceLoader([]))
        await flow.requestAccessThenScan()
        #expect(flow.report?.assetCount == 0)

        let spy = ReplacementSpy()
        spy.verificationCopyBytes = 20_000_000
        let history = HistoryLog(fileURL: root.appendingPathComponent("History.json"))
        let services = spy.makeServices(history: history, stagingRoot: root.appendingPathComponent("Staging", isDirectory: true))

        await flow.switchSource(
            access: SourceAccess(),
            loader: SourceLoader([photo]),
            services: services,
            sourceName: "Weekend"
        )

        #expect(flow.phase == .report)
        #expect(flow.sourceName == "Weekend")
        #expect(flow.sourceIsFolder)
        #expect(flow.report?.assetCount == 1)
        #expect(flow.walkAssets.map(\.localIdentifier) == ["photo-1"])
        #expect(flow.keptIdentifiers.isEmpty)

        await flow.compressFocused()
        #expect(flow.focusedPreview != nil)
        #expect(spy.deletedIdentifierBatches.isEmpty)
        flow.markFocusedForReplacement()
        #expect(flow.markedReplacementCount == 1)

        await flow.requestCommit()

        #expect(flow.phase == .report)
        #expect(flow.lastCommit?.replacedCount == 1)
        #expect(flow.lastCommit?.failedCount == 0)
        #expect(spy.deletedIdentifierBatches == [["photo-1"]])
        #expect(try history.entries().count == 1)
    }

    @Test func switchSourceDeniedLeavesOnboarding() async {
        struct DeniedAccess: LibraryAccess {
            func currentStatus() async -> LibraryAccessStatus { .denied }
            func requestAccess() async -> LibraryAccessStatus { .denied }
        }
        let flow = ShrinkersFlow(access: SourceAccess(), loader: SourceLoader([]))
        await flow.switchSource(
            access: DeniedAccess(),
            loader: SourceLoader([]),
            services: .disabled(),
            sourceName: "Weekend"
        )
        #expect(flow.phase == .onboarding)
        #expect(flow.authorization == .denied)
    }
}
