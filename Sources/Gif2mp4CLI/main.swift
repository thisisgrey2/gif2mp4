import Darwin
import Foundation
import Gif2mp4Kit

struct CLIConfiguration {
    let inputs: [URL]
    let settings: ConversionSettings
    let showHelp: Bool
}

@main
struct Gif2mp4CLI {
    static func main() async {
        do {
            let configuration = try parseConfiguration(arguments: Array(CommandLine.arguments.dropFirst()))
            if configuration.showHelp {
                printHelp()
                exit(EXIT_SUCCESS)
            }

            guard !configuration.inputs.isEmpty else {
                printHelp()
                exit(EXIT_FAILURE)
            }

            let runner = BatchConversionRunner()
            let summary = await runner.run(inputs: configuration.inputs, settings: configuration.settings) { progress in
                let result = progress.latestResult
                if let outputURL = result.outputURL {
                    print("[\(progress.completedCount)/\(progress.totalCount)] Converted \(result.sourceURL.lastPathComponent) -> \(outputURL.lastPathComponent)")
                } else if result.isSkipped {
                    print("[\(progress.completedCount)/\(progress.totalCount)] Skipped \(result.sourceURL.lastPathComponent): \(result.message)")
                } else {
                    print("[\(progress.completedCount)/\(progress.totalCount)] Failed \(result.sourceURL.lastPathComponent): \(result.message)")
                }
            }

            if summary.scannedURLs.isEmpty {
                fputs("No GIF files were found in the provided paths.\n", stderr)
                exit(EXIT_FAILURE)
            }

            print("Converted \(summary.convertedCount), Skipped \(summary.skippedCount), Failed \(summary.failedCount)")
            if let savedSpaceSummary = summary.savedSpaceSummary?.displayString {
                print(savedSpaceSummary)
            } else {
                print("Saved space 0")
            }

            exit(summary.failedCount == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func parseConfiguration(arguments: [String]) throws -> CLIConfiguration {
        let preferences = ConversionPreferencesStore().load()
        let isHEVCAvailable = VideoCodec.hevc.isAvailable

        var useHEVC = preferences.useHEVC
        var keepOriginals = preferences.keepOriginals
        var highQuality = preferences.highQuality
        var inputs: [URL] = []
        var showHelp = false

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]

            switch argument {
            case "--help", "-h":
                showHelp = true
            case "--hevc":
                useHEVC = true
            case "--h264":
                useHEVC = false
            case "--keep-originals":
                keepOriginals = true
            case "--delete-originals":
                keepOriginals = false
            case "--high-quality":
                highQuality = true
            case "--standard-quality":
                highQuality = false
            default:
                if argument.hasPrefix("-") {
                    throw CLIError.unsupportedFlag(argument)
                }
                inputs.append(URL(fileURLWithPath: argument))
            }

            index += 1
        }

        let settings = ConversionPreferenceValues(
            useHEVC: useHEVC,
            keepOriginals: keepOriginals,
            highQuality: highQuality
        ).makeSettings(isHEVCAvailable: isHEVCAvailable)

        return CLIConfiguration(
            inputs: inputs,
            settings: settings,
            showHelp: showHelp
        )
    }

    private static func printHelp() {
        print(
            """
            Gif2mp4 terminal command

            Usage:
              \(Gif2mp4AppSupport.commandName) <file-or-folder> [more paths...] [options]

            Options:
              --hevc               Use HEVC (H.265)
              --h264               Use H.264
              --keep-originals     Keep the source GIF files
              --delete-originals   Delete source GIF files after successful conversion
              --high-quality       Double the bitrate target
              --standard-quality   Use the default bitrate target
              --help, -h           Show this help

            The command inherits the app's saved toggle settings by default.
            Launch Gif2mp4.app once after installing or moving it so the terminal command can refresh automatically.
            """
        )
    }
}

enum CLIError: LocalizedError {
    case unsupportedFlag(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFlag(let flag):
            return "Unsupported option: \(flag)"
        }
    }
}
