import Foundation

public struct BatchConversionItemResult: Sendable {
    public enum Outcome: Sendable {
        case converted
        case skipped
        case failed
    }

    public let sourceURL: URL
    public let outputURL: URL?
    public let settings: ConversionSettings
    public let sourceFileSize: Int64?
    public let outputFileSize: Int64?
    public let message: String
    public let errorDescription: String?
    public let outcome: Outcome

    public init(
        sourceURL: URL,
        outputURL: URL?,
        settings: ConversionSettings,
        sourceFileSize: Int64?,
        outputFileSize: Int64?,
        message: String,
        errorDescription: String?,
        outcome: Outcome
    ) {
        self.sourceURL = sourceURL
        self.outputURL = outputURL
        self.settings = settings
        self.sourceFileSize = sourceFileSize
        self.outputFileSize = outputFileSize
        self.message = message
        self.errorDescription = errorDescription
        self.outcome = outcome
    }

    public var isSuccess: Bool {
        outcome == .converted
    }

    public var isSkipped: Bool {
        outcome == .skipped
    }
}

public struct BatchConversionSummaryResult: Sendable {
    public let scannedURLs: [URL]
    public let results: [BatchConversionItemResult]

    public init(scannedURLs: [URL], results: [BatchConversionItemResult]) {
        self.scannedURLs = scannedURLs
        self.results = results
    }

    public var convertedCount: Int {
        results.filter(\.isSuccess).count
    }

    public var failedCount: Int {
        results.filter { $0.outcome == .failed }.count
    }

    public var skippedCount: Int {
        results.filter(\.isSkipped).count
    }

    public var savedSpaceSummary: SavedSpaceSummary? {
        FileSizeUtilities.savedSpaceSummary(
            sourceSizes: results.filter(\.isSuccess).map(\.sourceFileSize),
            outputSizes: results.filter(\.isSuccess).map(\.outputFileSize)
        )
    }
}

public struct BatchConversionProgress: Sendable {
    public let completedCount: Int
    public let totalCount: Int
    public let latestResult: BatchConversionItemResult

    public init(completedCount: Int, totalCount: Int, latestResult: BatchConversionItemResult) {
        self.completedCount = completedCount
        self.totalCount = totalCount
        self.latestResult = latestResult
    }
}

public struct BatchConversionRunner: Sendable {
    private let scanner: GIFScanner
    private let conversionService: GIFConversionService

    public init(
        scanner: GIFScanner = GIFScanner(),
        conversionService: GIFConversionService = GIFConversionService()
    ) {
        self.scanner = scanner
        self.conversionService = conversionService
    }

    public func scanInputs(_ urls: [URL]) -> [URL] {
        scanner.scanDroppedURLs(urls)
    }

    public func run(
        inputs: [URL],
        settings: ConversionSettings,
        onProgress: (@Sendable (BatchConversionProgress) -> Void)? = nil
    ) async -> BatchConversionSummaryResult {
        let gifURLs = scanInputs(inputs)
        guard !gifURLs.isEmpty else {
            return BatchConversionSummaryResult(scannedURLs: [], results: [])
        }

        conversionService.prefetchInputFiles(at: gifURLs)

        var results: [BatchConversionItemResult] = []
        results.reserveCapacity(gifURLs.count)

        for (index, sourceURL) in gifURLs.enumerated() {
            let result: BatchConversionItemResult

            do {
                result = try await convertItem(ConversionJob(sourceURL: sourceURL, settings: settings, status: .converting))
            } catch let error as GIFConversionError where error == .notAnimated {
                result = BatchConversionItemResult(
                    sourceURL: sourceURL,
                    outputURL: nil,
                    settings: settings,
                    sourceFileSize: FileSizeUtilities.fileSize(at: sourceURL),
                    outputFileSize: nil,
                    message: error.localizedDescription,
                    errorDescription: nil,
                    outcome: .skipped
                )
            } catch {
                result = BatchConversionItemResult(
                    sourceURL: sourceURL,
                    outputURL: nil,
                    settings: settings,
                    sourceFileSize: FileSizeUtilities.fileSize(at: sourceURL),
                    outputFileSize: nil,
                    message: error.localizedDescription,
                    errorDescription: error.localizedDescription,
                    outcome: .failed
                )
            }

            results.append(result)
            onProgress?(BatchConversionProgress(
                completedCount: index + 1,
                totalCount: gifURLs.count,
                latestResult: result
            ))
        }

        return BatchConversionSummaryResult(scannedURLs: gifURLs, results: results)
    }

    @concurrent
    func convertItem(_ job: ConversionJob) async throws -> BatchConversionItemResult {
        let sourceURL = job.sourceURL
        let settings = job.settings
        let outputURL = try await conversionService.convertGIF(at: sourceURL, settings: settings)
        let sourceFileSize = FileSizeUtilities.fileSize(at: sourceURL)
        let outputFileSize = FileSizeUtilities.fileSize(at: outputURL)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        }
        let message = finalizeSuccessfulConversion(
            sourceURL: sourceURL,
            outputURL: outputURL,
            settings: settings
        )
        return BatchConversionItemResult(
            sourceURL: sourceURL,
            outputURL: outputURL,
            settings: settings,
            sourceFileSize: sourceFileSize,
            outputFileSize: outputFileSize,
            message: message,
            errorDescription: nil,
            outcome: .converted
        )
    }

    public func finalizeSuccessfulConversion(
        sourceURL: URL,
        outputURL: URL,
        settings: ConversionSettings
    ) -> String {
        guard !settings.keepOriginals else {
            return "Saved \(outputURL.lastPathComponent)"
        }

        do {
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.removeItem(at: sourceURL)
            }
            return "Saved \(outputURL.lastPathComponent) and deleted the original GIF"
        } catch {
            return "Saved \(outputURL.lastPathComponent), but could not delete original GIF: \(error.localizedDescription)"
        }
    }
}
