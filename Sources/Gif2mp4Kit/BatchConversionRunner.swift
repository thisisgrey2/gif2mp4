import Foundation

public struct BatchConversionItemResult: Sendable {
    public let sourceURL: URL
    public let outputURL: URL?
    public let settings: ConversionSettings
    public let sourceFileSize: Int64?
    public let outputFileSize: Int64?
    public let message: String
    public let errorDescription: String?

    public init(
        sourceURL: URL,
        outputURL: URL?,
        settings: ConversionSettings,
        sourceFileSize: Int64?,
        outputFileSize: Int64?,
        message: String,
        errorDescription: String?
    ) {
        self.sourceURL = sourceURL
        self.outputURL = outputURL
        self.settings = settings
        self.sourceFileSize = sourceFileSize
        self.outputFileSize = outputFileSize
        self.message = message
        self.errorDescription = errorDescription
    }

    public var isSuccess: Bool {
        outputURL != nil && errorDescription == nil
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
        results.count - convertedCount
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
                let outputURL = try await conversionService.convertGIF(at: sourceURL, settings: settings)
                let sourceFileSize = FileSizeUtilities.fileSize(at: sourceURL)
                let outputFileSize = FileSizeUtilities.fileSize(at: outputURL)
                let message = finalizeSuccessfulConversion(
                    sourceURL: sourceURL,
                    outputURL: outputURL,
                    settings: settings
                )
                result = BatchConversionItemResult(
                    sourceURL: sourceURL,
                    outputURL: outputURL,
                    settings: settings,
                    sourceFileSize: sourceFileSize,
                    outputFileSize: outputFileSize,
                    message: message,
                    errorDescription: nil
                )
            } catch {
                result = BatchConversionItemResult(
                    sourceURL: sourceURL,
                    outputURL: nil,
                    settings: settings,
                    sourceFileSize: FileSizeUtilities.fileSize(at: sourceURL),
                    outputFileSize: nil,
                    message: error.localizedDescription,
                    errorDescription: error.localizedDescription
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
