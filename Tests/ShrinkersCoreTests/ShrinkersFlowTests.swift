import Foundation
import Testing
@testable import ShrinkersCore

private struct FakeAccess: LibraryAccess {
    var status: LibraryAccessStatus
    var onRequest: LibraryAccessStatus?

    func currentStatus() async -> LibraryAccessStatus { status }
    func requestAccess() async -> LibraryAccessStatus { onRequest ?? status }
}

private final class FakeLoader: LibraryLoader, @unchecked Sendable {
    let assets: [AssetSnapshot]
    let error: Error?
    private(set) var loadCount = 0

    init(assets: [AssetSnapshot] = [], error: Error? = nil) {
        self.assets = assets
        self.error = error
    }

    func loadAll() async throws -> [AssetSnapshot] {
        loadCount += 1
        if let error { throw error }
        return assets
    }
}

private struct FakeError: Error {}

private func video(_ id: String, size: Int64) -> AssetSnapshot {
    AssetSnapshot(
        localIdentifier: id, pixelWidth: 3840, pixelHeight: 2160,
        isVideo: true, duration: 60, byteSize: size
    )
}

private func photo(_ id: String, size: Int64) -> AssetSnapshot {
    AssetSnapshot(localIdentifier: id, pixelWidth: 4032, pixelHeight: 3024, byteSize: size)
}

@MainActor
@Suite struct ShrinkersFlowTests {
    @Test func grantedAccessScansStraightIntoReport() async {
        let loader = FakeLoader(assets: [video("v", size: 200_000_000)])
        let flow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: loader)

        await flow.requestAccessThenScan()

        #expect(flow.phase == .report)
        #expect(flow.authorization == .granted)
        #expect(flow.report?.assetCount == 1)
        #expect(loader.loadCount == 1)
    }

    @Test func notDeterminedPromptsThenScansWhenGranted() async {
        let loader = FakeLoader(assets: [photo("p", size: 12_000_000)])
        let access = FakeAccess(status: .notDetermined, onRequest: .granted)
        let flow = ShrinkersFlow(access: access, loader: loader)

        await flow.requestAccessThenScan()

        #expect(flow.phase == .report)
        #expect(flow.authorization == .granted)
        #expect(loader.loadCount == 1)
    }

    @Test func deniedAccessNeverScans() async {
        let loader = FakeLoader(assets: [photo("p", size: 12_000_000)])
        let flow = ShrinkersFlow(access: FakeAccess(status: .denied), loader: loader)

        await flow.requestAccessThenScan()

        #expect(flow.phase == .onboarding)
        #expect(flow.authorization == .denied)
        #expect(flow.report == nil)
        #expect(loader.loadCount == 0)
    }

    @Test func deniedPromptStaysOnOnboarding() async {
        let loader = FakeLoader(assets: [])
        let access = FakeAccess(status: .notDetermined, onRequest: .denied)
        let flow = ShrinkersFlow(access: access, loader: loader)

        await flow.requestAccessThenScan()

        #expect(flow.phase == .onboarding)
        #expect(flow.authorization == .denied)
        #expect(loader.loadCount == 0)
    }

    @Test func failedScanReturnsToOnboardingWithMessage() async {
        let loader = FakeLoader(error: FakeError())
        let flow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: loader)

        await flow.requestAccessThenScan()

        #expect(flow.phase == .onboarding)
        #expect(flow.report == nil)
        #expect(flow.scanFailureMessage != nil)
        #expect(loader.loadCount == 1)
    }

    @Test func resumeScansWhenAlreadyGrantedAndStaysQuietAfterFailure() async {
        let loader = FakeLoader(assets: [photo("p", size: 12_000_000)])
        let flow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: loader)
        #expect(!flow.hasResolvedAccess, "onboarding paints no buttons before the check")

        await flow.resumeIfPossible()
        #expect(flow.phase == .report)
        #expect(flow.hasResolvedAccess)
        #expect(loader.loadCount == 1)

        let failing = FakeLoader(error: FakeError())
        let failedFlow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: failing)
        await failedFlow.resumeIfPossible()
        #expect(failedFlow.phase == .onboarding)
        #expect(failing.loadCount == 1)
        await failedFlow.resumeIfPossible()
        #expect(failing.loadCount == 1)
    }

    @Test func resumeDoesNothingWhenAccessIsUndetermined() async {
        let loader = FakeLoader(assets: [])
        let flow = ShrinkersFlow(access: FakeAccess(status: .notDetermined), loader: loader)

        await flow.resumeIfPossible()

        #expect(flow.phase == .onboarding)
        #expect(flow.hasResolvedAccess)
        #expect(loader.loadCount == 0)
    }

    @Test func scanCompletesWhenCallerTaskIsCancelled() async {
        // SwiftUI cancels OnboardingView's `.task` as soon as the scanning
        // screen replaces it; the scan itself must still finish.
        final class SlowLoader: LibraryLoader, @unchecked Sendable {
            let assets: [AssetSnapshot]
            init(_ assets: [AssetSnapshot]) { self.assets = assets }
            func loadAll() async throws -> [AssetSnapshot] {
                try? await Task.sleep(nanoseconds: 80_000_000)
                return assets
            }
        }
        let loader = SlowLoader([photo("p", size: 12_000_000)])
        let flow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: loader)
        let task = Task { await flow.resumeIfPossible() }
        var spins = 0
        while flow.phase != .scanning, spins < 200 {
            try? await Task.sleep(nanoseconds: 2_000_000)
            spins += 1
        }
        #expect(flow.phase == .scanning)
        task.cancel()
        await task.value
        #expect(flow.phase == .report)
        #expect(flow.report?.assetCount == 1)
    }

    @Test func rescanRequiresGrantedAccess() async {
        let loader = FakeLoader(assets: [photo("p", size: 12_000_000)])
        let flow = ShrinkersFlow(
            access: FakeAccess(status: .notDetermined, onRequest: .granted),
            loader: loader
        )

        await flow.rescan()
        #expect(loader.loadCount == 0)

        await flow.requestAccessThenScan()
        await flow.rescan()
        #expect(loader.loadCount == 2)
    }

    @Test func walkFollowsPresetAndKindFilter() async {
        let borderline = AssetSnapshot(
            localIdentifier: "borderline", pixelWidth: 4032, pixelHeight: 3024, byteSize: 2_000_000
        )
        let assets = [
            video("big-video", size: 200_000_000),
            photo("small-photo", size: 10_000_000),
            AssetSnapshot(localIdentifier: "live", pixelWidth: 4032, pixelHeight: 3024, isLivePhoto: true, byteSize: 80_000_000),
            borderline,
        ]
        let flow = ShrinkersFlow(access: FakeAccess(status: .granted), loader: FakeLoader(assets: assets))
        await flow.requestAccessThenScan()

        #expect(flow.preset == .keep4K)
        #expect(flow.photoFormat == .matchOriginal)
        // Walk membership: items estimated to shrink plus unedited Live
        // Photos, largest-first. Nothing is pre-selected.
        #expect(flow.walkAssets.map(\.localIdentifier) == ["big-video", "live", "small-photo"])
        #expect(flow.focusedAsset?.localIdentifier == "big-video")
        #expect(flow.replaceMarks.isEmpty)
        #expect(flow.keptIdentifiers.isEmpty)

        flow.kindFilter = .photo
        #expect(flow.walkAssets.map(\.localIdentifier) == ["small-photo"])
        flow.toggleKindFilter(.photo)
        #expect(flow.kindFilter == nil)
        flow.toggleKindFilter(.video)
        #expect(flow.walkAssets.map(\.localIdentifier) == ["big-video"])
        flow.toggleKindFilter(.video)
        #expect(flow.kindFilter == nil)

        // A preset that makes the copy smaller than the original brings the
        // borderline photo into the walk.
        flow.preset = .max
        #expect(flow.walkAssets.map(\.localIdentifier) == ["big-video", "live", "small-photo", "borderline"])
    }
}
