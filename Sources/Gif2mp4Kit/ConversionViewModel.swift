import Combine
import Foundation

#if canImport(AppKit)
import AppKit
#endif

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
    @Published public var isDropTargeted = false

    public let isHEVCAvailable: Bool

    private let scanner: GIFScanner
    private let conversionService: GIFConversionService
    private let batchRunner: BatchConversionRunner
    private let preferencesStore: ConversionPreferencesStore
    private var isProcessing = false
    private var processingTask: Task<Void, Never>?
    private var cancelRequested = false

    public init(
        scanner: GIFScanner = GIFScanner(),
        conversionService: GIFConversionService = GIFConversionService(),
        isHEVCAvailable: Bool = VideoCodec.hevc.isAvailable,
        defaults: UserDefaults = Gif2mp4AppSupport.sharedDefaults()
    ) {
        self.scanner = scanner
        self.conversionService = conversionService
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
        isProcessing || queuedCount > 0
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

    #if canImport(AppKit)
    @discardableResult
    public func handleDrop(providers: [NSItemProvider]) -> Bool {
        Task {
            let urls = await DroppedURLLoader.loadURLs(from: providers)
            await enqueueDroppedURLs(urls, settings: selectedSettings)
        }
        return true
    }
    #endif

    public func enqueueDroppedURLs(_ urls: [URL], settings: ConversionSettings? = nil) async {
        let gifURLs = scanner.scanDroppedURLs(urls)
        guard !gifURLs.isEmpty else {
            return
        }

        if !isProcessing {
            jobs.removeAll()
            cancelRequested = false
        }

        let batchSettings = settings ?? selectedSettings
        let newJobs = gifURLs.map {
            ConversionJob(sourceURL: $0, settings: batchSettings, status: .queued)
        }

        jobs.append(contentsOf: newJobs)
        conversionService.prefetchInputFiles(at: gifURLs)
        startProcessingIfNeeded()
    }

    private var selectedSettings: ConversionSettings {
        ConversionPreferenceValues(
            useHEVC: useHEVC,
            keepOriginals: keepOriginals,
            highQuality: highQuality
        ).makeSettings(isHEVCAvailable: isHEVCAvailable)
    }

    private func startProcessingIfNeeded() {
        guard !isProcessing else {
            return
        }

        isProcessing = true
        processingTask = Task {
            await processQueue()
        }
    }

    public func cancelActiveBatch() {
        guard canCancel else {
            return
        }

        cancelRequested = true
        processingTask?.cancel()
        jobs.removeAll { $0.status == .queued }
    }

    private func processQueue() async {
        while let job = nextQueuedJob() {
            update(jobID: job.id, status: .converting, message: "Converting...")

            do {
                let outputURL = try await conversionService.convertGIF(at: job.sourceURL, settings: job.settings)
                if cancelRequested {
                    removeJob(jobID: job.id)
                    jobs.removeAll { $0.status == .queued }
                    break
                }
                let sourceFileSize = fileSize(at: job.sourceURL)
                let outputFileSize = fileSize(at: outputURL)
                let message = batchRunner.finalizeSuccessfulConversion(
                    sourceURL: job.sourceURL,
                    outputURL: outputURL,
                    settings: job.settings
                )
                update(
                    jobID: job.id,
                    status: .succeeded,
                    outputURL: outputURL,
                    sourceFileSize: sourceFileSize,
                    outputFileSize: outputFileSize,
                    message: message
                )
            } catch let error as GIFConversionError where error == .notAnimated {
                update(jobID: job.id, status: .skipped, message: error.localizedDescription)
            } catch is CancellationError {
                removeJob(jobID: job.id)
                jobs.removeAll { $0.status == .queued }
                break
            } catch {
                update(jobID: job.id, status: .failed, message: error.localizedDescription)
            }
        }

        isProcessing = false
        processingTask = nil
        cancelRequested = false
    }

    private func nextQueuedJob() -> ConversionJob? {
        jobs.first(where: { $0.status == .queued })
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

    private func deleteOriginalIfNeeded(for job: ConversionJob, outputURL: URL) -> String {
        guard !job.settings.keepOriginals else {
            return "Saved \(outputURL.lastPathComponent)"
        }

        do {
            if FileManager.default.fileExists(atPath: job.sourceURL.path) {
                try FileManager.default.removeItem(at: job.sourceURL)
            }
            return "Saved \(outputURL.lastPathComponent) and deleted the original GIF"
        } catch {
            return "Saved \(outputURL.lastPathComponent), but could not delete original GIF: \(error.localizedDescription)"
        }
    }

    private func fileSize(at url: URL) -> Int64? {
        FileSizeUtilities.fileSize(at: url)
    }
}
