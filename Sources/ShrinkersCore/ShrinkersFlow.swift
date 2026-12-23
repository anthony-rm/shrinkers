import Foundation

/// How many of a media kind's selectable items are currently in the queue.
public enum KindSelectionState: Equatable, Sendable {
    case unavailable
    case none
    case partial
    case all
}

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

/// Onboarding → scanning → report → compressing → preview → summary.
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
        case preview
        case summary
    }

    @Published public private(set) var phase: Phase = .onboarding
    @Published public private(set) var authorization: LibraryAccessStatus = .notDetermined
    @Published public private(set) var report: ScanReport?
    @Published public private(set) var scanLabel: String = ""
    @Published public private(set) var scanProgress: ScanProgress?
    @Published public private(set) var scanFailureMessage: String?
    /// nil for the Photos library; the folder name for a plain-folder source.
    @Published public private(set) var sourceName: String?
    @Published public var preset: Preset = .keep4K {
        didSet { if oldValue != preset { invalidateFocusedPreviewForSettings() } }
    }
    @Published public var photoFormat: PhotoOutputFormat = .matchOriginal {
        didSet { if oldValue != photoFormat { invalidateFocusedPreviewForSettings() } }
    }
    /// Optional auto-select cutoff; nil (the default) selects nothing
    /// implicitly, so the user opts every item in explicitly.
    @Published public var threshold: Int64?

    /// Power-user tuning; average users only touch the preset.
    @Published public var encodingOverrides: EncodingOverrides = .none {
        didSet {
            if oldValue != encodingOverrides {
                persistSettings()
                invalidateFocusedPreviewForSettings()
            }
        }
    }
    /// Power-user shortcut: skip the preview and replace immediately.
    @Published public var autoReplaceAfterCompression = false {
        didSet { if oldValue != autoReplaceAfterCompression { persistSettings() } }
    }
    /// How many items the preparation stage compresses at once (1...4).
    @Published public var maxConcurrentCompressions = 1 {
        didSet {
            let clamped = CompressionSettings.clampConcurrency(maxConcurrentCompressions)
            if clamped != maxConcurrentCompressions {
                maxConcurrentCompressions = clamped
                return
            }
            if oldValue != maxConcurrentCompressions { persistSettings() }
        }
    }
    @Published public var settingsPresented = false

    /// A verified copy representing the focused item's compressed result,
    /// staged only on disk for the main-window comparison. Never in Photos
    /// until the user presses Replace Original.
    @Published public private(set) var focusedPreview: PreparedItem?
    @Published public private(set) var isPreparingFocusedPreview = false
    @Published public private(set) var isApplyingFocusedReplacement = false
    /// Why the compressed preview or its replacement was kept; shown in the stage.
    @Published public private(set) var focusedPreviewFailure: String?
    /// The result of the last main-window replacement, for the "Saved" line.
    @Published public private(set) var lastReplacedFocusedItem: ItemRunResult?

    @Published public private(set) var decisions: [String: ReviewDecision] = [:]
    /// The item shown in the main-window preview stage.
    @Published public private(set) var focusedIdentifier: String?

    @Published public private(set) var run: RunProgress?
    @Published public private(set) var isStopping = false
    @Published public var editedDisclosurePresented = false
    @Published public private(set) var pendingDeletion: [AssetSnapshot] = []
    @Published public var deletionConfirmationPresented = false
    @Published public private(set) var isDeleting = false
    @Published public var deletionFailureMessage: String?

    @Published public private(set) var previewQueue: [PreparedItem] = []
    @Published public private(set) var previewIndex = 0
    /// Which item the preview UI is inspecting; starts at `previewIndex` and
    /// can move over the remaining queue without deciding them.
    @Published public private(set) var previewViewedIndex = 0
    /// Keepers-style full-window inspection overlay (opened with Enter).
    @Published public var previewFullscreen = false
    @Published public private(set) var isApplyingPreviewDecision = false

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
    private let preparedRunStore: PreparedRunStore?
    private let tokens: (any LibraryChangeTokens)?
    private let scanCache: ScanCacheStore?
    private let cacheRevalidationDelayNanoseconds: UInt64
    private var scanGeneration = 0
    private var sessionFingerprint: String?
    private var isRunningQueue = false
    private var stopRequested = false
    private var previewResults: [ItemRunResult] = []
    private var previewPlannedCount = 0
    private var activeRunDirectory: URL?
    private var focusedPreviewRunDirectory: URL?
    private var focusedPreviewGeneration = 0
    private var editedDisclosureAction: EditedDisclosureAction?

    private enum EditedDisclosureAction: Equatable {
        case queue
        case focusedReplacement
    }

    public init(
        access: LibraryAccess,
        loader: LibraryLoader,
        services: ReplacementServices = .disabled(),
        sessionStore: ReviewSessionStore? = nil,
        settingsStore: CompressionSettingsStore? = nil,
        preparedRunStore: PreparedRunStore? = nil,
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
        self.preparedRunStore = preparedRunStore
        self.capabilities = capabilities
        self.tokens = tokens
        self.scanCache = scanCache
        self.cacheRevalidationDelayNanoseconds = cacheRevalidationDelayNanoseconds
        if let settings = settingsStore?.load() {
            self.encodingOverrides = settings.overrides
            self.autoReplaceAfterCompression = settings.autoReplaceAfterCompression
            self.maxConcurrentCompressions = CompressionSettings.clampConcurrency(
                settings.maxConcurrentCompressions
            )
        }
    }

    // MARK: - Settings

    private func persistSettings() {
        guard let settingsStore else { return }
        settingsStore.save(CompressionSettings(
            overrides: encodingOverrides,
            autoReplaceAfterCompression: autoReplaceAfterCompression,
            maxConcurrentCompressions: maxConcurrentCompressions
        ))
    }

    public func resetCompressionSettings() {
        encodingOverrides = .none
        autoReplaceAfterCompression = false
        maxConcurrentCompressions = 1
    }

    // MARK: - Scan

    public var estimate: PresetEstimate? {
        report?.estimate(for: preset, overrides: encodingOverrides)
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
        guard status == .granted else { return }
        await performScan()
    }

    /// Already-authorized relaunch (and `--demo`) scans without a prompt;
    /// a failed scan stays put so the onboarding view can show why.
    public func resumeIfPossible() async {
        let status = await access.currentStatus()
        authorization = status
        guard status == .granted, phase == .onboarding, scanFailureMessage == nil else { return }
        if restorePreparedRun() { return }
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
        discardPreviewStaging()
        self.access = access
        self.loader = loader
        self.services = services
        self.sessionStore = nil
        self.sourceName = sourceName
        report = nil
        run = nil
        decisions = [:]
        sessionFingerprint = nil
        focusedIdentifier = nil
        scanFailureMessage = nil
        editedDisclosurePresented = false
        undoMessage = nil
        let status = await access.currentStatus()
        authorization = status
        guard status == .granted else {
            phase = .onboarding
            return
        }
        await performScan()
    }

    public func rescan() async {
        guard authorization == .granted, !isApplyingFocusedReplacement else { return }
        invalidateFocusedPreview()
        if phase == .summary || phase == .compressing || phase == .preview {
            discardPreviewStaging()
            run = nil
            decisions = [:]
            sessionFingerprint = nil
        }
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
        invalidateFocusedPreview()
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
                  self.phase == .report, !self.isRunningQueue,
                  !self.isPreparingFocusedPreview, self.focusedPreview == nil,
                  !self.isApplyingFocusedReplacement else { return }
            if !tokens.isUnchanged(since: token) {
                await self.performScan(useCache: false)
            }
        }
    }

    // MARK: - Selection

    /// Live Photos, unknown sizes and items the current settings are not
    /// expected to shrink can never enter the queue.
    public func isSelectable(_ asset: AssetSnapshot) -> Bool {
        asset.kind != .livePhoto
            && asset.knownByteSize != nil
            && SavingsEstimator.isEstimatedToShrink(asset, preset: preset, overrides: encodingOverrides)
    }

    public func isSelected(_ asset: AssetSnapshot) -> Bool {
        guard isSelectable(asset) else { return false }
        switch decisions[asset.localIdentifier] {
        case .compress: return true
        case .keep: return false
        case nil:
            guard let threshold else { return false }
            return (asset.knownByteSize ?? 0) >= threshold
        }
    }

    public var selectedItems: [AssetSnapshot] {
        report?.assets.filter { isSelected($0) } ?? []
    }

    public var selectedIdentifiers: [String] {
        selectedItems.map(\.localIdentifier)
    }

    public var selectedEstimatedSavings: Int64 {
        selectedItems.reduce(Int64(0)) { sum, asset in
            sum + (SavingsEstimator.estimatedSavings(
                for: asset, preset: preset, overrides: encodingOverrides
            ) ?? 0)
        }
    }

    public var editedSelectedCount: Int {
        selectedItems.filter(\.hasAdjustments).count
    }

    public func toggleDecision(for asset: AssetSnapshot) {
        guard isSelectable(asset) else { return }
        setDecision(isSelected(asset) ? .keep : .compress, for: asset)
    }

    public func setDecision(_ decision: ReviewDecision, for asset: AssetSnapshot) {
        guard isSelectable(asset) else { return }
        decisions[asset.localIdentifier] = decision
        persistSession()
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

    public func requestDeletionOfSelected() {
        requestDeletion(of: selectedItems)
    }

    public func cancelDeletion() {
        deletionConfirmationPresented = false
        pendingDeletion = []
    }

    /// Perform the confirmed deletion, record deleted items in history, remove
    /// them from the report, and surface any per-item or batch failure.
    public func confirmDeletion() async {
        guard !isDeleting, phase == .report, report != nil, !pendingDeletion.isEmpty,
              !isApplyingFocusedReplacement else { return }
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
        if let preview = focusedPreview, identifiers.contains(preview.asset.localIdentifier) {
            invalidateFocusedPreview()
        }
        if let last = lastReplacedFocusedItem, identifiers.contains(last.asset.localIdentifier) {
            lastReplacedFocusedItem = nil
        }
        let remaining = report.assets.filter { !identifiers.contains($0.localIdentifier) }
        self.report = ScanReport(assets: remaining)
        decisions = decisions.filter { !identifiers.contains($0.key) }
        if let focused = focusedIdentifier,
           identifiers.contains(focused) || !remaining.contains(where: { $0.localIdentifier == focused }) {
            focusedIdentifier = remaining.first?.localIdentifier
        }
        sessionFingerprint = nil
        persistSession()
    }

    private static func describe(_ error: Error) -> String {
        if let replacement = error as? ReplacementError { return replacement.readableReason }
        return error.localizedDescription
    }

    // MARK: - Bulk selection

    /// Select every item the current preset can compress. Non-selectable items
    /// (Live Photos, unknown sizes, skipped media) are left untouched.
    public func selectAll() {
        applyBulk(selectableAssets) { _ in .compress }
    }

    /// Keep everything. Explicit `.keep` entries are needed because the
    /// threshold default would otherwise re-select large items.
    public func deselectAll() {
        applyBulk(selectableAssets) { _ in .keep }
    }

    /// Flip every selectable item's state relative to what is selected now.
    public func invertSelection() {
        applyBulk(selectableAssets) { isSelected($0) ? .keep : .compress }
    }

    public func selectionState(for kind: MediaKind) -> KindSelectionState {
        let items = selectableAssets.filter { $0.kind == kind }
        guard !items.isEmpty else { return .unavailable }
        let selected = items.reduce(0) { $0 + (isSelected($1) ? 1 : 0) }
        if selected == 0 { return .none }
        if selected == items.count { return .all }
        return .partial
    }

    /// Clicking a category card: all selected -> deselect that kind; otherwise
    /// select every selectable item of that kind.
    public func toggleSelection(of kind: MediaKind) {
        let items = selectableAssets.filter { $0.kind == kind }
        guard !items.isEmpty else { return }
        let allSelected = items.allSatisfy { isSelected($0) }
        let target: ReviewDecision = allSelected ? .keep : .compress
        applyBulk(items) { _ in target }
    }

    private var selectableAssets: [AssetSnapshot] {
        (report?.assets ?? []).filter { isSelectable($0) }
    }

    private func applyBulk(_ assets: [AssetSnapshot], _ decision: (AssetSnapshot) -> ReviewDecision) {
        guard !assets.isEmpty else { return }
        var updated = decisions
        for asset in assets where isSelectable(asset) {
            updated[asset.localIdentifier] = decision(asset)
        }
        decisions = updated
        persistSession()
    }

    // MARK: - Main-window preview focus

    /// Largest remaining item by default; follows row clicks in the review list.
    public var focusedAsset: AssetSnapshot? {
        let assets = report?.assets ?? []
        guard !assets.isEmpty else { return nil }
        if let focusedIdentifier,
           let match = assets.first(where: { $0.localIdentifier == focusedIdentifier }) {
            return match
        }
        return assets.first
    }

    public func focus(on asset: AssetSnapshot) {
        guard !isApplyingFocusedReplacement else { return }
        guard focusedIdentifier != asset.localIdentifier else { return }
        invalidateFocusedPreview()
        focusedIdentifier = asset.localIdentifier
    }

    private func applySession(for report: ScanReport, saved: ReviewSession? = nil, fingerprint: String? = nil) {
        let resolvedFingerprint = fingerprint ?? ReviewFingerprint.make(for: report.assets)
        sessionFingerprint = resolvedFingerprint
        if let saved = saved ?? sessionStore?.load(), saved.fingerprint == resolvedFingerprint {
            let known = Set(report.assets.map(\.localIdentifier))
            decisions = saved.decisions.filter { known.contains($0.key) }
        } else {
            decisions = [:]
        }
        if let current = focusedIdentifier,
           report.assets.contains(where: { $0.localIdentifier == current }) {
            // Keep the user's current preview while it still exists.
        } else {
            focusedIdentifier = report.assets.first?.localIdentifier
        }
        persistSession()
    }

    private func persistSession() {
        guard let sessionStore, let report else { return }
        let fingerprint: String
        if let cached = sessionFingerprint {
            fingerprint = cached
        } else {
            fingerprint = ReviewFingerprint.make(for: report.assets)
            sessionFingerprint = fingerprint
        }
        sessionStore.save(ReviewSession(
            fingerprint: fingerprint,
            decisions: decisions
        ))
    }

    // MARK: - Queue

    /// Starts the fail-closed queue. Edited items stop here for explicit
    /// disclosure first; preparation never touches the library. By default
    /// the verified copies then open in the preview screen.
    public func startQueue() async {
        guard phase == .report, report != nil, !selectedItems.isEmpty, !isRunningQueue,
              !isApplyingFocusedReplacement, photosReplacementBlockedReason == nil else { return }
        if editedSelectedCount > 0 {
            editedDisclosureAction = .queue
            editedDisclosurePresented = true
            return
        }
        await runPreparation()
    }

    public func confirmEditedDisclosureAndStart() async {
        guard editedDisclosurePresented else { return }
        let action = editedDisclosureAction
        editedDisclosurePresented = false
        editedDisclosureAction = nil
        switch action {
        case .focusedReplacement:
            await replaceFocusedPreview(confirmedEdited: true)
        case .queue, nil:
            await runPreparation()
        }
    }

    public func cancelEditedDisclosure() {
        editedDisclosurePresented = false
        editedDisclosureAction = nil
    }

    /// Stop after the item currently in flight; the remaining items are not
    /// touched and the summary reports what was completed.
    public func stopQueue() {
        guard phase == .compressing else { return }
        stopRequested = true
        isStopping = true
    }

    private func runPreparation() async {
        guard !isRunningQueue, report != nil, photosReplacementBlockedReason == nil else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        isRunningQueue = true
        isStopping = false
        stopRequested = false
        discardPreviewStaging()
        let preset = self.preset
        let overrides = self.encodingOverrides
        let photoFormat = self.photoFormat
        let planned = items.count
        let pipeline = ReplacementPipeline(services: services)
        let runDirectory = services.stagingRoot
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        activeRunDirectory = runDirectory

        var prepared: [PreparedItem] = []
        var failed: [ItemRunResult] = []
        previewResults = []
        previewPlannedCount = planned
        previewIndex = 0
        previewQueue = []
        cleanStaleStaging(keeping: runDirectory)
        run = RunProgress(total: planned, completed: 0, current: nil, results: [], summary: nil)
        phase = .compressing

        let concurrency = CompressionSettings.clampConcurrency(maxConcurrentCompressions)
        if concurrency == 1 {
            await prepareSequentially(
                items: items, pipeline: pipeline, preset: preset, overrides: overrides,
                photoFormat: photoFormat, planned: planned, runDirectory: runDirectory,
                prepared: &prepared, failed: &failed
            )
        } else {
            await prepareInParallel(
                items: items, pipeline: pipeline, preset: preset, overrides: overrides,
                photoFormat: photoFormat, planned: planned, runDirectory: runDirectory,
                limit: concurrency, prepared: &prepared, failed: &failed
            )
        }

        let stopped = stopRequested || Task.isCancelled
        if prepared.isEmpty {
            isRunningQueue = false
            finishRun(results: failed, planned: planned)
            return
        }
        if autoReplaceAfterCompression && !stopped {
            await replaceAll(prepared: prepared, priorResults: failed, planned: planned)
            isRunningQueue = false
            return
        }
        previewQueue = prepared
        previewIndex = 0
        previewViewedIndex = 0
        previewFullscreen = false
        previewResults = failed
        run = nil
        phase = .preview
        isRunningQueue = false
        stopRequested = false
        isStopping = false
    }

    /// Default path: one encode at a time; the next item's encode starts while
    /// the previous item's full-decode verification still runs.
    private func prepareSequentially(
        items: [AssetSnapshot],
        pipeline: ReplacementPipeline,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        planned: Int,
        runDirectory: URL,
        prepared: inout [PreparedItem],
        failed: inout [ItemRunResult]
    ) async {
        var pendingVerification: Task<PrepareOutcome, Never>?

        func absorb(_ outcome: PrepareOutcome) {
            switch outcome {
            case .prepared(let item): prepared.append(item)
            case .kept(let result): failed.append(result)
            }
        }

        for (_, asset) in items.enumerated() {
            if stopRequested || Task.isCancelled { break }
            run = RunProgress(
                total: planned, completed: prepared.count + failed.count,
                current: asset, results: failed, summary: nil
            )
            let estimate = SavingsEstimator.estimatedSavings(
                for: asset, preset: preset, overrides: overrides
            ) ?? 0
            let draftOutcome = await pipeline.prepareDraft(
                asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
                estimatedSavingsBytes: estimate, stagingDirectory: runDirectory
            )
            // The previous item's verification ran during this encode; collect
            // it before moving on so the queue keeps selection order.
            if let verification = pendingVerification {
                pendingVerification = nil
                absorb(await verification.value)
                persistPreparedRun(
                    remaining: prepared, results: failed, planned: planned, directory: runDirectory
                )
            }
            switch draftOutcome {
            case .kept(let result):
                failed.append(result)
                persistPreparedRun(
                    remaining: prepared, results: failed, planned: planned, directory: runDirectory
                )
            case .drafted(let draft):
                pendingVerification = Task { await pipeline.verify(draft) }
            }
            run = RunProgress(
                total: planned, completed: prepared.count + failed.count,
                current: nil, results: failed, summary: nil
            )
        }
        if let pendingVerification {
            absorb(await pendingVerification.value)
            persistPreparedRun(
                remaining: prepared, results: failed, planned: planned, directory: runDirectory
            )
            run = RunProgress(
                total: planned, completed: prepared.count + failed.count,
                current: nil, results: failed, summary: nil
            )
        }
    }

    /// Power-user path: up to `limit` items run their prepare + verify
    /// pipeline at once. Results still land in selection order, and stopping
    /// lets the in-flight items finish instead of starting new ones.
    private func prepareInParallel(
        items: [AssetSnapshot],
        pipeline: ReplacementPipeline,
        preset: Preset,
        overrides: EncodingOverrides,
        photoFormat: PhotoOutputFormat,
        planned: Int,
        runDirectory: URL,
        limit: Int,
        prepared: inout [PreparedItem],
        failed: inout [ItemRunResult]
    ) async {
        var nextToStart = 0
        var nextToAbsorb = 0
        var finished = 0
        var outcomes: [Int: PrepareOutcome] = [:]

        func absorb(_ outcome: PrepareOutcome) {
            switch outcome {
            case .prepared(let item): prepared.append(item)
            case .kept(let result): failed.append(result)
            }
        }
        func shouldStartMore() -> Bool {
            nextToStart < items.count && !stopRequested && !Task.isCancelled
        }

        await withTaskGroup(of: (index: Int, outcome: PrepareOutcome).self) { group in
            func startNext() {
                let index = nextToStart
                let asset = items[index]
                let estimate = SavingsEstimator.estimatedSavings(
                    for: asset, preset: preset, overrides: overrides
                ) ?? 0
                nextToStart += 1
                group.addTask {
                    switch await pipeline.prepareDraft(
                        asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
                        estimatedSavingsBytes: estimate, stagingDirectory: runDirectory
                    ) {
                    case .kept(let result):
                        return (index, PrepareOutcome.kept(result))
                    case .drafted(let draft):
                        return (index, await pipeline.verify(draft))
                    }
                }
            }

            while nextToStart < limit && shouldStartMore() {
                startNext()
            }
            run = RunProgress(
                total: planned, completed: 0, current: items.first, results: failed, summary: nil
            )
            while let next = await group.next() {
                finished += 1
                outcomes[next.index] = next.outcome
                while let ready = outcomes.removeValue(forKey: nextToAbsorb) {
                    absorb(ready)
                    nextToAbsorb += 1
                    persistPreparedRun(
                        remaining: prepared, results: failed, planned: planned, directory: runDirectory
                    )
                }
                while nextToStart - finished < limit && shouldStartMore() {
                    startNext()
                }
                run = RunProgress(
                    total: planned, completed: prepared.count + failed.count,
                    current: nextToStart < items.count ? items[nextToStart] : nil,
                    results: failed, summary: nil
                )
            }
        }
    }

    private func replaceAll(prepared: [PreparedItem], priorResults: [ItemRunResult], planned: Int) async {
        var results = priorResults
        let pipeline = ReplacementPipeline(services: services)
        phase = .compressing
        for (index, item) in prepared.enumerated() {
            if stopRequested || Task.isCancelled {
                for remaining in prepared[index...] {
                    try? FileManager.default.removeItem(at: remaining.stagingDirectory)
                }
                break
            }
            run = RunProgress(total: planned, completed: results.count, current: item.asset, results: results, summary: nil)
            let result = await pipeline.replace(prepared: item)
            results.append(result)
            if let directory = activeRunDirectory {
                persistPreparedRun(
                    remaining: Array(prepared.dropFirst(index + 1)),
                    results: results, planned: planned, directory: directory
                )
            }
            run = RunProgress(total: planned, completed: results.count, current: nil, results: results, summary: nil)
        }
        finishRun(results: results, planned: planned)
    }

    // MARK: - Main-window compressed preview

    /// The focused item can be compressed and previewed in the main stage now.
    public var canPreviewFocusedAsset: Bool {
        guard phase == .report, let asset = focusedAsset,
              focusedPreview == nil, !isPreparingFocusedPreview,
              !isApplyingFocusedReplacement else { return false }
        return isSelectable(asset)
    }

    /// Unedited Live Photos get explicit Convert to Still / Compress Live
    /// Photo actions in the main stage instead of bulk selection.
    public var canPrepareFocusedLivePreview: Bool {
        guard phase == .report, let asset = focusedAsset,
              asset.kind == .livePhoto, !asset.hasAdjustments,
              focusedPreview == nil, !isPreparingFocusedPreview,
              !isApplyingFocusedReplacement else { return false }
        return true
    }

    /// Assemble a staged still and/or compressed Live Photo for the main-stage
    /// comparison. Nothing in Photos changes until Replace Original.
    public func prepareFocusedLivePreview(
        action: LivePhotoAction,
        stillFrameTime: TimeInterval?
    ) async {
        guard canPrepareFocusedLivePreview, let asset = focusedAsset else { return }
        focusedPreviewGeneration += 1
        let generation = focusedPreviewGeneration
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        isPreparingFocusedPreview = true

        let preset = self.preset
        let overrides = self.encodingOverrides
        let photoFormat = self.photoFormat
        let runDirectory = services.stagingRoot
            .appendingPathComponent("Preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        focusedPreviewRunDirectory = runDirectory

        let pipeline = ReplacementPipeline(services: services)
        let outcome = await pipeline.prepare(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: 0, stagingDirectory: runDirectory,
            livePhotoPlan: LivePhotoPlan(action: action, stillFrameTime: stillFrameTime)
        )
        finishFocusedPreparation(outcome, runDirectory: runDirectory, generation: generation, asset: asset)
    }

    /// Encode the focused item into staging without touching the library, so
    /// the stage can show the real compressed result next to the original.
    public func prepareFocusedPreview() async {
        guard canPreviewFocusedAsset, let asset = focusedAsset else { return }
        focusedPreviewGeneration += 1
        let generation = focusedPreviewGeneration
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        isPreparingFocusedPreview = true

        let preset = self.preset
        let overrides = self.encodingOverrides
        let photoFormat = self.photoFormat
        let estimate = SavingsEstimator.estimatedSavings(
            for: asset, preset: preset, overrides: overrides
        ) ?? 0
        let runDirectory = services.stagingRoot
            .appendingPathComponent("Preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        focusedPreviewRunDirectory = runDirectory

        let pipeline = ReplacementPipeline(services: services)
        let outcome = await pipeline.prepare(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: estimate, stagingDirectory: runDirectory
        )
        finishFocusedPreparation(outcome, runDirectory: runDirectory, generation: generation, asset: asset)
    }

    /// A regular video long enough to cut can be trimmed in the main stage.
    public var canTrimFocusedAsset: Bool {
        guard phase == .report, let asset = focusedAsset,
              asset.kind == .video,
              TrimRange.isTrimmable(duration: asset.duration),
              focusedPreview == nil, !isPreparingFocusedPreview,
              !isApplyingFocusedReplacement else { return false }
        return true
    }

    /// Encode the focused video trimmed to `range` into staging. Like the
    /// plain preview, nothing in the library changes until Replace Original;
    /// the copy is verified against the trimmed duration.
    public func prepareTrimmedFocusedPreview(range: TrimRange) async {
        guard canTrimFocusedAsset, let asset = focusedAsset,
              let resolved = range.resolved(forTotalDuration: asset.duration) else { return }
        focusedPreviewGeneration += 1
        let generation = focusedPreviewGeneration
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        isPreparingFocusedPreview = true

        let preset = self.preset
        let overrides = self.encodingOverrides
        let photoFormat = self.photoFormat
        let estimate = SavingsEstimator.estimatedSavings(
            for: asset, preset: preset, overrides: overrides, trimRange: resolved
        ) ?? 0
        let runDirectory = services.stagingRoot
            .appendingPathComponent("Preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        focusedPreviewRunDirectory = runDirectory

        let pipeline = ReplacementPipeline(services: services)
        let outcome = await pipeline.prepare(
            asset: asset, preset: preset, overrides: overrides, photoFormat: photoFormat,
            estimatedSavingsBytes: estimate, stagingDirectory: runDirectory,
            trimRange: resolved
        )
        finishFocusedPreparation(outcome, runDirectory: runDirectory, generation: generation, asset: asset)
    }

    private func finishFocusedPreparation(
        _ outcome: PrepareOutcome,
        runDirectory: URL,
        generation: Int,
        asset: AssetSnapshot
    ) {
        guard generation == focusedPreviewGeneration, phase == .report,
              focusedAsset?.localIdentifier == asset.localIdentifier,
              !Task.isCancelled else {
            discardPreparedOutcome(outcome, runDirectory: runDirectory)
            if generation == focusedPreviewGeneration {
                isPreparingFocusedPreview = false
            }
            return
        }
        isPreparingFocusedPreview = false
        switch outcome {
        case .prepared(let item):
            focusedPreview = item
        case .kept(let result):
            discardPreparedOutcome(outcome, runDirectory: runDirectory)
            focusedPreviewRunDirectory = nil
            focusedPreviewFailure = result.keptReason
            refreshHistory()
        }
    }

    /// Keep the original; the staged compressed copy is discarded. Matches the
    /// preview screen's Keep Original (history records the keep).
    public func keepFocusedPreview() {
        guard phase == .report, let item = focusedPreview,
              !isApplyingFocusedReplacement, !isPreparingFocusedPreview else { return }
        _ = ReplacementPipeline(services: services).keep(prepared: item)
        clearFocusedPreviewStorage()
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        focusedPreviewGeneration += 1
        refreshHistory()
    }

    /// Replace the original with the previewed copy. The destructive step runs
    /// only here, after the user has seen the comparison; edited items stop for
    /// the same disclosure as the batch queue.
    public func replaceFocusedPreview() async {
        await replaceFocusedPreview(confirmedEdited: false)
    }

    private func replaceFocusedPreview(confirmedEdited: Bool) async {
        guard phase == .report, let item = focusedPreview,
              !isApplyingFocusedReplacement, !isPreparingFocusedPreview else { return }
        if let reason = photosReplacementBlockedReason {
            focusedPreviewFailure = reason
            return
        }
        if item.asset.hasAdjustments && !confirmedEdited {
            editedDisclosureAction = .focusedReplacement
            editedDisclosurePresented = true
            return
        }
        isApplyingFocusedReplacement = true
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        let pipeline = ReplacementPipeline(services: services)
        let result = await pipeline.replace(prepared: item)
        isApplyingFocusedReplacement = false
        refreshHistory()
        guard phase == .report, focusedPreview?.id == item.id else {
            clearFocusedPreviewStorage()
            focusedPreviewGeneration += 1
            return
        }
        switch result.outcome {
        case .replaced(let copyIdentifier, let copyBytes):
            applyFocusedReplacement(
                item: item, copyIdentifier: copyIdentifier, copyBytes: copyBytes, result: result
            )
        case .kept(let reason):
            clearFocusedPreviewStorage()
            focusedPreviewGeneration += 1
            focusedPreviewFailure = reason
        }
    }

    private func applyFocusedReplacement(
        item: PreparedItem, copyIdentifier: String, copyBytes: Int64, result: ItemRunResult
    ) {
        clearFocusedPreviewStorage()
        focusedPreviewGeneration += 1
        focusedPreviewFailure = nil
        if let report {
            let oldID = item.asset.localIdentifier
            let oldAssets = report.assets
            let oldIndex = oldAssets.firstIndex { $0.localIdentifier == oldID }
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
            let updated = oldAssets.map { $0.localIdentifier == oldID ? replacement : $0 }
            let nextID: String? = {
                guard let oldIndex else { return nil }
                if oldIndex + 1 < oldAssets.count { return oldAssets[oldIndex + 1].localIdentifier }
                if oldIndex > 0 { return oldAssets[oldIndex - 1].localIdentifier }
                return nil
            }()
            let updatedReport = ScanReport(assets: updated)
            self.report = updatedReport
            decisions.removeValue(forKey: oldID)
            decisions[copyIdentifier] = .keep
            if let nextID, updatedReport.assets.contains(where: { $0.localIdentifier == nextID }) {
                focusedIdentifier = nextID
            } else {
                focusedIdentifier = updatedReport.assets
                    .first(where: { $0.localIdentifier != copyIdentifier })?.localIdentifier
                    ?? updatedReport.assets.first?.localIdentifier
            }
            sessionFingerprint = nil
            persistSession()
        }
        lastReplacedFocusedItem = result
    }

    private func clearFocusedPreviewStorage() {
        if let item = focusedPreview {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        if let directory = focusedPreviewRunDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        focusedPreviewRunDirectory = nil
        focusedPreview = nil
    }

    private func discardPreparedOutcome(_ outcome: PrepareOutcome, runDirectory: URL) {
        if case .prepared(let item) = outcome {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        try? FileManager.default.removeItem(at: runDirectory)
        if focusedPreviewRunDirectory == runDirectory {
            focusedPreviewRunDirectory = nil
        }
    }

    /// Drop a staged preview without recording a keep; used when focus,
    /// settings, source or report change. An in-flight preparation notices the
    /// bumped generation and cleans up its own directory when it returns.
    private func invalidateFocusedPreview() {
        guard !isApplyingFocusedReplacement else { return }
        focusedPreviewGeneration += 1
        if isPreparingFocusedPreview {
            isPreparingFocusedPreview = false
        } else if let directory = focusedPreviewRunDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        focusedPreviewRunDirectory = nil
        focusedPreview = nil
        focusedPreviewFailure = nil
        lastReplacedFocusedItem = nil
        if editedDisclosureAction == .focusedReplacement {
            editedDisclosurePresented = false
            editedDisclosureAction = nil
        }
    }

    private func invalidateFocusedPreviewForSettings() {
        guard phase == .report else { return }
        if focusedPreview != nil || isPreparingFocusedPreview {
            invalidateFocusedPreview()
        }
    }

    public var editedDisclosureIsFocusedReplacement: Bool {
        editedDisclosureAction == .focusedReplacement
    }

    /// How many items the pending disclosure applies to (1 for main-stage preview).
    public var editedDisclosureItemCount: Int {
        editedDisclosureAction == .focusedReplacement ? (focusedPreview == nil ? 0 : 1) : editedSelectedCount
    }

    // MARK: - Preview decisions

    public var previewCurrent: PreparedItem? {
        previewQueue.indices.contains(previewIndex) ? previewQueue[previewIndex] : nil
    }

    /// Item shown in the standard preview and the full-screen overlay.
    public var previewViewedItem: PreparedItem? {
        guard phase == .preview, previewQueue.indices.contains(previewViewedIndex) else { return nil }
        return previewQueue[previewViewedIndex]
    }

    /// 1-based position of the viewed item within the prepared queue.
    public var previewViewedPosition: Int {
        min(previewViewedIndex + 1, previewQueue.count)
    }

    public var previewRemainingCount: Int {
        max(0, previewQueue.count - previewIndex)
    }

    // MARK: - Preview navigation (Keepers-style)

    public func previewFocusPrevious() {
        guard phase == .preview, previewViewedIndex > previewIndex else { return }
        previewViewedIndex -= 1
    }

    public func previewFocusNext() {
        guard phase == .preview, previewViewedIndex + 1 < previewQueue.count else { return }
        previewViewedIndex += 1
    }

    /// Up arrow: first remaining item of the previous media kind, clamped.
    public func previewFocusPreviousKind() {
        movePreviewKind(by: -1)
    }

    /// Down arrow: first remaining item of the next media kind, clamped.
    public func previewFocusNextKind() {
        movePreviewKind(by: 1)
    }

    private func movePreviewKind(by delta: Int) {
        guard phase == .preview, previewQueue.indices.contains(previewViewedIndex) else { return }
        let remaining = previewIndex..<previewQueue.count
        var kinds: [MediaKind] = []
        for index in remaining {
            let kind = previewQueue[index].asset.kind
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        let currentKind = previewQueue[previewViewedIndex].asset.kind
        guard kinds.count > 1, let current = kinds.firstIndex(of: currentKind) else { return }
        let target = current + delta
        guard kinds.indices.contains(target),
              let targetIndex = remaining.first(where: { previewQueue[$0].asset.kind == kinds[target] })
        else { return }
        previewViewedIndex = targetIndex
    }

    public func togglePreviewFullscreen() {
        guard phase == .preview, previewViewedItem != nil else { return }
        previewFullscreen.toggle()
    }

    public func openPreviewFullscreen() {
        guard phase == .preview, previewViewedItem != nil else { return }
        previewFullscreen = true
    }

    public func closePreviewFullscreen() {
        previewFullscreen = false
    }

    /// Decide the viewed item. Deciding ahead of the queue cursor moves that
    /// item to the cursor first so the sequential pipeline stays intact.
    public func approvePreviewViewed() async {
        guard photosReplacementBlockedReason == nil else { return }
        prepareViewedItemForDecision()
        await approvePreviewCurrent()
    }

    public func keepPreviewViewed() {
        prepareViewedItemForDecision()
        keepPreviewCurrent()
    }

    private func prepareViewedItemForDecision() {
        guard phase == .preview, !isApplyingPreviewDecision,
              previewViewedIndex > previewIndex,
              previewViewedIndex < previewQueue.count else { return }
        let moved = previewQueue.remove(at: previewViewedIndex)
        previewQueue.insert(moved, at: previewIndex)
        previewViewedIndex = previewIndex
    }

    /// Replace the original in Photos (and iCloud) with the verified copy
    /// shown in the preview.
    public func approvePreviewCurrent() async {
        guard phase == .preview, !isApplyingPreviewDecision, let item = previewCurrent,
              photosReplacementBlockedReason == nil else { return }
        isApplyingPreviewDecision = true
        let pipeline = ReplacementPipeline(services: services)
        let result = await pipeline.replace(prepared: item)
        previewResults.append(result)
        isApplyingPreviewDecision = false
        advancePreview()
        refreshHistory()
    }

    /// Keep the original and discard the staged copy.
    public func keepPreviewCurrent() {
        guard phase == .preview, !isApplyingPreviewDecision, let item = previewCurrent else { return }
        let pipeline = ReplacementPipeline(services: services)
        let result = pipeline.keep(prepared: item)
        previewResults.append(result)
        advancePreview()
        refreshHistory()
    }

    public func approveAllRemainingPreviews() async {
        guard photosReplacementBlockedReason == nil else { return }
        while phase == .preview, previewCurrent != nil {
            await approvePreviewCurrent()
        }
    }

    public func keepAllRemainingPreviews() {
        while phase == .preview, previewCurrent != nil {
            keepPreviewCurrent()
        }
    }

    private func advancePreview() {
        previewIndex += 1
        if previewIndex >= previewQueue.count {
            let results = previewResults
            let planned = previewPlannedCount
            previewQueue = []
            previewIndex = 0
            previewViewedIndex = 0
            previewFullscreen = false
            previewResults = []
            finishRun(results: results, planned: planned)
        } else if previewViewedIndex < previewIndex {
            previewViewedIndex = previewIndex
            persistPreparedRun()
        } else {
            persistPreparedRun()
        }
    }

    private func discardPreviewStaging() {
        invalidateFocusedPreview()
        for item in previewQueue {
            try? FileManager.default.removeItem(at: item.stagingDirectory)
        }
        previewQueue = []
        previewIndex = 0
        previewViewedIndex = 0
        previewFullscreen = false
        previewResults = []
        preparedRunStore?.delete()
        if let directory = activeRunDirectory {
            try? FileManager.default.removeItem(at: directory)
            activeRunDirectory = nil
        }
    }

    private func finishRun(results: [ItemRunResult], planned: Int) {
        let summary = RunSummary(
            results: results,
            plannedCount: planned,
            stoppedEarly: results.count < planned
        )
        run = RunProgress(total: planned, completed: results.count, current: nil, results: results, summary: summary)
        preparedRunStore?.delete()
        if let directory = activeRunDirectory {
            try? FileManager.default.removeItem(at: directory)
            activeRunDirectory = nil
        }
        previewFullscreen = false
        phase = .summary
        isStopping = false
        stopRequested = false
        refreshHistory()
    }

    // MARK: - Prepared-run persistence

    private func persistPreparedRun(
        remaining: [PreparedItem], results: [ItemRunResult], planned: Int, directory: URL
    ) {
        guard let preparedRunStore else { return }
        preparedRunStore.save(PreparedRun(
            runDirectoryPath: directory.path,
            plannedCount: planned,
            remaining: remaining,
            results: results,
            sourceIsFolder: sourceName != nil
        ))
    }

    private func persistPreparedRun() {
        guard let directory = activeRunDirectory else { return }
        let remaining = previewQueue.indices.contains(previewIndex)
            ? Array(previewQueue[previewIndex...])
            : []
        persistPreparedRun(
            remaining: remaining, results: previewResults,
            planned: previewPlannedCount, directory: directory
        )
    }

    private func restorePreparedRun() -> Bool {
        guard let preparedRunStore else { return false }
        guard let saved = preparedRunStore.load() else {
            cleanStaleStaging(keeping: nil)
            return false
        }
        // A folder run needs the folder services, which are only wired when the
        // user picks a folder; relaunching would restore it with Photos services.
        guard saved.sourceIsFolder != true else {
            preparedRunStore.delete()
            try? FileManager.default.removeItem(
                at: URL(fileURLWithPath: saved.runDirectoryPath, isDirectory: true)
            )
            cleanStaleStaging(keeping: nil)
            return false
        }
        let directory = URL(fileURLWithPath: saved.runDirectoryPath, isDirectory: true)
        let remaining = saved.remaining.filter { item in
            FileManager.default.fileExists(atPath: item.copyURL.path)
                && FileManager.default.fileExists(atPath: item.original.url.path)
                && (item.copyMotionURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)
                && (item.original.pairedVideoURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)
        }
        guard !remaining.isEmpty else {
            preparedRunStore.delete()
            try? FileManager.default.removeItem(at: directory)
            cleanStaleStaging(keeping: nil)
            return false
        }
        cleanStaleStaging(keeping: directory)
        previewQueue = remaining
        previewIndex = 0
        previewViewedIndex = 0
        previewFullscreen = false
        previewResults = saved.results
        previewPlannedCount = max(saved.plannedCount, saved.results.count + remaining.count)
        activeRunDirectory = directory
        run = nil
        phase = .preview
        persistPreparedRun()
        return true
    }

    /// Remove staging folders left by an interrupted run that was not the one
    /// being restored, so abandoned copies do not accumulate on disk.
    private func cleanStaleStaging(keeping: URL?) {
        guard preparedRunStore != nil else { return }
        let root = services.stagingRoot
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        let keepPath = keeping?.standardizedFileURL.path
        for name in names {
            let child = root.appendingPathComponent(name, isDirectory: true)
            if child.standardizedFileURL.path == keepPath { continue }
            try? FileManager.default.removeItem(at: child)
        }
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
        guard phase != .compressing, phase != .preview, undoingRecordID == nil else { return false }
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
