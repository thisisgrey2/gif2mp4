import Foundation

public struct GIFScanner: Sendable {
    public init() {}

    @concurrent
    func prepare(_ urls: [URL], settings: ConversionSettings) async -> (jobs: [ConversionJob], keys: Set<String>) {
        var keys = Set<String>()
        var jobs: [ConversionJob] = []
        for url in scanDroppedURLs(urls) {
            if Task.isCancelled { break }
            keys.insert(url.path.lowercased())
            var info = stat()
            if stat(url.path, &info) == 0 {
                let identity = "\(info.st_dev):\(info.st_ino)"
                guard keys.insert(identity).inserted else { continue }
            }
            jobs.append(ConversionJob(sourceURL: url, settings: settings, status: .queued))
        }
        return (jobs, keys)
    }

    public func scanDroppedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var results: [URL] = []

        for url in urls {
            if Task.isCancelled { return [] }
            for gifURL in gifURLs(from: url) {
                if Task.isCancelled { return [] }
                let normalizedURL = gifURL.resolvingSymlinksInPath().standardizedFileURL
                guard normalizedURL.pathExtension.lowercased() == "gif" else { continue }
                let key = normalizedURL.path.lowercased()
                if seen.insert(key).inserted {
                    results.append(normalizedURL)
                }
            }
        }

        return results
    }

    private func gifURLs(from url: URL) -> [URL] {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else {
            return []
        }

        if values.isDirectory == true {
            return recursiveGIFs(in: url)
        }

        return url.pathExtension.lowercased() == "gif" ? [url] : []
    }

    private func recursiveGIFs(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var matches: [URL] = []
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { return [] }
            guard fileURL.pathExtension.lowercased() == "gif" else {
                continue
            }
            matches.append(fileURL.resolvingSymlinksInPath().standardizedFileURL)
        }

        return matches.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
