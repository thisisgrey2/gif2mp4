import Foundation

public enum Gif2mp4AppSupport {
    public static let appName = "Gif2mp4"
    public static let bundleIdentifier = "com.grey.gif2mp4"
    public static let commandName = "gif2mp4"
    public static let bundledCLIExecutableName = "gif2mp4-cli"

    public static let useHEVCDefaultsKey = "Gif2mp4.useHEVC"
    public static let keepOriginalsDefaultsKey = "Gif2mp4.keepOriginals"
    public static let highQualityDefaultsKey = "Gif2mp4.highQuality"
    public static let currentAppBundlePathDefaultsKey = "Gif2mp4.currentAppBundlePath"

    public static let wrapperInstallURL = URL(fileURLWithPath: "/usr/local/bin/\(commandName)")

    public static func sharedDefaults() -> UserDefaults {
        if Bundle.main.bundleIdentifier == bundleIdentifier {
            return .standard
        }

        return UserDefaults(suiteName: bundleIdentifier) ?? .standard
    }

    public static func applicationSupportDirectoryURL(
        fileManager: FileManager = .default
    ) -> URL {
        let baseURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseURL.appendingPathComponent(appName, isDirectory: true)
    }

    public static func cliStateFileURL(fileManager: FileManager = .default) -> URL {
        applicationSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("cli-state.env")
    }

    public static func bundledCLIURL(forAppBundlePath bundlePath: String) -> URL {
        URL(fileURLWithPath: bundlePath, isDirectory: true)
            .appendingPathComponent("Contents/MacOS/\(bundledCLIExecutableName)")
    }
}

public struct SavedSpaceSummary: Equatable, Sendable {
    public let originalBytes: Int64
    public let convertedBytes: Int64

    public init(originalBytes: Int64, convertedBytes: Int64) {
        self.originalBytes = originalBytes
        self.convertedBytes = convertedBytes
    }

    public var savedBytes: Int64 {
        originalBytes - convertedBytes
    }

    public var savingsRatio: Double {
        guard originalBytes > 0 else {
            return 0
        }
        return Double(savedBytes) / Double(originalBytes)
    }

    public var displayString: String {
        let percentFormatter = NumberFormatter()
        percentFormatter.numberStyle = .percent
        percentFormatter.maximumFractionDigits = 0
        percentFormatter.minimumFractionDigits = 0
        let savingsPercent = percentFormatter.string(from: NSNumber(value: savingsRatio)) ?? "0%"

        return "Original size \(formatFileSize(originalBytes)), Converted size \(formatFileSize(convertedBytes)). Total savings \(savingsPercent) (\(formatFileSize(abs(savedBytes))))"
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let absoluteBytes = Double(abs(bytes))
        let units = ["bytes", "KB", "MB", "GB", "TB"]
        var value = absoluteBytes
        var unitIndex = 0

        while value >= 1024, unitIndex < units.count - 1 {
            value /= 1024
            unitIndex += 1
        }

        if unitIndex == 0 {
            return "\(Int(value)) \(units[unitIndex])"
        }

        return String(format: "%.2f %@", value, units[unitIndex])
    }
}

public struct ConversionPreferenceValues: Equatable, Sendable {
    public var useHEVC: Bool
    public var keepOriginals: Bool
    public var highQuality: Bool

    public init(
        useHEVC: Bool = true,
        keepOriginals: Bool = false,
        highQuality: Bool = false
    ) {
        self.useHEVC = useHEVC
        self.keepOriginals = keepOriginals
        self.highQuality = highQuality
    }

    public func makeSettings(isHEVCAvailable: Bool) -> ConversionSettings {
        ConversionSettings(
            codec: useHEVC && isHEVCAvailable ? .hevc : .h264,
            keepOriginals: keepOriginals,
            highQuality: highQuality
        )
    }
}

public final class ConversionPreferencesStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = Gif2mp4AppSupport.sharedDefaults()) {
        self.defaults = defaults
    }

    public func load() -> ConversionPreferenceValues {
        ConversionPreferenceValues(
            useHEVC: defaults.object(forKey: Gif2mp4AppSupport.useHEVCDefaultsKey) as? Bool ?? true,
            keepOriginals: defaults.object(forKey: Gif2mp4AppSupport.keepOriginalsDefaultsKey) as? Bool ?? false,
            highQuality: defaults.object(forKey: Gif2mp4AppSupport.highQualityDefaultsKey) as? Bool ?? false
        )
    }

    public func saveUseHEVC(_ value: Bool) {
        defaults.set(value, forKey: Gif2mp4AppSupport.useHEVCDefaultsKey)
    }

    public func saveKeepOriginals(_ value: Bool) {
        defaults.set(value, forKey: Gif2mp4AppSupport.keepOriginalsDefaultsKey)
    }

    public func saveHighQuality(_ value: Bool) {
        defaults.set(value, forKey: Gif2mp4AppSupport.highQualityDefaultsKey)
    }
}

public enum FileSizeUtilities {
    public static func fileSize(at url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.size] as? Int64
    }

    public static func savedSpaceSummary(
        sourceSizes: [Int64?],
        outputSizes: [Int64?]
    ) -> SavedSpaceSummary? {
        let originalTotal = sourceSizes.compactMap { $0 }.reduce(0, +)
        let convertedTotal = outputSizes.compactMap { $0 }.reduce(0, +)

        guard originalTotal > 0, convertedTotal > 0 else {
            return nil
        }

        return SavedSpaceSummary(
            originalBytes: originalTotal,
            convertedBytes: convertedTotal
        )
    }
}
