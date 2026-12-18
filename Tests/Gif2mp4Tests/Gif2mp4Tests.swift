import Testing
import AVFoundation
import CoreGraphics
import Darwin
import Foundation
@testable import Gif2mp4Kit
import ImageIO
import UniformTypeIdentifiers

@Test func scannerRecursivelyFindsGIFsAndDedupes() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let topLevelGIF = tempDirectory.appendingPathComponent("top.gif")
    let nestedDirectory = tempDirectory.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
    let nestedGIF = nestedDirectory.appendingPathComponent("deep.GIF")
    let ignoredFile = nestedDirectory.appendingPathComponent("note.txt")

    try Data("gif".utf8).write(to: topLevelGIF)
    try Data("gif".utf8).write(to: nestedGIF)
    try Data("txt".utf8).write(to: ignoredFile)

    let scanner = GIFScanner()
    let results = scanner.scanDroppedURLs([tempDirectory, topLevelGIF])
    let normalizedTopLevelGIF = topLevelGIF.resolvingSymlinksInPath().standardizedFileURL
    let normalizedNestedGIF = nestedGIF.resolvingSymlinksInPath().standardizedFileURL

    #expect(results.count == 2)
    #expect(results.contains(normalizedTopLevelGIF))
    #expect(results.contains(normalizedNestedGIF))
}

@Test func uniqueOutputURLAddsNumericSuffixes() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("sample.gif")
    try Data("gif".utf8).write(to: gifURL)
    try Data().write(to: tempDirectory.appendingPathComponent("sample.mp4"))
    try Data().write(to: tempDirectory.appendingPathComponent("sample 2.mp4"))

    let service = GIFConversionService()
    let outputURL = service.uniqueOutputURL(for: gifURL)

    #expect(outputURL.lastPathComponent == "sample 3.mp4")
}

@Test func reservedMoveProtectsExistingFilesAndCleansUpOnFailure() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let temporary = directory.appendingPathComponent(".temporary.mp4")
    let destination = directory.appendingPathComponent("video.mp4")
    let service = GIFConversionService()

    #expect(throws: POSIXError(.ENOENT)) {
        try service.moveUsingReservation(from: temporary, to: destination)
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    let original = Data("first".utf8)
    try original.write(to: temporary)
    try service.moveUsingReservation(from: temporary, to: destination)
    #expect(!FileManager.default.fileExists(atPath: temporary.path))

    let second = Data("second".utf8)
    try second.write(to: temporary)
    #expect(throws: POSIXError(.EEXIST)) {
        try service.moveUsingReservation(from: temporary, to: destination)
    }
    #expect(try Data(contentsOf: destination) == original)
    #expect(try Data(contentsOf: temporary) == second)
}

@Test func wrapperScriptUsesLatestSavedAppPath() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let stateFileURL = tempDirectory.appendingPathComponent("cli-state.env")
    let wrapperURL = tempDirectory.appendingPathComponent("gif2mp4")
    let appOneURL = try makeFakeBundledCLIApp(
        named: "Gif2mp4 One.app",
        marker: "app-one",
        in: tempDirectory
    )
    let appTwoURL = try makeFakeBundledCLIApp(
        named: "Gif2mp4 Two.app",
        marker: "app-two",
        in: tempDirectory
    )

    let stateStore = CLIInstallationStateStore(
        defaults: UserDefaults(suiteName: "Gif2mp4Tests.\(UUID().uuidString)")!,
        stateFileURL: stateFileURL
    )
    let wrapper = CLIWrapperScriptBuilder().makeScript(
        stateFileURL: stateFileURL,
        wrapperURL: wrapperURL
    )
    try wrapper.write(to: wrapperURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

    try stateStore.save(CLIInstallationState(appBundlePath: appOneURL.path))
    let firstRun = try runProcess(executableURL: wrapperURL, arguments: ["alpha.gif"])
    #expect(firstRun.status == 0)
    #expect(firstRun.output.contains("app-one"))
    #expect(firstRun.output.contains("alpha.gif"))

    try stateStore.save(CLIInstallationState(appBundlePath: appTwoURL.path))
    let secondRun = try runProcess(executableURL: wrapperURL, arguments: ["beta.gif"])
    #expect(secondRun.status == 0)
    #expect(secondRun.output.contains("app-two"))
    #expect(secondRun.output.contains("beta.gif"))
}

@Test func wrapperScriptDeletesItselfWhenSavedAppIsMissing() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let stateFileURL = tempDirectory.appendingPathComponent("cli-state.env")
    let wrapperURL = tempDirectory.appendingPathComponent("gif2mp4")
    let missingAppURL = tempDirectory.appendingPathComponent("Missing.app")

    let stateStore = CLIInstallationStateStore(
        defaults: UserDefaults(suiteName: "Gif2mp4Tests.\(UUID().uuidString)")!,
        stateFileURL: stateFileURL
    )
    try stateStore.save(CLIInstallationState(appBundlePath: missingAppURL.path))

    let wrapper = CLIWrapperScriptBuilder().makeScript(
        stateFileURL: stateFileURL,
        wrapperURL: wrapperURL
    )
    try wrapper.write(to: wrapperURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

    let result = try runProcess(executableURL: wrapperURL)

    #expect(result.status != 0)
    #expect(result.output.contains("Reopen Gif2mp4.app to reinstall"))
    #expect(!FileManager.default.fileExists(atPath: wrapperURL.path))
}

@Test func cliSupportManagerSkipsReinstallWhenWrapperIsAlreadyCurrent() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let wrapperURL = tempDirectory.appendingPathComponent("gif2mp4")
    let stateFileURL = tempDirectory.appendingPathComponent("cli-state.env")
    let suiteName = "Gif2mp4Tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let stateStore = CLIInstallationStateStore(
        defaults: defaults,
        stateFileURL: stateFileURL
    )
    let manager = CLISupportManager(
        stateStore: stateStore,
        wrapperInstallURL: wrapperURL,
        stateFileURL: stateFileURL,
        authorizationInstaller: { _, _ in
            Issue.record("Authorization installer should not run when the wrapper is already current.")
        }
    )

    let bundleURL = tempDirectory.appendingPathComponent("Gif2mp4.app", isDirectory: true)
    let wrapperContents = CLIWrapperScriptBuilder().makeScript(
        stateFileURL: stateFileURL,
        wrapperURL: wrapperURL
    )
    try stateStore.save(CLIInstallationState(appBundlePath: bundleURL.path))
    try wrapperContents.write(to: wrapperURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

    let firstAttributes = try FileManager.default.attributesOfItem(atPath: wrapperURL.path)
    let firstModificationDate = try #require(firstAttributes[.modificationDate] as? Date)

    Thread.sleep(forTimeInterval: 1.1)

    let result = manager.refreshForCurrentApp(bundleURL: bundleURL)
    #expect(result == .installed)

    let secondAttributes = try FileManager.default.attributesOfItem(atPath: wrapperURL.path)
    let secondModificationDate = try #require(secondAttributes[.modificationDate] as? Date)
    #expect(secondModificationDate == firstModificationDate)
}

@Test func metadataPreserverCopiesDatesAndExtendedAttributes() throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    var sourceURL = tempDirectory.appendingPathComponent("source.gif")
    let destinationURL = tempDirectory.appendingPathComponent("destination.mp4")
    try Data("source".utf8).write(to: sourceURL)
    try Data("destination".utf8).write(to: destinationURL)

    let creationDate = Date(timeIntervalSince1970: 1_700_000_000)
    let modificationDate = Date(timeIntervalSince1970: 1_700_123_456)
    try FileManager.default.setAttributes(
        [
            .creationDate: creationDate,
            .modificationDate: modificationDate,
        ],
        ofItemAtPath: sourceURL.path
    )
    try setExtendedAttribute(
        named: "com.example.gif2mp4-test",
        data: Data("metadata".utf8),
        for: sourceURL
    )

    var values = URLResourceValues()
    values.tagNames = ["Gif2mp4 Test"]
    values.labelNumber = 6
    try sourceURL.setResourceValues(values)

    let preserver = FileMetadataPreserver()
    preserver.preserveMetadata(from: sourceURL, to: destinationURL)

    let destinationAttributes = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
    #expect(destinationAttributes[.creationDate] as? Date == creationDate)
    #expect(destinationAttributes[.modificationDate] as? Date == modificationDate)
    #expect(try extendedAttribute(named: "com.example.gif2mp4-test", for: destinationURL) == Data("metadata".utf8))

    let sourceValues = try sourceURL.resourceValues(forKeys: [.labelNumberKey, .tagNamesKey])
    let destinationValues = try destinationURL.resourceValues(forKeys: [.labelNumberKey, .tagNamesKey])
    if let sourceLabelNumber = sourceValues.labelNumber {
        #expect(destinationValues.labelNumber == sourceLabelNumber)
    }
    if let sourceTags = sourceValues.tagNames, !sourceTags.isEmpty {
        #expect(destinationValues.tagNames == sourceTags)
    }
}

@MainActor
@Test func savedSpaceSummaryAggregatesCompletedConversions() {
    let viewModel = ConversionViewModel()
    viewModel.jobs = [
        ConversionJob(
            sourceURL: URL(fileURLWithPath: "/tmp/one.gif"),
            settings: ConversionSettings(codec: .hevc),
            status: .succeeded,
            outputURL: URL(fileURLWithPath: "/tmp/one.mp4"),
            sourceFileSize: 5_540_000,
            outputFileSize: 1_850_000
        ),
        ConversionJob(
            sourceURL: URL(fileURLWithPath: "/tmp/two.gif"),
            settings: ConversionSettings(codec: .hevc),
            status: .failed
        ),
    ]

    let summary = viewModel.savedSpaceSummary

    #expect(summary == "Original size 5.28 MB, Converted size 1.76 MB. Total savings 67% (3.52 MB)")
}

@MainActor
@Test func conversionOptionsPersistAcrossViewModelInstances() {
    let suiteName = "Gif2mp4Tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let firstViewModel = ConversionViewModel(defaults: defaults)
    firstViewModel.useHEVC = false
    firstViewModel.keepOriginals = true
    firstViewModel.highQuality = true

    let secondViewModel = ConversionViewModel(defaults: defaults)

    #expect(!secondViewModel.useHEVC)
    #expect(secondViewModel.keepOriginals)
    #expect(secondViewModel.highQuality)
}

@Test func convertGIFProducesH264MP4() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("animated.gif")
    try writeAnimatedGIF(to: gifURL)

    let service = GIFConversionService()
    let outputURL = try await service.convertGIF(at: gifURL, codec: .h264)

    #expect(FileManager.default.fileExists(atPath: outputURL.path))
    let codec = try await codecType(for: outputURL)
    #expect(codec == kCMVideoCodecType_H264)
}

@Test func cancellingConversionRemovesOutputFile() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("cancelled.gif")
    try writeAnimatedGIF(to: gifURL)

    let service = GIFConversionService()
    let task = Task {
        try await service.convertGIF(at: gifURL, codec: .h264)
    }
    task.cancel()

    do {
        _ = try await task.value
        Issue.record("Expected the cancelled conversion to throw CancellationError.")
    } catch is CancellationError {
        // Expected: the detached worker receives cancellation from its caller.
    }

    #expect(!FileManager.default.fileExists(atPath: tempDirectory.appendingPathComponent("cancelled.mp4").path))
    let directoryContents = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
    #expect(!directoryContents.contains { $0.contains(".gif2mp4-") })
}

@Test func convertedVideoPreservesGIFFrameTiming() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("timing.gif")
    try writeAnimatedGIF(to: gifURL, frameDelays: [0.05, 0.12])

    let outputURL = try await GIFConversionService().convertGIF(at: gifURL, codec: .h264)
    let duration = try await AVURLAsset(url: outputURL).load(.duration).seconds

    #expect(abs(duration - 0.17) < 0.02)
}

@Test func singleFrameGIFIsSkippedInsteadOfConverted() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("single-frame.gif")
    try writeSingleFrameGIF(to: gifURL)

    let service = GIFConversionService()

    do {
        _ = try await service.convertGIF(at: gifURL, codec: .h264)
        Issue.record("Expected single-frame GIF conversion to be skipped.")
    } catch let error as GIFConversionError {
        #expect(error == .notAnimated)
    }

    let outputURL = tempDirectory.appendingPathComponent("single-frame.mp4")
    #expect(!FileManager.default.fileExists(atPath: outputURL.path))
}

@Test func highQualityDoublesBitrateForBothCodecs() {
    let service = GIFConversionService()
    let size = CGSize(width: 320, height: 240)

    #expect(service.averageBitRate(for: size, codec: .h264, highQuality: true) == service.averageBitRate(for: size, codec: .h264, highQuality: false) * 2)
    #expect(service.averageBitRate(for: size, codec: .hevc, highQuality: true) == service.averageBitRate(for: size, codec: .hevc, highQuality: false) * 2)
}

@Test func iCloudDownloaderRequestsDownloadAndWaitsUntilFileIsCurrent() async throws {
    let url = URL(fileURLWithPath: "/tmp/cloud.gif")
    let state = FakeUbiquitousState([
        .cloudPlaceholder,
        .downloading,
        .current,
    ])

    let downloader = UbiquitousItemDownloader(
        resourceValuesProvider: { _ in try state.nextValues() },
        downloadStarter: { _ in state.recordDownloadRequest() },
        fileReadinessChecker: { _ in true },
        sleeper: { _ in }
    )

    let preparedURL = try await downloader.prepareFile(at: url)

    #expect(preparedURL == url)
    #expect(state.downloadRequestCount == 1)
}

@Test func iCloudDownloaderTimesOutWhenFileNeverArrives() async throws {
    let url = URL(fileURLWithPath: "/tmp/cloud-timeout.gif")
    let state = FakeUbiquitousState(Array(repeating: .downloading, count: 8))

    let downloader = UbiquitousItemDownloader(
        resourceValuesProvider: { _ in try state.nextValues() },
        downloadStarter: { _ in state.recordDownloadRequest() },
        fileReadinessChecker: { _ in false },
        sleeper: { _ in },
        timeout: .milliseconds(1),
        pollInterval: .zero
    )

    do {
        _ = try await downloader.prepareFile(at: url)
        Issue.record("Expected the downloader to time out while waiting for the iCloud file.")
    } catch let error as GIFConversionError {
        #expect(error == .iCloudDownloadTimedOut)
    }
}

@Test func prefetchInputFilesRequestsDownloadsForAllCloudPlaceholders() async throws {
    let urls = [
        URL(fileURLWithPath: "/tmp/cloud-1.gif"),
        URL(fileURLWithPath: "/tmp/cloud-2.gif"),
        URL(fileURLWithPath: "/tmp/cloud-3.gif"),
        URL(fileURLWithPath: "/tmp/cloud-4.gif"),
    ]
    let recorder = DownloadRequestRecorder()
    let downloader = UbiquitousItemDownloader(
        resourceValuesProvider: { _ in
            UbiquitousItemState(
                isUbiquitousItem: true,
                downloadingStatus: .notDownloaded,
                isDownloading: false,
                downloadRequested: false,
                downloadingErrorDescription: nil
            )
        },
        downloadStarter: { url in recorder.record(url) }
    )
    let service = GIFConversionService(framesPerSecond: 30, itemDownloader: downloader)

    await service.prefetchInputFilesIfNeeded(at: urls)

    #expect(Set(recorder.requestedURLs) == Set(urls))
}

@MainActor
@Test func deletingOriginalsRemovesSourceGIFAfterSuccess() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("delete-me.gif")
    try writeAnimatedGIF(to: gifURL)

    let viewModel = ConversionViewModel()
    await viewModel.enqueueDroppedURLs([gifURL], settings: ConversionSettings(codec: .h264, keepOriginals: false))
    try await waitUntilFinished(viewModel)

    #expect(!FileManager.default.fileExists(atPath: gifURL.path))
    #expect(viewModel.failedCount == 0)
    #expect(viewModel.succeededCount == 1)
    #expect(viewModel.jobs.first?.outputURL != nil)
}

@MainActor
@Test func singleFrameGIFIsMarkedSkippedInViewModel() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("single-frame.gif")
    try writeSingleFrameGIF(to: gifURL)

    let viewModel = ConversionViewModel()
    await viewModel.enqueueDroppedURLs([gifURL], settings: ConversionSettings(codec: .h264))
    try await waitUntilFinished(viewModel)

    #expect(viewModel.succeededCount == 0)
    #expect(viewModel.failedCount == 0)
    #expect(viewModel.skippedCount == 1)
    #expect(viewModel.jobs.first?.status == .skipped)
    #expect(viewModel.jobs.first?.outputURL == nil)
    #expect(viewModel.jobs.first?.message == GIFConversionError.notAnimated.localizedDescription)
}

@MainActor
@Test func droppingMoreGIFsWhileRunningAppendsThemToCurrentQueue() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let firstGIF = tempDirectory.appendingPathComponent("first.gif")
    let secondGIF = tempDirectory.appendingPathComponent("second.gif")
    try writeAnimatedGIF(to: firstGIF)
    try writeAnimatedGIF(to: secondGIF)

    let viewModel = ConversionViewModel()
    await viewModel.enqueueDroppedURLs([firstGIF], settings: ConversionSettings(codec: .h264))
    try await waitUntilConverting(viewModel)

    await viewModel.enqueueDroppedURLs([secondGIF], settings: ConversionSettings(codec: .h264, keepOriginals: true, highQuality: true))
    try await waitUntilFinished(viewModel)

    #expect(viewModel.failedCount == 0)
    #expect(viewModel.succeededCount == 2)
    #expect(viewModel.jobs.count == 2)
    #expect(viewModel.jobs[1].settings.highQuality)
}

@MainActor
@Test func cancellingBatchClearsQueuedAndCurrentWork() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let firstGIF = tempDirectory.appendingPathComponent("first.gif")
    let secondGIF = tempDirectory.appendingPathComponent("second.gif")
    try writeAnimatedGIF(to: firstGIF)
    try writeAnimatedGIF(to: secondGIF)

    let viewModel = ConversionViewModel()
    await viewModel.enqueueDroppedURLs([firstGIF, secondGIF], settings: ConversionSettings(codec: .h264))
    try await waitUntilConverting(viewModel)

    viewModel.cancelActiveBatch()
    try await waitUntilFinished(viewModel)

    #expect(viewModel.queuedCount == 0)
    #expect(viewModel.convertingCount == 0)
    #expect(viewModel.totalCount <= 1)
}

@Test func convertedVideoKeepsFrameOrientation() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("orientation.gif")
    try writeOrientationGIF(to: gifURL)

    let service = GIFConversionService()
    let outputURL = try await service.convertGIF(at: gifURL, codec: .h264)
    let frameImage = try await firstFrameImage(from: outputURL)

    let topSample = try pixelColor(in: frameImage, x: 16, y: 6)
    let bottomSample = try pixelColor(in: frameImage, x: 16, y: 18)

    #expect(topSample.red > topSample.blue)
    #expect(bottomSample.blue > bottomSample.red)
}

@Test func convertedVideoPreservesMutedBlueGrayBalance() async throws {
    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("muted-blue.gif")
    let targetColor = CGColor(srgbRed: 0.26, green: 0.30, blue: 0.40, alpha: 1)
    try writeAnimatedGIF(to: gifURL, colors: [targetColor, targetColor])

    let service = GIFConversionService()
    let outputURL = try await service.convertGIF(at: gifURL, codec: .h264)
    let frameImage = try await firstFrameImage(from: outputURL)

    let sample = try pixelColor(in: frameImage, x: 16, y: 12)

    #expect(sample.blue > sample.green)
    #expect(sample.green >= sample.red)
}

@Test func convertGIFProducesHEVCMP4WhenAvailable() async throws {
    guard VideoCodec.hevc.isAvailable else {
        return
    }

    let tempDirectory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: tempDirectory) }

    let gifURL = tempDirectory.appendingPathComponent("animated.gif")
    try writeAnimatedGIF(to: gifURL)

    let service = GIFConversionService()
    let outputURL = try await service.convertGIF(at: gifURL, codec: .hevc)

    #expect(FileManager.default.fileExists(atPath: outputURL.path))
    let codec = try await codecType(for: outputURL)
    #expect(codec == kCMVideoCodecType_HEVC)
}

private func makeTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func makeFakeBundledCLIApp(named name: String, marker: String, in directory: URL) throws -> URL {
    let appURL = directory.appendingPathComponent(name, isDirectory: true)
    let executableURL = appURL
        .appendingPathComponent("Contents/MacOS", isDirectory: true)
        .appendingPathComponent(Gif2mp4AppSupport.bundledCLIExecutableName)

    try FileManager.default.createDirectory(
        at: executableURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )

    let script = """
    #!/bin/zsh
    print \(marker) "$@"
    """
    try script.write(to: executableURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
    return appURL
}

private func runProcess(executableURL: URL, arguments: [String] = []) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments

    let outputPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = outputPipe

    try process.run()
    process.waitUntilExit()

    let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: outputData, encoding: .utf8) ?? ""
    return (process.terminationStatus, output)
}

private func writeAnimatedGIF(
    to url: URL,
    colors: [CGColor] = [
        CGColor(red: 1, green: 0, blue: 0, alpha: 1),
        CGColor(red: 0, green: 0.35, blue: 1, alpha: 1),
    ],
    frameDelays: [Double]? = nil
) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, colors.count, nil) else {
        throw GIFConversionError.invalidGIF
    }

    let gifProperties: [CFString: Any] = [
        kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFLoopCount: 0,
        ],
    ]
    CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)

    if let frameDelays {
        guard frameDelays.count == colors.count else {
            throw GIFConversionError.invalidGIF
        }
    }

    for (index, color) in colors.enumerated() {
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelays?[index] ?? 0.1,
            ],
        ]
        CGImageDestinationAddImage(destination, try solidImage(color: color), frameProperties as CFDictionary)
    }

    guard CGImageDestinationFinalize(destination) else {
        throw GIFConversionError.invalidGIF
    }
}

private func writeSingleFrameGIF(to url: URL) throws {
    try writeAnimatedGIF(
        to: url,
        colors: [CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)]
    )
}

private func writeOrientationGIF(to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil) else {
        throw GIFConversionError.invalidGIF
    }

    let frameProperties: [CFString: Any] = [
        kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: 0.1,
        ],
    ]

    let frameImage = try orientationImage()
    CGImageDestinationAddImage(destination, frameImage, frameProperties as CFDictionary)
    CGImageDestinationAddImage(destination, frameImage, frameProperties as CFDictionary)

    guard CGImageDestinationFinalize(destination) else {
        throw GIFConversionError.invalidGIF
    }
}

private func solidImage(color: CGColor) throws -> CGImage {
    let width = 32
    let height = 24
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw GIFConversionError.invalidGIF
    }

    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    guard let image = context.makeImage() else {
        throw GIFConversionError.invalidGIF
    }

    return image
}

private func orientationImage() throws -> CGImage {
    let width = 32
    let height = 24
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw GIFConversionError.invalidGIF
    }

    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))

    guard let image = context.makeImage() else {
        throw GIFConversionError.invalidGIF
    }

    return image
}

private func codecType(for url: URL) async throws -> CMVideoCodecType {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(tracks.first)
    let descriptions = try await track.load(.formatDescriptions)
    let description = try #require(descriptions.first)
    return CMFormatDescriptionGetMediaSubType(description)
}

private func firstFrameImage(from url: URL) async throws -> CGImage {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    let result = try await generator.image(at: .zero)
    return result.image
}

private func pixelColor(in image: CGImage, x: Int, y: Int) throws -> (red: UInt8, green: UInt8, blue: UInt8) {
    guard
        x >= 0, y >= 0,
        x < image.width,
        y < image.height
    else {
        throw GIFConversionError.invalidGIF
    }

    var pixel = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw GIFConversionError.invalidGIF
    }

    context.interpolationQuality = .none
    context.translateBy(x: CGFloat(-x), y: CGFloat(y - image.height + 1))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

    return (
        red: pixel[0],
        green: pixel[1],
        blue: pixel[2]
    )
}

private func setExtendedAttribute(named name: String, data: Data, for url: URL) throws {
    let result = data.withUnsafeBytes { bytes in
        setxattr(url.path, name, bytes.baseAddress, data.count, 0, 0)
    }

    guard result == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func extendedAttribute(named name: String, for url: URL) throws -> Data {
    let size = getxattr(url.path, name, nil, 0, 0, 0)
    guard size >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    var data = Data(count: size)
    let result = data.withUnsafeMutableBytes { bytes in
        getxattr(url.path, name, bytes.baseAddress, size, 0, 0)
    }

    guard result >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    return data
}

@MainActor
private func waitUntilFinished(_ viewModel: ConversionViewModel) async throws {
    let deadline = Date().addingTimeInterval(5)
    while viewModel.isProcessing {
        if Date() > deadline {
            throw GIFConversionError.appendFailed
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private func waitUntilConverting(_ viewModel: ConversionViewModel) async throws {
    let deadline = Date().addingTimeInterval(5)
    while viewModel.convertingCount == 0 {
        if Date() > deadline {
            throw GIFConversionError.appendFailed
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private final class FakeUbiquitousState: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [FakeUbiquitousSnapshot]
    private var currentSnapshot: FakeUbiquitousSnapshot
    private(set) var downloadRequestCount = 0

    init(_ snapshots: [FakeUbiquitousSnapshot]) {
        self.snapshots = snapshots
        self.currentSnapshot = snapshots.last ?? .current
    }

    func nextValues() throws -> UbiquitousItemState {
        lock.lock()
        defer { lock.unlock() }
        if !snapshots.isEmpty {
            currentSnapshot = snapshots.removeFirst()
        }
        return currentSnapshot.makeValues()
    }

    func recordDownloadRequest() {
        lock.lock()
        defer { lock.unlock() }
        downloadRequestCount += 1
    }
}

private enum FakeUbiquitousSnapshot {
    case cloudPlaceholder
    case downloading
    case current

    func makeValues() -> UbiquitousItemState {
        switch self {
        case .cloudPlaceholder:
            return UbiquitousItemState(
                isUbiquitousItem: true,
                downloadingStatus: .notDownloaded,
                isDownloading: false,
                downloadRequested: false,
                downloadingErrorDescription: nil
            )
        case .downloading:
            return UbiquitousItemState(
                isUbiquitousItem: true,
                downloadingStatus: .downloaded,
                isDownloading: true,
                downloadRequested: true,
                downloadingErrorDescription: nil
            )
        case .current:
            return UbiquitousItemState(
                isUbiquitousItem: true,
                downloadingStatus: .current,
                isDownloading: false,
                downloadRequested: true,
                downloadingErrorDescription: nil
            )
        }
    }
}

private final class DownloadRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requestedURLs: [URL] = []

    func record(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        requestedURLs.append(url)
    }
}

@MainActor
@Test func schedulerRotatesAcrossWindowsAndRemovesCancelledWaiters() async throws {
    let scheduler = ConversionScheduler(limit: 3)
    let owners = (0..<6).map { _ in UUID() }
    var order: [Int] = []
    var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    var tasks: [Task<Void, Never>] = []
    for index in owners.indices {
        tasks.append(Task {
            await scheduler.run(owner: owners[index]) {
                order.append(index)
                if index < 3 {
                    await withCheckedContinuation { gates[index] = $0 }
                }
            }
            if index == 0 {
                await scheduler.run(owner: owners[index]) { order.append(6) }
            }
        })
        while order.count + scheduler.waitingCount < index + 1 { await Task.yield() }
    }
    #expect(scheduler.activeCount == 3)
    #expect(order == [0, 1, 2])
    tasks[4].cancel()
    scheduler.cancelWaiting(owner: owners[4])
    #expect(scheduler.waitingCount == 2)
    gates[0]?.resume()
    await tasks[0].value
    #expect(order == [0, 1, 2, 3, 5, 6])
    gates[1]?.resume()
    gates[2]?.resume()
    for task in tasks { await task.value }
    #expect(scheduler.activeCount == 0)
}

@MainActor
@Test func overlappingFoldersAndCancellationAreIsolated() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let nested = directory.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let input = nested.appendingPathComponent("held.gif")
    try writeAnimatedGIF(to: input)
    let downloader = UbiquitousItemDownloader(
        resourceValuesProvider: { _ in FakeUbiquitousSnapshot.downloading.makeValues() },
        fileReadinessChecker: { _ in false }
    )
    let held = ConversionViewModel(conversionService: GIFConversionService(framesPerSecond: 30, itemDownloader: downloader))
    defer { held.cancelActiveBatch() }
    await held.enqueueDroppedURLs([nested])
    try await waitUntilConverting(held)

    let other = ConversionViewModel()
    #expect(!other.isProcessing && other.jobs.isEmpty)
    let settings = ConversionSettings(codec: .h264, keepOriginals: true)
    let valid = directory.appendingPathComponent("other.gif")
    let invalid = directory.appendingPathComponent("broken.gif")
    try writeAnimatedGIF(to: valid)
    try Data("invalid".utf8).write(to: invalid)
    await other.enqueueDroppedURLs([directory], settings: settings)
    #expect(other.showConflict && other.jobs.isEmpty)
    await other.enqueueDroppedURLs([invalid, valid], settings: settings)
    try await waitUntilFinished(other)
    #expect(other.failedCount == 1 && other.succeededCount == 1)
    #expect(held.convertingCount == 1)
    held.cancelActiveBatch()
    try await waitUntilFinished(held)
    #expect(held.jobs.isEmpty && other.succeededCount == 1)
    await other.enqueueDroppedURLs([input], settings: settings)
    try await waitUntilFinished(other)
    #expect(other.succeededCount == 1)
    #expect(other.jobs.first?.sourceURL.lastPathComponent == "held.gif")
}

@MainActor
@Test func parallelWindowsPreserveCollidingOutputNames() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = directory.appendingPathComponent("clip.mp4")
    let first = directory.appendingPathComponent("clip.gif")
    let second = directory.appendingPathComponent("clip 2.gif")
    try Data("existing".utf8).write(to: original)
    try writeAnimatedGIF(to: first, colors: (0..<20).map { CGColor(gray: CGFloat($0) / 20, alpha: 1) })
    try writeAnimatedGIF(to: second)
    let a = ConversionViewModel()
    let b = ConversionViewModel()
    async let firstDrop: Void = a.enqueueDroppedURLs([first], settings: ConversionSettings(codec: .h264, keepOriginals: true))
    async let secondDrop: Void = b.enqueueDroppedURLs([second], settings: ConversionSettings(codec: .h264))
    _ = await (firstDrop, secondDrop)
    try await waitUntilFinished(a)
    try await waitUntilFinished(b)
    #expect(a.succeededCount == 1 && b.succeededCount == 1)
    #expect(a.jobs.first?.outputURL != b.jobs.first?.outputURL)
    #expect(try Data(contentsOf: original) == Data("existing".utf8))
    #expect(FileManager.default.fileExists(atPath: first.path))
    #expect(!FileManager.default.fileExists(atPath: second.path))
}

@MainActor
@Test func pendingFolderClaimsCoverDescendantsAndReleaseOnCancellation() {
    let scheduler = ConversionScheduler(limit: 1)
    let first = UUID()
    let second = UUID()
    let root = URL(fileURLWithPath: "/tmp/gifs")
    let item = root.appendingPathComponent("nested/a.gif")
    #expect(scheduler.claimRoots([root], owner: first))
    #expect(!scheduler.claimRoots([item], owner: second))
    #expect(scheduler.claimRoots([URL(fileURLWithPath: "/tmp/gifs2")], owner: second))
    scheduler.release(owner: first)
    #expect(scheduler.claimRoots([item], owner: second))
    #expect(!scheduler.claimRoots([root], owner: first))
}
