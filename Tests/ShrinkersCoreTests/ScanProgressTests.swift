import Foundation
import Testing
@testable import ShrinkersCore

@Suite struct ScanProgressTests {
    @Test func etaEstimatorUsesCompletedRateSinceStart() {
        let start = Date(timeIntervalSince1970: 1_000)
        var estimator = ScanETAEstimator(startedAt: start)
        #expect(estimator.update(completed: 0, total: 100, now: start.addingTimeInterval(1)) == nil)
        // 25 of 100 items in 5 s => 5 items/s => 15 s for the remaining 75.
        let eta = estimator.update(completed: 25, total: 100, now: start.addingTimeInterval(5))
        #expect(eta == 15)
        // Halfway in 10 s => 10 s remaining.
        #expect(estimator.update(completed: 50, total: 100, now: start.addingTimeInterval(10)) == 10)
        // Finished work has zero remaining time.
        #expect(estimator.update(completed: 100, total: 100, now: start.addingTimeInterval(12)) == 0)
        // Zero elapsed time cannot produce an estimate.
        var fresh = ScanETAEstimator()
        fresh.start(at: start)
        #expect(fresh.update(completed: 10, total: 100, now: start) == nil)
        // No start time => no estimate (fail open to "estimating…").
        var unstarted = ScanETAEstimator()
        #expect(unstarted.update(completed: 10, total: 100, now: start.addingTimeInterval(1)) == nil)
    }

    @Test func progressFractionIsClamped() {
        #expect(ScanProgress(activity: .opening).fractionCompleted == nil)
        #expect(ScanProgress(activity: .measuring, completed: 25, total: 100).fractionCompleted == 0.25)
        #expect(ScanProgress(activity: .measuring, completed: 120, total: 100).fractionCompleted == 1)
        #expect(ScanProgress(activity: .measuring, completed: 0, total: 0, reusedCount: 9).reusedCount == 9)
    }
}

private final class GatedProgressLoader: ProgressiveLibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private let assets: [AssetSnapshot]
    private let steps: [ScanProgress]

    init(assets: [AssetSnapshot], steps: [ScanProgress]) {
        self.assets = assets
        self.steps = steps
    }

    func loadAll() async throws -> [AssetSnapshot] { assets }

    func loadAll(
        reusing cached: [AssetSnapshot],
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> [AssetSnapshot] {
        for step in steps { progress(step) }
        await waitForRelease()
        progress(ScanProgress(activity: .finishing, completed: assets.count, total: assets.count, estimatedRemaining: 0))
        return assets
    }

    func loadAll(reusing cached: [AssetSnapshot]) async throws -> [AssetSnapshot] { assets }

    private func waitForRelease() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if released {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        released = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private struct ProgressAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

@MainActor
@Suite struct ScanProgressFlowTests {
    private func asset(_ id: String) -> AssetSnapshot {
        AssetSnapshot(
            localIdentifier: id, pixelWidth: 4032, pixelHeight: 3024,
            byteSize: 80_000_000,
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            uniformTypeIdentifier: "public.heic"
        )
    }

    @Test func measuringProgressReachesFlowWithETAAndClearsAtReport() async throws {
        let loader = GatedProgressLoader(
            assets: [asset("p1"), asset("p2")],
            steps: [
                ScanProgress(activity: .measuring, completed: 0, total: 100, estimatedRemaining: nil),
                ScanProgress(activity: .measuring, completed: 25, total: 100, estimatedRemaining: 12),
            ]
        )
        let flow = ShrinkersFlow(access: ProgressAccess(), loader: loader, services: .disabled())
        let task = Task { await flow.requestAccessThenScan() }

        var spins = 0
        while flow.scanProgress?.completed != 25, spins < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        #expect(flow.phase == .scanning)
        #expect(flow.scanLabel == "Measuring your library…")
        let progress = try #require(flow.scanProgress)
        #expect(progress.activity == .measuring)
        #expect(progress.completed == 25)
        #expect(progress.total == 100)
        #expect(progress.estimatedRemaining == 12)
        #expect(progress.fractionCompleted == 0.25)

        loader.release()
        await task.value

        #expect(flow.phase == .report)
        #expect(flow.report?.assetCount == 2)
        #expect(flow.scanProgress == nil)
    }

    @Test func updatingProgressCarriesReusedCountAndLabel() async throws {
        let loader = GatedProgressLoader(
            assets: [asset("p1")],
            steps: [
                ScanProgress(
                    activity: .updating, completed: 2, total: 5,
                    reusedCount: 1_000, estimatedRemaining: 3
                ),
            ]
        )
        let flow = ShrinkersFlow(access: ProgressAccess(), loader: loader, services: .disabled())
        let task = Task { await flow.requestAccessThenScan() }

        var spins = 0
        while flow.scanProgress?.activity != .updating, spins < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        let progress = try #require(flow.scanProgress)
        #expect(progress.activity == .updating)
        #expect(progress.completed == 2)
        #expect(progress.total == 5)
        #expect(progress.reusedCount == 1_000)
        #expect(progress.estimatedRemaining == 3)
        #expect(flow.scanLabel == "Updating your library…")

        loader.release()
        await task.value
        #expect(flow.phase == .report)
        #expect(flow.scanProgress == nil)
    }

    @Test func failedScanClearsProgress() async {
        struct FailingLoader: ProgressiveLibraryLoader {
            func loadAll() async throws -> [AssetSnapshot] { throw SpyError("nope") }
            func loadAll(reusing cached: [AssetSnapshot]) async throws -> [AssetSnapshot] { throw SpyError("nope") }
            func loadAll(
                reusing cached: [AssetSnapshot],
                progress: @escaping @Sendable (ScanProgress) -> Void
            ) async throws -> [AssetSnapshot] {
                progress(ScanProgress(activity: .measuring, completed: 10, total: 100, estimatedRemaining: 9))
                throw SpyError("nope")
            }
        }
        let flow = ShrinkersFlow(access: ProgressAccess(), loader: FailingLoader(), services: .disabled())
        await flow.requestAccessThenScan()
        #expect(flow.phase == .onboarding)
        #expect(flow.scanProgress == nil)
        #expect(flow.scanFailureMessage != nil)
    }
}
