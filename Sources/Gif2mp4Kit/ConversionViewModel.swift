import Combine
import Foundation

@MainActor
public final class ConversionViewModel: ObservableObject {
    @Published public var jobs: [ConversionJob] = []
    @Published public var useHEVC = true {
        didSet { preferencesStore.saveUseHEVC(useHEVC) }
    }
    @Published public var keepOriginals = false {
        didSet { preferencesStore.saveKeepOriginals(keepOriginals) }
    }
    @Published public var highQuality = false {
        didSet { preferencesStore.saveHighQuality(highQuality) }
    }

    public let isHEVCAvailable: Bool

    private let scanner: GIFScanner
    private let batchRunner: BatchConversionRunner
    private let preferencesStore: ConversionPreferencesStore
    @Published public private(set) var isProcessing = false
    @Published public private(set) var isScanning = false
    @Published public var showConflict = false
    @Published public private(set) var isCancelling = false
    private let owner = UUID()
    private let scheduler = ConversionScheduler.shared
    private struct Drop {
        let urls: [URL]
        let settings: ConversionSettings
        let scanned: CheckedContinuation<Void, Never>
    }
    private var drops: [Drop] = []
    private var processingTask: Task<Void, Never>?

    public init(
        scanner: GIFScanner = GIFScanner(),
        conversionService: GIFConversionService = GIFConversionService(),
        isHEVCAvailable: Bool = VideoCodec.hevc.isAvailable,
        defaults: UserDefaults = Gif2mp4AppSupport.sharedDefaults()
    ) {
        self.scanner = scanner
        self.batchRunner = BatchConversionRunner(
            scanner: scanner,
            conversionService: conversionService
        )
        self.isHEVCAvailable = isHEVCAvailable
        self.preferencesStore = ConversionPreferencesStore(defaults: defaults)

        let preferences = preferencesStore.load()
        useHEVC = preferences.useHEVC
        keepOriginals = preferences.keepOriginals
        highQuality = preferences.highQuality
    }

    public var queuedCount: Int {
        jobs.filter { $0.status == .queued }.count
    }

    public var convertingCount: Int {
        jobs.filter { $0.status == .converting }.count
    }

    public var succeededCount: Int {
        jobs.filter { $0.status == .succeeded }.count
    }

    public var failedCount: Int {
        jobs.filter { $0.status == .failed }.count
    }

    public var skippedCount: Int {
        jobs.filter { $0.status == .skipped }.count
    }

    public var processedCount: Int {
        succeededCount + skippedCount + failedCount
    }

    public var totalCount: Int {
        jobs.count
    }

    public var progressFraction: Double {
        guard totalCount > 0 else {
            return 0
        }
        return Double(processedCount) / Double(totalCount)
    }

    public var progressText: String {
        "\(processedCount) / \(totalCount)"
    }

    public var canCancel: Bool {
        isProcessing && !isCancelling
    }

    public var hasSavedSpaceSummary: Bool {
        savedSpaceSummary != nil
    }

    public var savedSpaceSummary: String? {
        let completedJobs = jobs.filter { $0.status == .succeeded }
        return FileSizeUtilities.savedSpaceSummary(
            sourceSizes: completedJobs.map(\.sourceFileSize),
            outputSizes: completedJobs.map(\.outputFileSize)
        )?.displayString
    }

    public func enqueueDroppedURLs(_ urls: [URL], settings: ConversionSettings? = nil) async {
        guard !isCancelling, !urls.isEmpty else { return }
        guard scheduler.claimRoots(urls, owner: owner) else {
            showConflict = true
            return
        }
        await withCheckedContinuation { scanned in
            drops.append(Drop(urls: urls, settings: settings ?? selectedSettings, scanned: scanned))
            guard !isProcessing else { return }
            isProcessing = true
            processingTask = Task { await processQueue() }
        }
    }

    private var selectedSettings: ConversionSettings {
        ConversionPreferenceValues(
            useHEVC: useHEVC,
            keepOriginals: keepOriginals,
            highQuality: highQuality
        ).makeSettings(isHEVCAvailable: isHEVCAvailable)
    }

    public func cancelActiveBatch() {
        guard canCancel else { return }
        isCancelling = true
        processingTask?.cancel()
        scheduler.cancelWaiting(owner: owner)
        for drop in drops { drop.scanned.resume() }
        drops.removeAll()
        jobs.removeAll { $0.status == .queued }
    }

    private func processQueue() async {
        defer {
            scheduler.release(owner: owner)
            processingTask = nil
            isScanning = false
            isProcessing = false
            isCancelling = false
        }

        var started = false
        while !Task.isCancelled {
            if !drops.isEmpty {
                isScanning = true
                let drop = drops.removeFirst()
                await scheduler.run(owner: owner) {
                    let batch = await scanner.prepare(drop.urls, settings: drop.settings)
                    guard !Task.isCancelled else { return }
                    guard !batch.jobs.isEmpty, scheduler.reserve(batch.keys, owner: owner) else {
                        scheduler.discardRoots(drop.urls, owner: owner)
                        showConflict = !batch.jobs.isEmpty
                        return
                    }
                    if started {
                        jobs.append(contentsOf: batch.jobs)
                    } else {
                        jobs = batch.jobs
                        started = true
                    }
                }
                isScanning = false
                drop.scanned.resume()
            } else if started, let job = jobs.first(where: { $0.status == .queued }) {
                await scheduler.run(owner: owner) {
                    update(jobID: job.id, status: .converting, message: "Converting...")
                    do {
                        let result = try await batchRunner.convertItem(job)
                        update(jobID: job.id, status: .succeeded, outputURL: result.outputURL,
                               sourceFileSize: result.sourceFileSize, outputFileSize: result.outputFileSize,
                               message: result.message)
                    } catch is CancellationError {
                        removeJob(jobID: job.id)
                    } catch let error as GIFConversionError where error == .notAnimated {
                        update(jobID: job.id, status: .skipped, message: error.localizedDescription)
                    } catch {
                        update(jobID: job.id, status: .failed, message: error.localizedDescription)
                    }
                }
            } else {
                break
            }
        }
    }

    private func update(
        jobID: UUID,
        status: ConversionJob.Status,
        outputURL: URL? = nil,
        sourceFileSize: Int64? = nil,
        outputFileSize: Int64? = nil,
        message: String? = nil
    ) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else {
            return
        }

        jobs[index].status = status
        if let outputURL {
            jobs[index].outputURL = outputURL
        }
        if let sourceFileSize {
            jobs[index].sourceFileSize = sourceFileSize
        }
        if let outputFileSize {
            jobs[index].outputFileSize = outputFileSize
        }
        if let message {
            jobs[index].message = message
        }
    }

    private func removeJob(jobID: UUID) {
        jobs.removeAll { $0.id == jobID }
    }
}
