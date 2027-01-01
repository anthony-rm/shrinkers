import Foundation

public struct RunProgress: Equatable, Sendable {
    public let total: Int
    public let completed: Int
    public let current: AssetSnapshot?
    public let results: [ItemRunResult]
    public let summary: RunSummary?

    public init(total: Int, completed: Int, current: AssetSnapshot?, results: [ItemRunResult], summary: RunSummary?) {
        self.total = total
        self.completed = completed
        self.current = current
        self.results = results
        self.summary = summary
    }
}

/// A variant the user picked for one item in the review session: a video
/// trim range or a Live Photo outcome. Cleared on a preset change, a new scan
/// or a source switch.
public struct ReviewVariant: Equatable, Sendable {
    public var trimRange: TrimRange?
    public var livePhotoAction: LivePhotoAction?
    public var livePhotoStillFrameTime: TimeInterval?

    public init(
        trimRange: TrimRange? = nil,
        livePhotoAction: LivePhotoAction? = nil,
        livePhotoStillFrameTime: TimeInterval? = nil
    ) {
        self.trimRange = trimRange
        self.livePhotoAction = livePhotoAction
        self.livePhotoStillFrameTime = livePhotoStillFrameTime
    }
}

/// What one commit run did, for the text-only notice after it returns to the
/// report.
public struct CommitSummary: Equatable, Hashable, Sendable {
    public let replacedCount: Int
    public let freedBytes: Int64
    public let failedCount: Int

    public init(replacedCount: Int, freedBytes: Int64, failedCount: Int) {
        self.replacedCount = replacedCount
        self.freedBytes = freedBytes
        self.failedCount = failedCount
    }
}

/// Onboarding → scanning → report. Encoding and replacement both happen from
/// the report's single stage: Compress encodes the focused item into staging,
/// Replace marks it, and a commit run (`.compressing`) replaces every marked
/// item through the fail-closed pipeline.
/// ObservableObject rather than @Observable because the app floor is macOS 13.
/// `@MainActor` so every UI mutation lands on one thread; library access and
/// the replacement pipeline arrive through the Core seams.
@MainActor
public final class ShrinkersFlow: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case onboarding
        case scanning
        case report
        case compressing
    }

    @Published public private(set) var phase: Phase = .onboarding
    @Published public private(set) var authorization: LibraryAccessStatus = .notDetermined
    /// True once the access check has produced an answer. The onboarding
    /// waits for it before painting its buttons: a returning launch resolves
    /// to "granted" and leaves the screen a frame later, and painting the
    /// buttons first let Full Keyboard Access put the focus ring on the
    /// first one, which then faded out with the departing onboarding.
    @Published public private(set) var hasResolvedAccess = false
    @Published public private(set) var report: ScanReport?
    @Published public private(set) var scanLabel: String = ""
    @Published public private(set) var scanProgress: ScanProgress?
    @Published public private(set) var scanFailureMessage: String?
    /// nil for the Photos library; the folder name for a plain-folder source.
    @Published public private(set) var sourceName: String?
    @Published public var preset: Preset = .keep4K {
        didSet { if oldValue != preset { settingsDidChange() } }
    }
    @Published public var photoFormat: PhotoOutputFormat = .matchOriginal {
        didSet { if oldValue != photoFormat { settingsDidChange() } }
    }
    /// Comparison layout: a movable bar (default) or side by side. Purely
    /// presentational, so changing it never invalidates staged copies.
    @Published public var comparisonStyle: ComparisonStyle = .wipe {
        didSet { if oldValue != comparisonStyle { persistSettings() } }
    }

    /// Power-user tuning; average users only touch the preset.
    @Published public var encodingOverrides: EncodingOverrides = .none {
        didSet {
            if oldValue != encodingOverrides { settingsDidChange() }
        }
    }
    @Published public var settingsPresented = false

    /// Persistent keep memory: an explicit Keep survives scans, presets and
    /// launches, so future walks skip the item.
    @Published public private(set) var keptIdentifiers: Set<String> = []
    /// Replace marks for the next commit; each one has a verified copy staged.
    @Published public private(set) var replaceMarks: Set<String> = []
    @Published public private(set) var focusedIdentifier: String?
    /// nil lists every kind; a kind chip narrows the walk to that kind.
    @Published public var kindFilter: MediaKind?
    @Published public var showsKept = false
    /// Why an item could not be compressed (encode, size or verification).
    @Published public private(set) var itemFailures: [String: String] = [:]

    /// A verified copy standing in for the focused item's compressed result,
    /// staged only on disk for the comparison. Never in Photos until a commit.
    @Published public private(set) var focusedPreview: PreparedItem?
    /// Items queued or encoding right now, keyed by asset identifier.
    @Published public private(set) var compressingIDs: Set<String> = []
    /// Per-item progress label ("Downloading from iCloud…" / "Compressing…").
    @Published public private(set) var compressionLabels: [String: String] = [:]
    /// Opt-in fast mode: compressions keep running when focus moves, can cover
    /// every remaining item at once, and every compressed copy is replaced in
    /// one commit without per-item Replace marks. Off by default.
    @Published public var fastMode: Bool = false {
        didSet { if oldValue != fastMode { fastModeDidChange() } }
    }
    /// Confirmation before enabling fast mode from Settings.
    @Published public var fastModeConfirmationPresented = false

    public var isCompressingFocused: Bool {
        guard let id = focusedAsset?.localIdentifier else { return false }
        return compressingIDs.contains(id)
    }

    public var isCompressingAny: Bool {
        !compressingIDs.isEmpty
    }

    /// What the stage is waiting for: "Downloading from iCloud…" or "Compressing…".
    public var focusedCompressionLabel: String {
        guard let id = focusedAsset?.localIdentifier else { return "" }
        return compressionLabels[id] ?? ""
    }

    /// Why the focused item has no comparison; shown in the stage.
    @Published public private(set) var focusedPreviewFailure: String?
    /// Per-item session variants (trim range / Live Photo action).
    @Published public private(set) var variants: [String: ReviewVariant] = [:]
    /// True while the comparison fills the main window in real full screen.
    @Published public var fullScreenPresented = false

    @Published public private(set) var run: RunProgress?
    @Published public private(set) var isStopping = false
    @Published public var editedDisclosurePresented = false
    /// Result of the last commit, shown as a text-only popup on the report.
    @Published public private(set) var lastCommit: CommitSummary?

    @Published public private(set) var pendingDeletion: [AssetSnapshot] = []
    @Published public var deletionConfirmationPresented = false
    @Published public private(set) var isDeleting = false
    @Published public var deletionFailureMessage: String?

    @Published public private(set) var historyEntries: [HistoryEntry] = []
    @Published public var historyPresented = false
    @Published public private(set) var historyLoadError: String?
    @Published public private(set) var undoingRecordID: String?
    @Published public var undoMessage: String?

    /// What this Mac supports. Passed by the app; the engine default keeps
    /// unit tests independent of the host's macOS version.
    public let capabilities: MachineCapabilities

    private var access: LibraryAccess
    private var loader: LibraryLoader
    private var services: ReplacementServices
    private var sessionStore: ReviewSessionStore?
    private let settingsStore: CompressionSettingsStore?
    private let tokens: (any LibraryChangeTokens)?
    private let scanCache: ScanCacheStore?
    private let cacheRevalidationDelayNanoseconds: UInt64
    private var scanGeneration = 0
    private var sessionFingerprint: String?
    private var isCommitting = false
    private var stopRequested = false
    private var compressionQueue: [String] = []
    private var compressionWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var compressionWorkerTask: Task<Void, Never>?
    private var activeCompressionID: String?
    private var activeEncodeDirectory: URL?
    private var cancelledCompressionIDs: Set<String> = []
    /// Verified copies for items under review, keyed by asset. A compressed
    /// copy stays cached across focus moves and parameter changes so a
    /// mis-click never throws away encoding work; Keep discards it, a commit
    /// consumes it, and scan or source changes invalidate every cached copy.
    private var stagedItems: [String: PreparedItem] = [:]
    private var stagedDirectories: [String: URL] = [:]
    /// Settings generation each cached copy was encoded under; a copy from
    /// an older generation is stale and Compress re-encodes it.
    private var settingsGeneration = 0
    private var stagedGeneration: [String: Int] = [:]

    public init(
        access: LibraryAccess,
        loader: LibraryLoader,
        services: ReplacementServices = .disabled(),
        sessionStore: ReviewSessionStore? = nil,
        settingsStore: CompressionSettingsStore? = nil,
        capabilities: MachineCapabilities = .unrestricted,
        tokens: (any LibraryChangeTokens)? = nil,
        scanCache: ScanCacheStore? = nil,
        cacheRevalidationDelayNanoseconds: UInt64 = 250_000_000
    ) {
        self.access = access
        self.loader = loader
        self.services = services
        self.sessionStore = sessionStore
        self.settingsStore = settingsStore
        self.capabilities = capabilities
        self.tokens = tokens
        self.scanCache = scanCache
        self.cacheRevalidationDelayNanoseconds = cacheRevalidationDelayNanoseconds
        self.keptIdentifiers = Set(sessionStore?.load()?.keptIdentifiers ?? [])
        if let settings = settingsStore?.load() {
            self.encodingOverrides = settings.overrides
            self.photoFormat = settings.photoFormat
            self.comparisonStyle = settings.comparisonStyle
            self.fastMode = settings.fastMode
        }
    }

    // MARK: - Settings

    private func persistSettings() {
        settingsStore?.save(CompressionSettings(
            overrides: encodingOverrides,
            photoFormat: photoFormat,
            comparisonStyle: comparisonStyle,
            fastMode: fastMode
        ))
    }

    public func resetCompressionSettings() {
        encodingOverrides = .none
        photoFormat = .matchOriginal
    }

    private func fastModeDidChange() {
        persistSettings()
        if !fastMode {
            stopAllCompressions()
        }
    }

    public func requestEnableFastMode() {
        guard !fastMode else { return }
        fastModeConfirmationPresented = true
    }

    public func confirmEnableFastMode() {
        fastModeConfirmationPresented = false
        fastMode = true
    }

    public func cancelEnableFastMode() {
        fastModeConfirmationPresented = false
    }

    private func settingsDidChange() {
        persistSettings()
        // Existing cached copies and Replace marks stay valid: the user
        // approved those copies. A copy encoded under the old settings is
        // only marked stale, which re-enables Compress on it so it can be
        // re-encoded with the current parameters.
        settingsGeneration &+= 1
    }

    // MARK: - Scan

    /// What is still left to shrink: kept items are remembered and never
    /// suggested again, so they stay out of the savings estimate.
    public var estimate: PresetEstimate? {
        report?.estimate(for: preset, overrides: encodingOverrides, excluding: keptIdentifiers)
    }

    /// Kind totals for the suggestion cards, without remembered items.
    public func totals(for kind: MediaKind) -> KindTotal {
        report?.totals(for: kind, excluding: keptIdentifiers) ?? KindTotal()
    }

    /// Every walk item is already remembered as kept.
    public var isEverythingKept: Bool {
        let walk = (report?.assets ?? []).filter { isWalkMember($0) }
        return !walk.isEmpty && walk.allSatisfy { keptIdentifiers.contains($0.localIdentifier) }
    }

    public var sourceIsFolder: Bool {
        sourceName != nil
    }

    /// Why Photos originals cannot be replaced on this Mac, or nil when they
    /// can or when the source is a folder (which has no iCloud gate).
    public var photosReplacementBlockedReason: String? {
        guard !sourceIsFolder, !capabilities.photosReplacementAvailable else { return nil }
        return localized("Replacing originals in Photos requires macOS 27. Originals are kept on this Mac.")
    }

    /// Prompt for access when undetermined, then scan. Denied access leaves
    /// the flow on onboarding with the authorization state visible.
    public func requestAccessThenScan() async {
        scanFailureMessage = nil
        var status = await access.currentStatus()
        if status == .notDetermined {
            status = await access.requestAccess()
        }
        authorization = status
        hasResolvedAccess = true
        guard status == .granted else { return }
        await performScan()
    }

    /// Already-authorized relaunch (and `--demo`) scans without a prompt;
    /// a failed scan stays put so the onboarding view can show why.
    public func resumeIfPossible() async {
        let status = await access.currentStatus()
        authorization = status
        hasResolvedAccess = true
        guard status == .granted, phase == .onboarding, scanFailureMessage == nil else { return }
        await performScan()
    }

    /// Switch to a plain folder (a local or synced directory) and scan it.
    /// The Photos path is left untouched and can be restored by relaunching.
    public func switchSource(
        access: LibraryAccess,
        loader: LibraryLoader,
        services: ReplacementServices,
        sourceName: String?
    ) async {
        cancelInFlightEncode()
        releaseAllStagedCopies()
        self.access = access
        self.loader = loader
        self.services = services
        self.sourceName = sourceName
        report = nil
        run = nil
        replaceMarks = []
        variants = [:]
        itemFailures = [:]
        lastCommit = nil
        sessionFingerprint = nil
        focusedIdentifier = nil
        scanFailureMessage = nil
        editedDisclosurePresented = false
        fullScreenPresented = false
        undoMessage = nil
        let status = await access.currentStatus()
        authorization = status
        hasResolvedAccess = true
        guard status == .granted else {
            phase = .onboarding
            return
        }
        await performScan()
    }

    public func rescan() async {
        guard authorization == .granted, phase != .compressing else { return }
        cancelInFlightEncode()
        releaseAllStagedCopies()
        fullScreenPresented = false
        replaceMarks = []
        variants = [:]
        itemFailures = [:]
        lastCommit = nil
        editedDisclosurePresented = false
        focusedIdentifier = nil
        await performScan()
    }

    private var changeTokens: (any LibraryChangeTokens)? {
        tokens ?? (loader as? any LibraryChangeTokens)
    }

    /// The scan belongs to the flow, not to whichever view started it. SwiftUI
    /// cancels a view's `.task` when the scanning screen replaces onboarding;
    /// a cancelled caller must not abandon the scan and leave it stuck in
    /// `.scanning`.
    private func performScan(useCache: Bool = true) async {
        await Task { await self.runScan(useCache: useCache) }.value
    }

    private struct PreparedScan: Sendable {
        let report: ScanReport
        let fingerprint: String
        let savedSession: ReviewSession?
    }

    /// Ranking, fingerprinting, session decoding and cache encoding all touch
    /// the full asset list; doing them off the main actor keeps the report
    /// switch instant instead of freezing on "Finishing up".
    private func prepareScan(assets: [AssetSnapshot]) async -> PreparedScan {
        let sessionStore = self.sessionStore
        return await Task.detached(priority: .userInitiated) {
            PreparedScan(
                report: ScanReport(assets: assets),
                fingerprint: ReviewFingerprint.make(for: assets),
                savedSession: sessionStore?.load()
            )
        }.value
    }

    private func runScan(useCache: Bool) async {
        cancelInFlightEncode()
        releaseAllStagedCopies()
        fullScreenPresented = false
        phase = .scanning
        scanFailureMessage = nil
        scanGeneration += 1
        let generation = scanGeneration
        // Plain-folder sources never share the Photos library cache or token.
        let activeTokens = sourceName == nil ? changeTokens : nil
        let cache = sourceName == nil ? scanCache : nil
        let cachedEntry: ScanCacheEntry? = {
            guard let cache, let entry = try? cache.load(),
                  entry.version == ScanCacheStore.currentVersion else { return nil }
            return entry
        }()

        applyScanProgress(ScanProgress(activity: .opening))

        if useCache, let activeTokens, let cache, let entry = cachedEntry,
           activeTokens.isUnchanged(since: entry.libraryChangeToken) {
            let prepared = await prepareScan(assets: entry.assets)
            guard generation == scanGeneration else { return }
            self.report = prepared.report
            applySession(for: prepared.report, saved: prepared.savedSession, fingerprint: prepared.fingerprint)
            refreshHistory()
            scanProgress = nil
            phase = .report
            revalidateCacheInBackground(
                token: entry.libraryChangeToken,
                generation: generation,
                tokens: activeTokens,
                cache: cache
            )
            return
        }

        // Capture the token before loading: if Photos changes while the load
        // runs, the saved cache stays stale instead of claiming to cover it.
        let tokenBefore = activeTokens?.captureToken()
        var cachedAssets: [AssetSnapshot]?
        if let entry = cachedEntry {
            cachedAssets = entry.assets
            applyScanProgress(ScanProgress(activity: .opening, reusedCount: entry.assets.count))
        }

        let progressHandler: @Sendable (ScanProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, generation == self.scanGeneration, self.phase == .scanning else { return }
                self.applyScanProgress(update)
            }
        }

        do {
            let assets: [AssetSnapshot]
            if let progressive = loader as? any ProgressiveLibraryLoader {
                assets = try await progressive.loadAll(
                    reusing: cachedAssets ?? [], progress: progressHandler
                )
            } else if let cachedAssets, let incremental = loader as? any CachedLibraryLoader {
                assets = try await incremental.loadAll(reusing: cachedAssets)
            } else {
                assets = try await loader.loadAll()
            }
            guard generation == scanGeneration else { return }
            applyScanProgress(ScanProgress(activity: .finishing))
            let prepared = await prepareScan(assets: assets)
            guard generation == scanGeneration else { return }
            self.report = prepared.report
            applySession(for: prepared.report, saved: prepared.savedSession, fingerprint: prepared.fingerprint)
            refreshHistory()
            scanProgress = nil
            phase = .report
            if let cache, let tokenBefore {
                let entry = ScanCacheEntry(
                    version: ScanCacheStore.currentVersion,
                    libraryChangeToken: tokenBefore,
                    assets: assets
                )
                await Task.detached(priority: .utility) {
                    try? cache.save(entry)
                }.value
            }
        } catch {
            guard generation == scanGeneration else { return }
            scanProgress = nil
            report = nil
            scanFailureMessage = localized("Shrinkers couldn't read the library. Nothing was changed.")
            phase = .onboarding
        }
    }

    private func applyScanProgress(_ progress: ScanProgress) {
        scanProgress = progress
        switch progress.activity {
        case .opening:
            scanLabel = progress.reusedCount > 0
                ? localized("Updating your library…")
                : localized("Opening your library…")
        case .measuring:
            scanLabel = localized("Measuring your library…")
        case .updating:
            scanLabel = localized("Updating your library…")
        case .finishing:
            scanLabel = localized("Finishing up…")
        }
    }

    /// Keepers-style safety net: re-check the token shortly after a cached
    /// report paints; if the library changed meanwhile, refresh incrementally.
    private func revalidateCacheInBackground(
        token: String,
        generation: Int,
        tokens: any LibraryChangeTokens,
        cache: ScanCacheStore
    ) {
        let delay = cacheRevalidationDelayNanoseconds
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, generation == self.scanGeneration,
                  self.phase == .report, !self.isCommitting,
                  !self.isCompressingAny, self.stagedItems.isEmpty,
                  self.replaceMarks.isEmpty else { return }
            if !tokens.isUnchanged(since: token) {
                await self.performScan(useCache: false)
            }
        }
    }

    // MARK: - Walk

    /// Walk membership: items the current preset is estimated to shrink,
    /// plus unedited Live Photos, which shrink once a stage variant is chosen.
    public func isWalkMember(_ asset: AssetSnapshot) -> Bool {
        guard asset.knownByteSize != nil else { return false }
        if asset.kind == .livePhoto { return !asset.hasAdjustments }
        return SavingsEstimator.isEstimatedToShrink(asset, preset: preset, overrides: encodingOverrides)
    }

    /// The queue, largest-first, narrowed by the kind chips.
    public var walkAssets: [AssetSnapshot] {
        let walk = (report?.assets ?? []).filter { isWalkMember($0) }
        guard let kindFilter else { return walk }
        return walk.filter { $0.kind == kindFilter }
    }

    public func toggleKindFilter(_ kind: MediaKind) {
        kindFilter = kindFilter == kind ? nil : kind
    }

    /// What the item list shows: the walk minus kept items unless "Show kept"
    /// reveals them.
    public var listedAssets: [AssetSnapshot] {
        let walk = walkAssets
        if showsKept { return walk }
        return walk.filter { !keptIdentifiers.contains($0.localIdentifier) }
    }

    public func isKept(_ asset: AssetSnapshot) -> Bool {
        keptIdentifiers.contains(asset.localIdentifier)
    }

    public func isReplaceMarked(_ asset: AssetSnapshot) -> Bool {
        replaceMarks.contains(asset.localIdentifier)
    }

    public func isDecided(_ asset: AssetSnapshot) -> Bool {
        isKept(asset) || isReplaceMarked(asset)
    }

    public func failureReason(for asset: AssetSnapshot) -> String? {
        itemFailures[asset.localIdentifier]
    }

    public func isCompressing(_ asset: AssetSnapshot) -> Bool {
        compressingIDs.contains(asset.localIdentifier)
    }

    /// A verified copy is staged and the user has not decided its fate yet.
    /// The list shows these items as "To verify".
    public func isPendingVerification(_ asset: AssetSnapshot) -> Bool {
        let id = asset.localIdentifier
        guard !compressingIDs.contains(id),
              stagedItems[id] != nil,
              !keptIdentifiers.contains(id),
              !replaceMarks.contains(id),
              itemFailures[id] == nil else { return false }
        return true
    }

    /// Decision map for tests and views: keeps and Replace marks together.
    public var decisions: [String: ReviewDecision] {
        var result: [String: ReviewDecision] = [:]
        for id in keptIdentifiers { result[id] = .keep }
        for id in replaceMarks { result[id] = .replace }
        return result
    }

    // MARK: - Focus

    /// The focused walk item; falls back to the first walk item that is not
    /// kept or failed.
    public var focusedAsset: AssetSnapshot? {
        let assets = report?.assets ?? []
        if let id = focusedIdentifier, let match = assets.first(where: { $0.localIdentifier == id }),
           isWalkMember(match) {
            return match
        }
        let walk = walkAssets
        return walk.first(where: {
            !keptIdentifiers.contains($0.localIdentifier) && itemFailures[$0.localIdentifier] == nil
        }) ?? walk.first
    }

    public func focus(on asset: AssetSnapshot) {
        guard phase == .report else { return }
        guard focusedIdentifier != asset.localIdentifier else { return }
        if !fastMode { cancelInFlightEncode() }
        focusedIdentifier = asset.localIdentifier
        restoreStagedStateForFocus()
    }

    public func focusNext() {
        moveFocus(by: 1)
    }

    public func focusPrevious() {
        moveFocus(by: -1)
    }

    /// Items focus can land on: unkept, unfailed walk members.
    private func navigableWalk() -> [AssetSnapshot] {
        walkAssets.filter {
            !keptIdentifiers.contains($0.localIdentifier) && itemFailures[$0.localIdentifier] == nil
        }
    }

    private func moveFocus(by delta: Int) {
        guard phase == .report, report != nil else { return }
        let navigable = navigableWalk()
        guard !navigable.isEmpty else { return }
        let currentID = focusedAsset?.localIdentifier
        if let currentID, let index = navigable.firstIndex(where: { $0.localIdentifier == currentID }) {
            let target = navigable[min(max(index + delta, 0), navigable.count - 1)]
            if focusedIdentifier != target.localIdentifier { focus(on: target) }
            return
        }
        // The focused item is kept or failed: step to the nearest navigable
        // item in that direction, else the edge of the walk.
        let walk = walkAssets
        if let currentID, let raw = walk.firstIndex(where: { $0.localIdentifier == currentID }) {
            let slice = delta > 0 ? Array(walk[(raw + 1)...]) : Array(walk[..<raw].reversed())
            if let next = slice.first(where: { item in
                navigable.contains { $0.localIdentifier == item.localIdentifier }
            }) {
                focus(on: next)
                return
            }
        }
        focus(on: navigable[delta > 0 ? 0 : navigable.count - 1])
    }

    /// After Keep or Replace on `id`, focus the next undecided walk item;
    /// when none is left, stay on the current item.
    private func advanceToNextUndecided(from id: String) {
        let walk = walkAssets
        guard let index = walk.firstIndex(where: { $0.localIdentifier == id }) else { return }
        let ordered = Array(walk[(index + 1)...]) + Array(walk[..<index])
        if let next = ordered.first(where: {
            !keptIdentifiers.contains($0.localIdentifier)
                && !replaceMarks.contains($0.localIdentifier)
                && itemFailures[$0.localIdentifier] == nil
        }) {
            focus(on: next)
        }
    }

    private func restoreStagedStateForFocus() {
        guard let asset = focusedAsset else {
            focusedPreview = nil
            focusedPreviewFailure = nil
            return
        }
        let id = asset.localIdentifier
        focusedPreview = stagedItems[id]
        focusedPreviewFailure = itemFailures[id]
    }

    private func applySession(
        for report: ScanReport, saved: ReviewSession? = nil, fingerprint: String? = nil
    ) {
        sessionFingerprint = fingerprint ?? ReviewFingerprint.make(for: report.assets)
        if let saved {
            // Keeps are preset- and fingerprint-independent memory.
            keptIdentifiers = Set(saved.keptIdentifiers)
        }
        let known = Set(report.assets.map(\.localIdentifier))
        replaceMarks = replaceMarks.intersection(known)
        variants = variants.filter { known.contains($0.key) }
        itemFailures = itemFailures.filter { known.contains($0.key) }
        let currentIsWalkMember = focusedIdentifier.flatMap { id in
            report.assets.first(where: { $0.localIdentifier == id }).map { isWalkMember($0) }
        } ?? false
        if !currentIsWalkMember {
            // The first shrinkable item is focused when a scan finishes.
            focusedIdentifier = walkAssets.first(where: {
                !keptIdentifiers.contains($0.localIdentifier) && itemFailures[$0.localIdentifier] == nil
            })?.localIdentifier ?? walkAssets.first?.localIdentifier
        }
        restoreStagedStateForFocus()
        persistSession()
    }

    private func persistSession() {
        guard let sessionStore else { return }
        sessionStore.save(ReviewSession(
            fingerprint: sessionFingerprint ?? "",
            keptIdentifiers: keptIdentifiers.sorted()
        ))
    }

    /// A copy that came out no smaller than its original keeps the original
    /// and joins the persistent keep memory, so the item is not suggested
    /// again on later walks or scans.
    private func rememberNotSmaller(_ result: ItemRunResult, asset: AssetSnapshot) {
        guard result.failure == .notSmaller else { return }
        if keptIdentifiers.insert(asset.localIdentifier).inserted {
            persistSession()
        }
    }

    // MARK: - Stage: Compress

    public var focusedVariant: ReviewVariant? {
        focusedAsset.flatMap { variants[$0.localIdentifier] }
    }

    /// The focused item can be encoded now. Live Photos first need a stage
    /// variant (Convert to Still / Compress Live Photo) to plan their output.
    /// A cached copy encoded under the current settings needs no encoding;
    /// one from older settings can be re-encoded with Compress.
    public var canCompressFocused: Bool {
        guard phase == .report, let asset = focusedAsset else { return false }
        return canCompress(asset)
    }

    /// Whether an item can be encoded now. Fast mode queues several at once;
    /// an item already queued or encoding is not offered again.
    public func canCompress(_ asset: AssetSnapshot) -> Bool {
        guard phase == .report, !compressingIDs.contains(asset.localIdentifier),
              isWalkMember(asset) else { return false }
        if stagedGeneration[asset.localIdentifier] == settingsGeneration { return false }
        if asset.kind == .livePhoto {
            return variants[asset.localIdentifier]?.livePhotoAction != nil
        }
        return true
    }

    /// Encode the focused item into staging without touching the library, so
    /// the stage can show the real compressed result next to the original.
    public func compressFocused() async {
        guard phase == .report, let asset = focusedAsset else { return }
        guard canCompress(asset) else { return }
        enqueueCompression([asset.localIdentifier])
        await waitForCompression(asset.localIdentifier)
    }

    /// Encode (or re-encode after a variant change) the focused item into a
    /// fresh staging folder; the verified copy is cached per item afterwards.
    private func encodeFocused() async {
        guard let asset = focusedAsset else { return }
        guard !compressingIDs.contains(asset.localIdentifier) else { return }
        enqueueCompression([asset.localIdentifier])
        await waitForCompression(asset.localIdentifier)
    }

    /// Items a fast-mode bulk compress would encode now. Kept, failed,
    /// Replace-marked and already-staged items are skipped, and Live Photos
    /// still need their explicit stage action.
    private func compressAllTargets() -> [AssetSnapshot] {
        walkAssets.filter { asset in
            let id = asset.localIdentifier
            guard !keptIdentifiers.contains(id),
                  !replaceMarks.contains(id),
                  itemFailures[id] == nil,
                  !compressingIDs.contains(id) else { return false }
            if stagedGeneration[id] == settingsGeneration { return false }
            if asset.kind == .livePhoto {
                return variants[id]?.livePhotoAction != nil
            }
            return true
        }
    }

    public var canCompressAll: Bool {
        fastMode && phase == .report && !isCommitting && !compressAllTargets().isEmpty
    }

    /// Queue every remaining compressible walk item. Encoding stays one item
    /// at a time (hardware encoders are already saturated by one video), so
    /// the queue runs in the background while the user keeps reviewing.
    public func compressAll() {
        guard fastMode, phase == .report, !isCommitting else { return }
        let ids = compressAllTargets().map(\.localIdentifier)
        guard !ids.isEmpty else { return }
        enqueueCompression(ids)
    }

    private func enqueueCompression(_ ids: [String]) {
        var added = false
        for id in ids where !compressingIDs.contains(id) {
            compressingIDs.insert(id)
            compressionLabels[id] = localized("Compressing…")
            compressionQueue.append(id)
            added = true
        }
        guard added else { return }
        if compressionWorkerTask == nil {
            compressionWorkerTask = Task { [weak self] in
                await self?.runCompressionQueue()
            }
        }
    }

    private func runCompressionQueue() async {
        while !compressionQueue.isEmpty {
            let id = compressionQueue.removeFirst()
            if cancelledCompressionIDs.remove(id) != nil {
                compressingIDs.remove(id)
                compressionLabels.removeValue(forKey: id)
                resolveCompressionWaiters(id)
                continue
            }
            await runCompressionJob(id: id)
        }
        compressionWorkerTask = nil
    }

    private func waitForCompression(_ id: String) async {
        guard compressingIDs.contains(id) else { return }
        await withCheckedContinuation { continuation in
            compressionWaiters[id, default: []].append(continuation)
        }
    }

    private func resolveCompressionWaiters(_ id: String) {
        guard let waiters = compressionWaiters.removeValue(forKey: id) else { return }
        for waiter in waiters { waiter.resume() }
    }

    private func runCompressionJob(id: String) async {
        guard phase == .report,
              let asset = report?.assets.first(where: { $0.localIdentifier == id }) else {
            compressingIDs.remove(id)
            compressionLabels.removeValue(forKey: id)
            resolveCompressionWaiters(id)
            return
        }
        itemFailures.removeValue(forKey: id)
        // Compressing an item puts it back under review: its keep mark and any
        // earlier Replace mark no longer describe what is on the stage.
        if keptIdentifiers.remove(id) != nil { persistSession() }
        replaceMarks.remove(id)
        if focusedAsset?.localIdentifier == id { focusedPreviewFailure = nil }
        releaseStagedCopy(id, droppingMark: false)

        activeCompressionID = id
        compressionLabels[id] = localized("Compressing…")
        let encodeSettingsGeneration = settingsGeneration
        let preset = self.preset
        let overrides = self.encodingOverrides
        let photoFormat = self.photoFormat
        let variant = variants[id]
        let estimate = SavingsEstimator.estimatedSavings(
            for: asset, preset: preset, overrides: overrides, trimRange: variant?.trimRange
        ) ?? 0
        let runDirectory = services.stagingRoot
            .appendingPathComponent("Review-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        activeEncodeDirectory = runDirectory

        installExportProgressHandler(id: id)
        let pipeline = ReplacementPipeline(services: services)
        let livePhotoPlan = variant?.livePhotoAction.map {
            LivePhotoPlan(action: $0, stillFrameTime: variant?.livePhotoStillFrameTime)
        }
        let outcome = await pipeline.prepare(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: estimate, stagingDirectory: runDirectory,
            livePhotoPlan: livePhotoPlan, trimRange: variant?.trimRange
        )
        clearExportProgressHandler(id: id)
        finishCompressionJob(
            id: id, asset: asset, outcome: outcome, runDirectory: runDirectory,
            encodeSettingsGeneration: encodeSettingsGeneration
        )
    }

    private func installExportProgressHandler(id: String) {
        guard let reporter = services.exporter as? ExportProgressReporting else { return }
        reporter.setProgressHandler { [weak self] fraction in
            Task { @MainActor [weak self] in
                guard let self, self.activeCompressionID == id,
                      self.compressingIDs.contains(id) else { return }
                self.compressionLabels[id] = fraction > 0 && fraction < 1
                    ? localized("Downloading from iCloud…")
                    : localized("Compressing…")
            }
        }
    }

    private func clearExportProgressHandler(id: String) {
        guard activeCompressionID == id,
              let reporter = services.exporter as? ExportProgressReporting else { return }
        reporter.setProgressHandler(nil)
    }

    private func finishCompressionJob(
        id: String, asset: AssetSnapshot, outcome: PrepareOutcome,
        runDirectory: URL, encodeSettingsGeneration: Int
    ) {
        let cancelled = cancelledCompressionIDs.remove(id) != nil
        let stillFocused = focusedAsset?.localIdentifier == id
        activeCompressionID = nil
        activeEncodeDirectory = nil
        compressingIDs.remove(id)
        compressionLabels.removeValue(forKey: id)
        defer { resolveCompressionWaiters(id) }
        guard !cancelled, phase == .report, fastMode || stillFocused else {
            discardPreparedOutcome(outcome, runDirectory: runDirectory)
            restoreStagedStateForFocus()
            return
        }
        switch outcome {
        case .prepared(let item):
            stagedItems[id] = item
            stagedDirectories[id] = runDirectory
            stagedGeneration[id] = encodeSettingsGeneration
            if stillFocused {
                focusedPreview = item
                focusedPreviewFailure = nil
            }
        case .kept(let result):
            discardPreparedOutcome(outcome, runDirectory: runDirectory)
            itemFailures[id] = result.keptReason
            if stillFocused {
                focusedPreview = nil
                focusedPreviewFailure = result.keptReason
            }
            rememberNotSmaller(result, asset: asset)
        }
        restoreStagedStateForFocus()
        refreshHistory()
    }

    // MARK: - Stage: variants

    /// A regular video long enough to cut can be trimmed in the stage.
    public var canTrimFocusedAsset: Bool {
        guard phase == .report, !isCompressingFocused, let asset = focusedAsset,
              asset.kind == .video,
              TrimRange.isTrimmable(duration: asset.duration) else { return false }
        return true
    }

    /// Pick a shorter range for the focused video; its planned output is
    /// rewritten and re-encoded before the user decides.
    public func trimFocused(range: TrimRange) async {
        guard canTrimFocusedAsset, let asset = focusedAsset,
              range.resolved(forTotalDuration: asset.duration) != nil else { return }
        var variant = variants[asset.localIdentifier] ?? ReviewVariant()
        variant.trimRange = range
        variants[asset.localIdentifier] = variant
        await encodeFocused()
    }

    /// Unedited Live Photos get explicit Convert to Still / Compress Live
    /// Photo stage actions instead of a plain Compress.
    public var canChooseLivePhotoAction: Bool {
        guard phase == .report, !isCompressingFocused, let asset = focusedAsset,
              asset.kind == .livePhoto, !asset.hasAdjustments else { return false }
        return true
    }

    /// Choose how the focused Live Photo should shrink; the item is re-encoded
    /// with the chosen plan and the comparison updates before the user decides.
    public func chooseLivePhotoAction(_ action: LivePhotoAction, stillFrameTime: TimeInterval? = nil) async {
        guard canChooseLivePhotoAction, let asset = focusedAsset else { return }
        variants[asset.localIdentifier] = ReviewVariant(
            livePhotoAction: action, livePhotoStillFrameTime: stillFrameTime
        )
        await encodeFocused()
    }

    // MARK: - Stage: decisions

    /// Keep the original, with no encoding. Remembered persistently and logged
    /// immediately; any staged copy is discarded.
    public func keepFocused() {
        guard phase == .report, !isCompressingFocused, let asset = focusedAsset,
              isWalkMember(asset) else { return }
        let alreadyKept = keptIdentifiers.contains(asset.localIdentifier)
        releaseStagedCopy(asset.localIdentifier)
        replaceMarks.remove(asset.localIdentifier)
        keptIdentifiers.insert(asset.localIdentifier)
        persistSession()
        if !alreadyKept {
            _ = ReplacementPipeline(services: services).keepOriginal(asset: asset, preset: preset)
            refreshHistory()
        }
        advanceToNextUndecided(from: asset.localIdentifier)
        restoreStagedStateForFocus()
    }

    /// Return a kept item to the walk. Nothing to discard: it was never encoded.
    public func unkeep(_ asset: AssetSnapshot) {
        guard phase == .report, !isCompressingFocused,
              keptIdentifiers.contains(asset.localIdentifier) else { return }
        keptIdentifiers.remove(asset.localIdentifier)
        itemFailures.removeValue(forKey: asset.localIdentifier)
        persistSession()
        if isWalkMember(asset) {
            focus(on: asset)
        }
        restoreStagedStateForFocus()
    }

    /// Replace is enabled only once a verified compressed copy exists.
    public var canReplaceFocused: Bool {
        guard phase == .report, !isCompressingFocused,
              photosReplacementBlockedReason == nil, let asset = focusedAsset,
              isWalkMember(asset), !isKept(asset) else { return false }
        return focusedPreview?.asset.localIdentifier == asset.localIdentifier
    }

    /// Mark the focused item for replacement at the next commit. Its verified
    /// copy stays staged until then, so revisiting shows the comparison.
    public func markFocusedForReplacement() {
        guard canReplaceFocused, let asset = focusedAsset,
              let item = focusedPreview, item.asset.localIdentifier == asset.localIdentifier else { return }
        replaceMarks.insert(asset.localIdentifier)
        itemFailures.removeValue(forKey: asset.localIdentifier)
        advanceToNextUndecided(from: asset.localIdentifier)
        restoreStagedStateForFocus()
    }

    // MARK: - Commit as checkpoint

    /// Verified copies waiting for the next commit, in report order. Fast
    /// mode treats every staged copy still under review as waiting, so one
    /// Replace click moves all compressed originals without per-item marks.
    public var markedReplacementItems: [PreparedItem] {
        (report?.assets ?? []).compactMap { asset in
            let id = asset.localIdentifier
            guard replaceMarks.contains(id) || (fastMode && isPendingVerification(asset)) else {
                return nil
            }
            return stagedItems[id]
        }
    }

    public var markedReplacementCount: Int {
        markedReplacementItems.count
    }

    public var markedReplacementSavedBytes: Int64 {
        markedReplacementItems.reduce(Int64(0)) { $0 + $1.savedBytes }
    }

    public var markedEditedCount: Int {
        markedReplacementItems.filter { $0.asset.hasAdjustments }.count
    }

    public var canCommitReplacements: Bool {
        guard phase == .report, !isCompressingAny,
              photosReplacementBlockedReason == nil else { return false }
        return !markedReplacementItems.isEmpty
    }

    /// Items marked Replace that carry edits; the disclosure lists them.
    public var editedDisclosureItems: [AssetSnapshot] {
        markedReplacementItems.map(\.asset).filter(\.hasAdjustments)
    }

    /// Commit the marked items. Edited items stop for one disclosure first;
    /// undecided items are untouched.
    public func requestCommit() async {
        guard canCommitReplacements else { return }
        if markedEditedCount > 0 {
            editedDisclosurePresented = true
            return
        }
        await commitReplacements()
    }

    public func confirmEditedDisclosureAndCommit() async {
        guard editedDisclosurePresented else { return }
        editedDisclosurePresented = false
        await commitReplacements()
    }

    public func cancelEditedDisclosure() {
        editedDisclosurePresented = false
    }

    /// Stop after the item currently in flight; the remaining marked items
    /// keep their staged copies and marks for a later commit.
    public func stopCommit() {
        guard phase == .compressing else { return }
        stopRequested = true
        isStopping = true
    }

    /// Stop encoding the focused item; the stage returns to the original.
    public func stopFocusedCompression() {
        guard phase == .report, let id = focusedAsset?.localIdentifier,
              compressingIDs.contains(id) else { return }
        cancelCompression(ids: [id])
        restoreStagedStateForFocus()
    }

    /// Stop every queued and in-flight compression.
    public func stopAllCompressions() {
        guard phase == .report, !compressingIDs.isEmpty else { return }
        cancelCompression(ids: Array(compressingIDs))
        restoreStagedStateForFocus()
    }

    private func cancelCompression(ids: [String]) {
        let targets = ids.filter { compressingIDs.contains($0) }
        guard !targets.isEmpty else { return }
        let targetSet = Set(targets)
        for id in targetSet {
            compressingIDs.remove(id)
            compressionLabels.removeValue(forKey: id)
            if id == activeCompressionID {
                cancelledCompressionIDs.insert(id)
            } else {
                compressionQueue.removeAll { $0 == id }
                resolveCompressionWaiters(id)
            }
        }
        if let active = activeCompressionID, targetSet.contains(active),
           let reporter = services.exporter as? ExportProgressReporting {
            reporter.setProgressHandler(nil)
        }
    }

    public func dismissCommitNotice() {
        lastCommit = nil
    }

    private func commitReplacements() async {
        guard phase == .report, !isCommitting, !isCompressingAny,
              photosReplacementBlockedReason == nil else { return }
        let items = markedReplacementItems
        guard !items.isEmpty else { return }
        isCommitting = true
        stopRequested = false
        isStopping = false
        editedDisclosurePresented = false
        cancelInFlightEncode()
        let total = items.count
        var results: [ItemRunResult] = []
        let pipeline = ReplacementPipeline(services: services)
        run = RunProgress(total: total, completed: 0, current: items.first?.asset, results: [], summary: nil)
        phase = .compressing
        for (index, item) in items.enumerated() {
            if stopRequested || Task.isCancelled { break }
            let id = item.asset.localIdentifier
            run = RunProgress(total: total, completed: index, current: item.asset, results: results, summary: nil)
            let result = await pipeline.replace(prepared: item)
            results.append(result)
            if let directory = stagedDirectories[id] {
                try? FileManager.default.removeItem(at: directory)
            }
            stagedItems.removeValue(forKey: id)
            stagedDirectories.removeValue(forKey: id)
            stagedGeneration.removeValue(forKey: id)
            variants.removeValue(forKey: id)
            replaceMarks.remove(id)
            itemFailures.removeValue(forKey: id)
            switch result.outcome {
            case .replaced(let copyIdentifier, let copyBytes):
                applyCommittedReplacement(item: item, copyIdentifier: copyIdentifier, copyBytes: copyBytes)
            case .kept(let reason):
                itemFailures[id] = reason
                if result.failure == .notSmaller { rememberNotSmaller(result, asset: item.asset) }
            }
            run = RunProgress(total: total, completed: index + 1, current: nil, results: results, summary: nil)
        }
        let replaced = results.filter(\.isReplaced)
        let freed = replaced.reduce(Int64(0)) { $0 + $1.savedBytes }
        run = nil
        isCommitting = false
        isStopping = false
        stopRequested = false
        phase = .report
        refreshHistory()
        if !replaced.isEmpty {
            lastCommit = CommitSummary(
                replacedCount: replaced.count,
                freedBytes: freed,
                failedCount: results.count - replaced.count
            )
        }
        moveFocusAfterCommit()
        persistSession()
    }

    /// After the run: report snapshots become the new copies, the committed
    /// items are kept persistently so future scans do not re-propose them, and
    /// focus moves to the next undecided item.
    private func applyCommittedReplacement(
        item: PreparedItem, copyIdentifier: String, copyBytes: Int64
    ) {
        guard let report else { return }
        let oldID = item.asset.localIdentifier
        let outputKind = item.resolvedOutputKind
        var replacement = item.asset
        replacement.localIdentifier = copyIdentifier
        replacement.byteSize = copyBytes
        replacement.uniformTypeIdentifier = item.copyTypeIdentifier
        replacement.hasAdjustments = false
        replacement.isLivePhoto = outputKind == .livePhoto
        replacement.isVideo = outputKind == .video
        if let copyFacts = item.copyFacts {
            replacement.pixelWidth = copyFacts.pixelWidth
            replacement.pixelHeight = copyFacts.pixelHeight
            if copyFacts.duration > 0 { replacement.duration = copyFacts.duration }
        }
        replacement.isFavorite = item.metadata.isFavorite
        replacement.isHidden = item.metadata.isHidden
        replacement.modificationDate = Date()
        let updated = report.assets.map { $0.localIdentifier == oldID ? replacement : $0 }
        self.report = ScanReport(assets: updated)
        if focusedIdentifier == oldID { focusedIdentifier = nil }
        keptIdentifiers.insert(copyIdentifier)
        sessionFingerprint = nil
    }

    private func moveFocusAfterCommit() {
        cancelInFlightEncode()
        let old = focusedIdentifier
        let undecided = walkAssets.filter {
            !keptIdentifiers.contains($0.localIdentifier)
                && !replaceMarks.contains($0.localIdentifier)
                && itemFailures[$0.localIdentifier] == nil
        }
        if let old, undecided.contains(where: { $0.localIdentifier == old }) {
            focusedIdentifier = old
        } else if let next = undecided.first {
            focusedIdentifier = next.localIdentifier
        } else {
            focusedIdentifier = nil
        }
        restoreStagedStateForFocus()
    }

    // MARK: - Staged copies

    private func releaseStagedCopy(_ id: String, droppingMark: Bool = true) {
        if let directory = stagedDirectories[id] {
            try? FileManager.default.removeItem(at: directory)
        } else if let item = stagedItems[id] {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        stagedDirectories.removeValue(forKey: id)
        stagedItems.removeValue(forKey: id)
        stagedGeneration.removeValue(forKey: id)
        if droppingMark { replaceMarks.remove(id) }
        if focusedAsset?.localIdentifier == id {
            focusedPreview = stagedItems[id]
        }
    }

    private func releaseAllStagedCopies() {
        for (_, directory) in stagedDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        for (_, item) in stagedItems where stagedDirectories[item.asset.localIdentifier] == nil {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        stagedItems = [:]
        stagedDirectories = [:]
        stagedGeneration = [:]
        focusedPreview = nil
    }

    private func cancelInFlightEncode() {
        guard !compressingIDs.isEmpty else { return }
        cancelCompression(ids: Array(compressingIDs))
    }

    private func discardPreparedOutcome(_ outcome: PrepareOutcome, runDirectory: URL) {
        if case .prepared(let item) = outcome {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        try? FileManager.default.removeItem(at: runDirectory)
        if activeEncodeDirectory == runDirectory {
            activeEncodeDirectory = nil
        }
    }

    // MARK: - Comparison window

    /// Full screen only opens when there is a comparison to show.
    public var canOpenFullScreenComparison: Bool {
        phase == .report && focusedPreview != nil
    }

    public func openFullScreenComparison() {
        guard canOpenFullScreenComparison else { return }
        fullScreenPresented = true
    }

    public func toggleFullScreenComparison() {
        if fullScreenPresented {
            closeFullScreenComparison()
        } else {
            openFullScreenComparison()
        }
    }

    public func closeFullScreenComparison() {
        fullScreenPresented = false
    }

    // MARK: - Deletion

    public var deletionCandidateBytes: Int64 {
        pendingDeletion.reduce(Int64(0)) { $0 + max(0, $1.knownByteSize ?? 0) }
    }

    /// Ask before removing items. Photos items go to Recently Deleted through
    /// PhotoKit; folder files go to the Trash. Nothing is removed until
    /// `confirmDeletion()` runs.
    public func requestDeletion(of assets: [AssetSnapshot]) {
        guard phase == .report, report != nil, !isDeleting, !assets.isEmpty else { return }
        let known = Set(report?.assets.map(\.localIdentifier) ?? [])
        var seen = Set<String>()
        let unique = assets.filter {
            known.contains($0.localIdentifier) && seen.insert($0.localIdentifier).inserted
        }
        guard !unique.isEmpty else { return }
        deletionFailureMessage = nil
        pendingDeletion = unique
        deletionConfirmationPresented = true
    }

    public func requestDeletion(of asset: AssetSnapshot) {
        requestDeletion(of: [asset])
    }

    public func cancelDeletion() {
        deletionConfirmationPresented = false
        pendingDeletion = []
    }

    /// Perform the confirmed deletion, record deleted items in history, remove
    /// them from the report, and surface any per-item or batch failure.
    public func confirmDeletion() async {
        guard !isDeleting, phase == .report, report != nil, !pendingDeletion.isEmpty,
              !isCompressingAny else { return }
        let items = pendingDeletion
        deletionConfirmationPresented = false
        deletionFailureMessage = nil
        isDeleting = true
        defer {
            isDeleting = false
            pendingDeletion = []
        }
        let outcome: DeletionOutcome
        do {
            outcome = try await services.photos.deleteOriginals(items.map(\.localIdentifier))
        } catch {
            deletionFailureMessage = localized("Nothing was deleted. %@", Self.describe(error))
            return
        }
        let deletedSet = Set(outcome.deleted)
        if !deletedSet.isEmpty {
            recordDeletedHistory(items.filter { deletedSet.contains($0.localIdentifier) })
            applyDeleted(deletedSet)
            refreshHistory()
        }
        if !outcome.failed.isEmpty {
            let first = items.first { outcome.failed[$0.localIdentifier] != nil }
            let detail = first.flatMap { outcome.failed[$0.localIdentifier] }
                ?? localized("The item couldn't be removed.")
            if deletedSet.isEmpty {
                deletionFailureMessage = localized("Nothing was deleted. %@", detail)
            } else {
                deletionFailureMessage = localized(
                    "%d of %d items couldn't be deleted. %@",
                    outcome.failed.count, items.count, detail
                )
            }
        } else if deletedSet.isEmpty {
            deletionFailureMessage = localized("Nothing was deleted.")
        }
    }

    public func dismissDeletionFailure() {
        deletionFailureMessage = nil
    }

    private func recordDeletedHistory(_ assets: [AssetSnapshot]) {
        let reason = sourceIsFolder
            ? localized("Moved to the Trash.")
            : localized("Moved to Recently Deleted.")
        for asset in assets {
            let entry = HistoryEntry(
                assetIdentifier: asset.localIdentifier,
                kind: asset.kind.rawValue,
                preset: preset.rawValue,
                sourceBytes: asset.knownByteSize ?? 0,
                resultBytes: 0,
                outcome: .deleted,
                reason: reason,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                duration: asset.duration,
                creationDate: asset.creationDate,
                sourceWasFolder: sourceIsFolder ? true : nil
            )
            try? services.history.append(entry)
        }
    }

    private func applyDeleted(_ identifiers: Set<String>) {
        guard let report else { return }
        for id in identifiers {
            releaseStagedCopy(id)
        }
        let remaining = report.assets.filter { !identifiers.contains($0.localIdentifier) }
        self.report = ScanReport(assets: remaining)
        keptIdentifiers.subtract(identifiers)
        replaceMarks.subtract(identifiers)
        itemFailures = itemFailures.filter { !identifiers.contains($0.key) }
        variants = variants.filter { !identifiers.contains($0.key) }
        if let focused = focusedIdentifier,
           identifiers.contains(focused) || !remaining.contains(where: { $0.localIdentifier == focused }) {
            focusedIdentifier = remaining.first(where: {
                isWalkMember($0) && !keptIdentifiers.contains($0.localIdentifier)
            })?.localIdentifier
        }
        restoreStagedStateForFocus()
        sessionFingerprint = nil
        persistSession()
    }

    private static func describe(_ error: Error) -> String {
        if let replacement = error as? ReplacementError { return replacement.readableReason }
        return error.localizedDescription
    }

    // MARK: - History and undo

    public var historyTotals: HistoryTotals {
        HistoryTotals.compute(historyEntries)
    }

    public var undoneRecordIDs: Set<String> {
        Set(historyEntries.compactMap { entry in
            entry.outcome == .undone ? entry.undoneRecordID : nil
        })
    }

    public func canUndo(_ entry: HistoryEntry) -> Bool {
        guard services.undoer != nil,
              entry.outcome == .replaced,
              let undo = entry.undo,
              !undoneRecordIDs.contains(entry.id),
              FileManager.default.fileExists(atPath: undo.backupPath) else { return false }
        return true
    }

    private var lastUndoableEntry: HistoryEntry? {
        historyEntries.reversed().first { canUndo($0) }
    }

    public var canUndoLastReplacement: Bool {
        guard phase != .compressing, undoingRecordID == nil else { return false }
        return lastUndoableEntry != nil
    }

    public func undoLastReplacement() async {
        refreshHistory()
        guard let entry = lastUndoableEntry else { return }
        await undo(entry: entry)
    }

    /// Restore a replaced original from its backup and remove the compressed
    /// copy. Appends an `.undone` record; the log stays append-only.
    public func undo(entry: HistoryEntry) async {
        guard undoingRecordID == nil, canUndo(entry), let undoer = services.undoer else { return }
        undoingRecordID = entry.id
        undoMessage = nil
        defer { undoingRecordID = nil }

        let outcome = await undoer.undo(entry)
        switch outcome {
        case .restored(let restoredIdentifier):
            let undoEntry = HistoryEntry(
                assetIdentifier: entry.assetIdentifier,
                kind: entry.kind,
                preset: entry.preset,
                sourceBytes: entry.resultBytes,
                resultBytes: entry.sourceBytes,
                outcome: .undone,
                reason: localized("Original restored."),
                copyIdentifier: restoredIdentifier,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                duration: entry.duration,
                creationDate: entry.creationDate,
                undoneRecordID: entry.id,
                sourceWasFolder: entry.sourceWasFolder
            )
            do {
                try services.history.append(undoEntry)
            } catch {
                undoMessage = localized("The original was restored, but the history file couldn't be updated.")
            }
            if let backup = entry.undo?.backupPath {
                services.backupStore.remove(backupPath: backup)
            }
            refreshHistory()
        case .failed(let message):
            undoMessage = message
        }
    }

    public func showHistory() {
        undoMessage = nil
        refreshHistory()
        historyPresented = true
    }

    public func dismissHistory() {
        historyPresented = false
    }

    public func refreshHistory() {
        do {
            historyEntries = try services.history.entries()
            historyLoadError = nil
        } catch {
            historyEntries = []
            historyLoadError = localized("Shrinkers couldn't read its history file.")
        }
    }
}
