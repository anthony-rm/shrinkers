import Foundation
import Testing
@testable import ShrinkersCore

private final class FakeTokens: LibraryChangeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var current: String?
    private(set) var captureCount = 0
    private(set) var isUnchangedCallCount = 0

    init(current: String?) {
        self.current = current
    }

    func setCurrent(_ value: String?) {
        lock.lock()
        current = value
        lock.unlock()
    }

    func captureToken() -> String? {
        lock.lock()
        defer { lock.unlock() }
        captureCount += 1
        return current
    }

    func isUnchanged(since token: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        isUnchangedCallCount += 1
        guard let token, let current else { return false }
        return token == current
    }
}

private final class CachedFakeLoader: LibraryLoader, CachedLibraryLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var storedAssets: [AssetSnapshot]
    private(set) var fullLoads = 0
    private(set) var incrementalLoads = 0
    private(set) var reusedInputs: [[AssetSnapshot]] = []
    var onFullLoad: (@Sendable () -> Void)?
    var onIncrementalLoad: (@Sendable () -> Void)?

    init(_ assets: [AssetSnapshot]) {
        storedAssets = assets
    }

    var assets: [AssetSnapshot] {
        get { lock.lock(); defer { lock.unlock() }; return storedAssets }
        set { lock.lock(); storedAssets = newValue; lock.unlock() }
    }

    func resetCounts() {
        lock.lock()
        fullLoads = 0
        incrementalLoads = 0
        reusedInputs = []
        lock.unlock()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func loadAll() async throws -> [AssetSnapshot] {
        let snapshot = withLock { () -> (callback: (@Sendable () -> Void)?, assets: [AssetSnapshot]) in
            fullLoads += 1
            return (onFullLoad, storedAssets)
        }
        snapshot.callback?()
        return snapshot.assets
    }

    func loadAll(reusing cached: [AssetSnapshot]) async throws -> [AssetSnapshot] {
        let snapshot = withLock { () -> (callback: (@Sendable () -> Void)?, assets: [AssetSnapshot]) in
            incrementalLoads += 1
            reusedInputs.append(cached)
            return (onIncrementalLoad, storedAssets)
        }
        snapshot.callback?()
        return snapshot.assets
    }
}

private struct CacheAccess: LibraryAccess {
    func currentStatus() async -> LibraryAccessStatus { .granted }
    func requestAccess() async -> LibraryAccessStatus { .granted }
}

@MainActor
@Suite struct ScanCacheFlowTests {
    private func makeAssets() -> [AssetSnapshot] {
        [
            AssetSnapshot(
                localIdentifier: "v1", creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 60,
                byteSize: 200_000_000, modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
                uniformTypeIdentifier: "com.apple.quicktime-movie"
            ),
            AssetSnapshot(
                localIdentifier: "p1", creationDate: Date(timeIntervalSince1970: 1_699_000_000),
                pixelWidth: 4032, pixelHeight: 3024, byteSize: 80_000_000,
                modificationDate: Date(timeIntervalSince1970: 1_699_000_100),
                uniformTypeIdentifier: "public.heic"
            ),
        ]
    }

    private func cacheURL(_ root: URL) -> URL {
        root.appendingPathComponent("ScanCache.json")
    }

    /// Polls instead of sleeping a fixed time, so a loaded machine cannot
    /// turn a slow background refresh into a failed expectation.
    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func makeFlow(
        loader: CachedFakeLoader,
        tokens: FakeTokens,
        cacheURL: URL,
        delay: UInt64 = 5_000_000
    ) -> ShrinkersFlow {
        ShrinkersFlow(
            access: CacheAccess(),
            loader: loader,
            services: .disabled(),
            tokens: tokens,
            scanCache: ScanCacheStore(fileURL: cacheURL),
            cacheRevalidationDelayNanoseconds: delay
        )
    }

    @Test func unchangedLibraryReopensFromCacheWithoutLoading() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tokens = FakeTokens(current: "t1")
        let loader = CachedFakeLoader(makeAssets())

        let first = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await first.requestAccessThenScan()
        #expect(first.phase == .report)
        #expect(first.report?.assetCount == 2)
        #expect(loader.fullLoads == 1)
        #expect(loader.incrementalLoads == 0)
        let entry = try ScanCacheStore(fileURL: cacheURL(root)).load()
        #expect(entry.version == ScanCacheStore.currentVersion)
        #expect(entry.libraryChangeToken == "t1")
        #expect(entry.assets == makeAssets())

        loader.resetCounts()
        let second = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await second.requestAccessThenScan()
        #expect(second.phase == .report)
        #expect(second.report?.assetCount == 2)
        #expect(second.keptIdentifiers.isEmpty)
        #expect(second.walkAssets.isEmpty == false)
        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 0)
        #expect(tokens.isUnchangedCallCount >= 1)

        await waitUntil { tokens.isUnchangedCallCount >= 2 }
        #expect(tokens.isUnchangedCallCount >= 2) // fast path + background revalidation
        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 0)
    }

    @Test func changedLibraryRefreshesIncrementallyWithCachedAssets() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tokens = FakeTokens(current: "t1")
        let loader = CachedFakeLoader(makeAssets())
        let first = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await first.requestAccessThenScan()
        #expect(loader.fullLoads == 1)

        // Simulate an edit/add: token advances and one snapshot changes.
        var updated = makeAssets()
        updated[1].byteSize = 60_000_000
        updated.append(AssetSnapshot(
            localIdentifier: "new-photo", pixelWidth: 3024, pixelHeight: 4032,
            byteSize: 30_000_000, modificationDate: Date(timeIntervalSince1970: 1_701_000_000)
        ))
        loader.assets = updated
        loader.resetCounts()
        tokens.setCurrent("t2")

        let second = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await second.requestAccessThenScan()

        #expect(second.phase == .report)
        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 1)
        #expect(loader.reusedInputs.first?.map(\.localIdentifier) == ["v1", "p1"])
        #expect(second.report?.assets.contains { $0.localIdentifier == "new-photo" } == true)
        let entry = try ScanCacheStore(fileURL: cacheURL(root)).load()
        #expect(entry.libraryChangeToken == "t2")
        #expect(entry.assets.count == 3)

        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    @Test func cacheVersionMismatchForcesFullLoad() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScanCacheStore(fileURL: cacheURL(root))
        try store.save(ScanCacheEntry(
            version: ScanCacheStore.currentVersion - 1,
            libraryChangeToken: "t1",
            assets: makeAssets()
        ))
        let tokens = FakeTokens(current: "t1")
        let loader = CachedFakeLoader(makeAssets())
        let flow = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await flow.requestAccessThenScan()

        #expect(loader.fullLoads == 1)
        #expect(loader.incrementalLoads == 0)
        let entry = try store.load()
        #expect(entry.version == ScanCacheStore.currentVersion)
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    @Test func tokenIsCapturedBeforeLoadingSoRacingChangesStayStale() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tokens = FakeTokens(current: "t1")
        let loader = CachedFakeLoader(makeAssets())
        loader.onFullLoad = { tokens.setCurrent("t2") } // Photos changed while loading

        let first = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await first.requestAccessThenScan()

        // The saved token must describe the library state before the load, not
        // the racing change the snapshot may have missed.
        let entry = try ScanCacheStore(fileURL: cacheURL(root)).load()
        #expect(entry.libraryChangeToken == "t1")
        #expect(tokens.captureCount == 1)

        loader.onFullLoad = nil
        loader.resetCounts()
        let second = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await second.requestAccessThenScan()
        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 1)
        #expect(try ScanCacheStore(fileURL: cacheURL(root)).load().libraryChangeToken == "t2")
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    @Test func missingTokenSkipsCacheWrite() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tokens = FakeTokens(current: nil)
        let loader = CachedFakeLoader(makeAssets())
        let flow = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))
        await flow.requestAccessThenScan()

        #expect(flow.phase == .report)
        #expect(loader.fullLoads == 1)
        #expect(!FileManager.default.fileExists(atPath: cacheURL(root).path))
        #expect(tokens.captureCount == 1)
    }

    @Test func backgroundRevalidationRefreshesIncrementallyAfterCacheHit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScanCacheStore(fileURL: cacheURL(root))
        let tokens = FakeTokens(current: "t1")
        try store.save(ScanCacheEntry(
            version: ScanCacheStore.currentVersion,
            libraryChangeToken: "t1",
            assets: makeAssets()
        ))
        let updated = makeAssets()
        let loader = CachedFakeLoader(updated)
        let flow = makeFlow(
            loader: loader, tokens: tokens, cacheURL: cacheURL(root),
            delay: 15_000_000
        )
        await flow.requestAccessThenScan()
        #expect(flow.phase == .report)
        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 0)

        // Library changes just after the cached report paints.
        tokens.setCurrent("t2")
        await waitUntil {
            loader.incrementalLoads == 1
                && (try? store.load().libraryChangeToken) == "t2"
        }

        #expect(loader.fullLoads == 0)
        #expect(loader.incrementalLoads == 1)
        #expect(flow.phase == .report)
        #expect(try store.load().libraryChangeToken == "t2")
    }

    @Test func folderSourceIgnoresPhotosScanCache() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScanCacheStore(fileURL: cacheURL(root))
        try store.save(ScanCacheEntry(
            version: ScanCacheStore.currentVersion,
            libraryChangeToken: "t1",
            assets: makeAssets()
        ))
        let tokens = FakeTokens(current: "t1")
        let folderAssets = [
            AssetSnapshot(
                localIdentifier: "/tmp/Folder/a.jpg", pixelWidth: 800, pixelHeight: 600,
                byteSize: 120_000_000, modificationDate: Date(timeIntervalSince1970: 1_702_000_000),
                uniformTypeIdentifier: "public.jpeg"
            ),
        ]
        let loader = CachedFakeLoader(folderAssets)
        let flow = makeFlow(loader: loader, tokens: tokens, cacheURL: cacheURL(root))

        await flow.switchSource(
            access: CacheAccess(), loader: loader, services: .disabled(), sourceName: "Folder"
        )

        #expect(flow.phase == .report)
        #expect(flow.sourceIsFolder)
        #expect(flow.report?.assets.map(\.localIdentifier) == ["/tmp/Folder/a.jpg"])
        #expect(loader.fullLoads == 1)
        #expect(loader.incrementalLoads == 0)
        let entry = try store.load()
        #expect(entry.libraryChangeToken == "t1")
        #expect(entry.assets.count == 2)
    }
}

@Suite struct ScanCacheStoreTests {
    @Test func storeRoundTripsAndDeletes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrinkers-scancache-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("nested/ScanCache.json")
        let store = ScanCacheStore(fileURL: url)
        let assets = [
            AssetSnapshot(
                localIdentifier: "v1", creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                pixelWidth: 3840, pixelHeight: 2160, isVideo: true, duration: 10.5,
                isLivePhoto: false, isFavorite: true, hasAdjustments: true, isHidden: false,
                byteSize: 123_456, modificationDate: Date(timeIntervalSince1970: 1_700_000_100),
                uniformTypeIdentifier: "com.apple.quicktime-movie"
            ),
            AssetSnapshot(localIdentifier: "p1", pixelWidth: 4032, pixelHeight: 3024),
        ]
        let entry = ScanCacheEntry(
            version: ScanCacheStore.currentVersion, libraryChangeToken: "token",
            assets: assets, savedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        try store.save(entry)
        let loaded = try store.load()
        #expect(loaded == entry)
        #expect(loaded.assets == assets)

        store.delete()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(throws: Error.self) { try store.load() }
    }
}
