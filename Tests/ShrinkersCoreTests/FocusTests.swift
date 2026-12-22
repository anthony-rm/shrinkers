import Foundation
import Testing
@testable import ShrinkersCore

private struct FocusAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class FocusLoader: LibraryLoader, @unchecked Sendable {
    var assets: [AssetSnapshot]
    init(_ assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
}

@MainActor
@Suite struct FocusTests {
    private func asset(_ id: String, bytes: Int64) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: 4032, pixelHeight: 3024,
            byteSize: bytes,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: "public.heic"
        )
    }

    @Test func focusDefaultsToLargestAndFollowsClicks() async {
        let loader = FocusLoader([asset("small", bytes: 60_000_000), asset("large", bytes: 400_000_000), asset("medium", bytes: 120_000_000)])
        let flow = ShrinkersFlow(access: FocusAccess(), loader: loader, services: .disabled())
        await flow.requestAccessThenScan()

        #expect(flow.report?.assets.map(\.localIdentifier) == ["large", "medium", "small"])
        #expect(flow.focusedAsset?.localIdentifier == "large")

        flow.focus(on: asset("medium", bytes: 120_000_000))
        #expect(flow.focusedIdentifier == "medium")
        #expect(flow.focusedAsset?.localIdentifier == "medium")
    }

    @Test func focusFallsBackWhenFocusedItemDisappears() async {
        let loader = FocusLoader([asset("large", bytes: 400_000_000), asset("medium", bytes: 120_000_000)])
        let flow = ShrinkersFlow(access: FocusAccess(), loader: loader, services: .disabled())
        await flow.requestAccessThenScan()
        flow.focus(on: asset("medium", bytes: 120_000_000))
        #expect(flow.focusedAsset?.localIdentifier == "medium")

        loader.assets = [asset("large", bytes: 400_000_000), asset("new", bytes: 90_000_000)]
        await flow.rescan()
        #expect(flow.focusedAsset?.localIdentifier == "large")
        #expect(flow.focusedIdentifier == "large")
    }

    @Test func focusIsNilForEmptyLibrary() async {
        let flow = ShrinkersFlow(access: FocusAccess(), loader: FocusLoader([]), services: .disabled())
        await flow.requestAccessThenScan()
        #expect(flow.report?.assets.isEmpty == true)
        #expect(flow.focusedAsset == nil)
        #expect(flow.focusedIdentifier == nil)
    }
}
