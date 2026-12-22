import Foundation
import Testing
@testable import ShrinkersCore

private struct BulkAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

private final class BulkLoader: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    init(_ assets: [AssetSnapshot]) { self.assets = assets }
    func loadAll() async throws -> [AssetSnapshot] { assets }
}

@MainActor
@Suite struct BulkSelectionTests {
    private func asset(
        _ id: String,
        bytes: Int64?,
        kind: MediaKind = .photo,
        width: Int = 4032,
        height: Int = 3024,
        duration: TimeInterval = 0
    ) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            pixelWidth: width, pixelHeight: height,
            isVideo: kind == .video, duration: duration,
            isLivePhoto: kind == .livePhoto,
            byteSize: bytes,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
            uniformTypeIdentifier: kind == .video ? "com.apple.quicktime-movie" : "public.heic"
        )
    }

    private func makeFlow() async -> ShrinkersFlow {
        let assets = [
            asset("video-big", bytes: 400_000_000, kind: .video, width: 3840, height: 2160, duration: 60),
            asset("video-mid", bytes: 120_000_000, kind: .video, width: 1920, height: 1080, duration: 30),
            asset("photo-big", bytes: 80_000_000),
            asset("photo-small", bytes: 5_000_000),
            asset("live", bytes: 200_000_000, kind: .livePhoto),
            asset("unknown", bytes: nil),
        ]
        let flow = ShrinkersFlow(access: BulkAccess(), loader: BulkLoader(assets), services: .disabled())
        await flow.requestAccessThenScan()
        return flow
    }

    @Test func selectAllDeselectAllAndInvert() async {
        let flow = await makeFlow()
        // Nothing is auto-selected on a fresh scan; the user opts items in.
        #expect(flow.selectedItems.isEmpty)
        #expect(flow.selectionState(for: .video) == .none)
        #expect(flow.selectionState(for: .photo) == .none)
        #expect(flow.selectionState(for: .livePhoto) == .unavailable)

        flow.selectAll()
        #expect(Set(flow.selectedIdentifiers) == ["video-big", "video-mid", "photo-big", "photo-small"])
        #expect(flow.selectionState(for: .video) == .all)
        #expect(flow.selectionState(for: .photo) == .all)
        #expect(flow.isSelected(flow.report!.assets.first { $0.localIdentifier == "live" }!) == false)

        flow.deselectAll()
        #expect(flow.selectedItems.isEmpty)
        #expect(flow.selectionState(for: .video) == .none)
        #expect(flow.selectionState(for: .photo) == .none)

        flow.invertSelection()
        #expect(Set(flow.selectedIdentifiers) == ["video-big", "video-mid", "photo-big", "photo-small"])

        flow.setDecision(.keep, for: flow.report!.assets.first { $0.localIdentifier == "video-big" }!)
        #expect(flow.selectionState(for: .video) == .partial)
        flow.invertSelection()
        #expect(Set(flow.selectedIdentifiers) == ["video-big"])
        #expect(flow.selectionState(for: .video) == .partial)
        #expect(flow.selectionState(for: .photo) == .none)
    }

    @Test func togglingAKindSelectsThenDeselectsOnlyThatKind() async {
        let flow = await makeFlow()
        flow.deselectAll()
        flow.toggleSelection(of: .video)
        #expect(Set(flow.selectedIdentifiers) == ["video-big", "video-mid"])
        #expect(flow.selectionState(for: .video) == .all)
        #expect(flow.selectionState(for: .photo) == .none)

        flow.toggleSelection(of: .video)
        #expect(flow.selectedItems.isEmpty)
        #expect(flow.selectionState(for: .video) == .none)

        flow.toggleSelection(of: .photo)
        #expect(Set(flow.selectedIdentifiers) == ["photo-big", "photo-small"])
        #expect(flow.selectionState(for: .photo) == .all)
        #expect(flow.selectionState(for: .video) == .none)

        flow.deselectAll()
        flow.toggleSelection(of: .livePhoto)
        #expect(flow.selectedItems.isEmpty)
        #expect(flow.selectionState(for: .livePhoto) == .unavailable)
    }

    @Test func emptyLibraryBulkActionsAreNoOps() async {
        let flow = ShrinkersFlow(access: BulkAccess(), loader: BulkLoader([]), services: .disabled())
        await flow.requestAccessThenScan()
        flow.selectAll()
        flow.deselectAll()
        flow.invertSelection()
        flow.toggleSelection(of: .video)
        #expect(flow.selectedItems.isEmpty)
        #expect(flow.selectionState(for: .video) == .unavailable)
    }
}
