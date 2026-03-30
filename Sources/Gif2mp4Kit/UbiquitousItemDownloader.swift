import Foundation

struct UbiquitousItemState: Sendable {
    var isUbiquitousItem: Bool
    var downloadingStatus: URLUbiquitousItemDownloadingStatus?
    var isDownloading: Bool
    var downloadRequested: Bool
    var downloadingErrorDescription: String?
}

struct UbiquitousItemDownloader: Sendable {
    typealias ResourceValuesProvider = @Sendable (URL) throws -> UbiquitousItemState
    typealias DownloadStarter = @Sendable (URL) throws -> Void
    typealias FileReadinessChecker = @Sendable (URL) -> Bool
    typealias Sleeper = @Sendable (Duration) async throws -> Void

    private let resourceValuesProvider: ResourceValuesProvider
    private let downloadStarter: DownloadStarter
    private let fileReadinessChecker: FileReadinessChecker
    private let sleeper: Sleeper
    private let timeout: Duration
    private let pollInterval: Duration
    private let retryDownloadRequestInterval: Duration

    init(
        resourceValuesProvider: @escaping ResourceValuesProvider = { url in
            let values = try url.resourceValues(
                forKeys: [
                    .isUbiquitousItemKey,
                    .ubiquitousItemDownloadingStatusKey,
                    .ubiquitousItemIsDownloadingKey,
                    .ubiquitousItemDownloadingErrorKey,
                    .ubiquitousItemDownloadRequestedKey,
                ]
            )
            return UbiquitousItemState(
                isUbiquitousItem: values.isUbiquitousItem == true,
                downloadingStatus: values.ubiquitousItemDownloadingStatus,
                isDownloading: values.ubiquitousItemIsDownloading == true,
                downloadRequested: values.ubiquitousItemDownloadRequested == true,
                downloadingErrorDescription: values.ubiquitousItemDownloadingError?.localizedDescription
            )
        },
        downloadStarter: @escaping DownloadStarter = { url in
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        },
        fileReadinessChecker: @escaping FileReadinessChecker = { url in
            FileManager.default.fileExists(atPath: url.path) && FileManager.default.isReadableFile(atPath: url.path)
        },
        sleeper: @escaping Sleeper = { duration in
            try await Task.sleep(for: duration)
        },
        timeout: Duration = .seconds(300),
        pollInterval: Duration = .milliseconds(250),
        retryDownloadRequestInterval: Duration = .seconds(3)
    ) {
        self.resourceValuesProvider = resourceValuesProvider
        self.downloadStarter = downloadStarter
        self.fileReadinessChecker = fileReadinessChecker
        self.sleeper = sleeper
        self.timeout = timeout
        self.pollInterval = pollInterval
        self.retryDownloadRequestInterval = retryDownloadRequestInterval
    }

    func requestDownloadIfNeeded(at url: URL) throws {
        var sourceURL = url.resolvingSymlinksInPath().standardizedFileURL
        sourceURL.removeAllCachedResourceValues()
        let values = try resourceValuesProvider(sourceURL)

        guard values.isUbiquitousItem else {
            return
        }

        if let errorDescription = values.downloadingErrorDescription {
            throw GIFConversionError.iCloudDownloadFailed(errorDescription)
        }

        guard !isLocallyAvailable(values: values, for: sourceURL) else {
            return
        }

        if shouldRequestDownload(for: values) {
            try downloadStarter(sourceURL)
        }
    }

    func prepareFile(at url: URL) async throws -> URL {
        var sourceURL = url.resolvingSymlinksInPath().standardizedFileURL
        let deadline = ContinuousClock.now + timeout
        var lastDownloadRequest: ContinuousClock.Instant?

        while true {
            try Task.checkCancellation()

            sourceURL.removeAllCachedResourceValues()
            let values = try resourceValuesProvider(sourceURL)
            if !values.isUbiquitousItem {
                return sourceURL
            }

            if let errorDescription = values.downloadingErrorDescription {
                throw GIFConversionError.iCloudDownloadFailed(errorDescription)
            }

            if isLocallyAvailable(values: values, for: sourceURL) {
                return sourceURL
            }

            let now = ContinuousClock.now
            if shouldRequestDownload(for: values),
               shouldRetryDownloadRequest(lastRequest: lastDownloadRequest, now: now)
            {
                try downloadStarter(sourceURL)
                lastDownloadRequest = now
            }

            if now >= deadline {
                throw GIFConversionError.iCloudDownloadTimedOut
            }

            try await sleeper(pollInterval)
        }
    }

    private func isLocallyAvailable(values: UbiquitousItemState, for url: URL) -> Bool {
        guard fileReadinessChecker(url) else {
            return false
        }

        switch values.downloadingStatus {
        case .current, .downloaded:
            return true
        default:
            return !values.isDownloading && values.downloadRequested
        }
    }

    private func shouldRequestDownload(for values: UbiquitousItemState) -> Bool {
        guard !values.isDownloading else {
            return false
        }

        switch values.downloadingStatus {
        case .current, .downloaded:
            return false
        case .notDownloaded:
            return true
        default:
            return !values.downloadRequested
        }
    }

    private func shouldRetryDownloadRequest(
        lastRequest: ContinuousClock.Instant?,
        now: ContinuousClock.Instant
    ) -> Bool {
        guard let lastRequest else {
            return true
        }

        return now - lastRequest >= retryDownloadRequestInterval
    }
}
