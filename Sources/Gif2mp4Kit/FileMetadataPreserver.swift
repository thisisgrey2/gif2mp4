import Darwin
import Foundation

struct FileMetadataPreserver: Sendable {
    private let resourceKeys: Set<URLResourceKey> = [
        .creationDateKey,
        .contentModificationDateKey,
        .contentAccessDateKey,
        .isHiddenKey,
        .hasHiddenExtensionKey,
        .labelNumberKey,
        .tagNamesKey,
    ]

    func preserveMetadata(from sourceURL: URL, to destinationURL: URL) {
        let normalizedSourceURL = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        let normalizedDestinationURL = destinationURL.resolvingSymlinksInPath().standardizedFileURL

        copyPlatformMetadata(from: normalizedSourceURL, to: normalizedDestinationURL)
        copyResourceValues(from: normalizedSourceURL, to: normalizedDestinationURL)
    }

    private func copyPlatformMetadata(from sourceURL: URL, to destinationURL: URL) {
        let result = sourceURL.withUnsafeFileSystemRepresentation { sourcePath -> Int in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else {
                    return -1
                }

                return Int(copyfile(sourcePath, destinationPath, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)))
            }
        }

        guard result == 0 else {
            return
        }
    }

    private func copyResourceValues(from sourceURL: URL, to destinationURL: URL) {
        guard let sourceValues = try? sourceURL.resourceValues(forKeys: resourceKeys) else {
            return
        }

        var destinationValues = URLResourceValues()
        var mutableDestinationURL = destinationURL
        destinationValues.creationDate = sourceValues.creationDate
        destinationValues.contentModificationDate = sourceValues.contentModificationDate
        destinationValues.contentAccessDate = sourceValues.contentAccessDate
        destinationValues.isHidden = sourceValues.isHidden
        destinationValues.hasHiddenExtension = sourceValues.hasHiddenExtension
        destinationValues.labelNumber = sourceValues.labelNumber

        try? mutableDestinationURL.setResourceValues(destinationValues)
    }
}
