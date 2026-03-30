import Foundation

public struct GIFScanner: Sendable {
    public init() {}

    public func scanDroppedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var results: [URL] = []

        for url in urls {
            for gifURL in gifURLs(from: url) {
                let normalizedURL = gifURL.resolvingSymlinksInPath().standardizedFileURL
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
            guard fileURL.pathExtension.lowercased() == "gif" else {
                continue
            }
            matches.append(fileURL.resolvingSymlinksInPath().standardizedFileURL)
        }

        return matches.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
