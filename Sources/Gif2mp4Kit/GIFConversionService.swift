import AVFoundation
import CoreImage
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct GIFConversionService: Sendable {
    private let framesPerSecond: Int32
    private let itemDownloader: UbiquitousItemDownloader
    private let metadataPreserver: FileMetadataPreserver

    public init(framesPerSecond: Int32 = 30) {
        self.init(
            framesPerSecond: framesPerSecond,
            itemDownloader: UbiquitousItemDownloader(),
            metadataPreserver: FileMetadataPreserver()
        )
    }

    init(
        framesPerSecond: Int32,
        itemDownloader: UbiquitousItemDownloader,
        metadataPreserver: FileMetadataPreserver = FileMetadataPreserver()
    ) {
        self.framesPerSecond = max(1, framesPerSecond)
        self.itemDownloader = itemDownloader
        self.metadataPreserver = metadataPreserver
    }

    public func convertGIF(at sourceURL: URL, settings: ConversionSettings) async throws -> URL {
        let conversionTask = Task.detached(priority: .userInitiated) {
            let preparedURL = try await itemDownloader.prepareFile(at: sourceURL)
            return try await convert(sourceURL: preparedURL, settings: settings)
        }

        return try await withTaskCancellationHandler {
            try await conversionTask.value
        } onCancel: {
            conversionTask.cancel()
        }
    }

    public func convertGIF(at sourceURL: URL, codec: VideoCodec) async throws -> URL {
        try await convertGIF(at: sourceURL, settings: ConversionSettings(codec: codec))
    }

    public func prefetchInputFiles(at urls: [URL]) {
        Task.detached(priority: .utility) {
            await prefetchInputFilesIfNeeded(at: urls)
        }
    }

    func prefetchInputFilesIfNeeded(at urls: [URL]) async {
        let uniqueURLs = Array(
            Set(urls.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        )

        guard !uniqueURLs.isEmpty else {
            return
        }

        await withTaskGroup(of: Void.self) { group in
            for url in uniqueURLs {
                group.addTask {
                    try? itemDownloader.requestDownloadIfNeeded(at: url)
                }
            }
        }
    }

    public func uniqueOutputURL(for sourceURL: URL) -> URL {
        let directory = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        var candidate = directory.appendingPathComponent(baseName).appendingPathExtension("mp4")
        var suffix = 2

        while FileManager.default.fileExists(atPath: candidate.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
            candidate = directory
                .appendingPathComponent("\(baseName) \(suffix)")
                .appendingPathExtension("mp4")
            suffix += 1
        }

        return candidate
    }

    private func convert(sourceURL: URL, settings: ConversionSettings) async throws -> URL {
        try Task.checkCancellation()

        guard settings.codec.isAvailable || settings.codec == .h264 else {
            throw GIFConversionError.hevcUnavailable
        }

        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw GIFConversionError.invalidGIF
        }

        let frameCount = CGImageSourceGetCount(imageSource)
        guard frameCount > 0 else {
            throw GIFConversionError.noFrames
        }
        guard frameCount > 1 else {
            throw GIFConversionError.notAnimated
        }

        let originalSize = try gifCanvasSize(from: imageSource)
        let outputSize = CGSize(width: evenDimension(for: originalSize.width), height: evenDimension(for: originalSize.height))
        let temporaryOutputURL = temporaryOutputURL(for: sourceURL)
        var outputURL: URL?
        let renderContext = CIContext(options: [.cacheIntermediates: false])

        let writer = try AVAssetWriter(outputURL: temporaryOutputURL, fileType: .mp4)
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec.avVideoCodecType,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: averageBitRate(for: outputSize, codec: settings.codec, highQuality: settings.highQuality),
                AVVideoExpectedSourceFrameRateKey: Int(framesPerSecond),
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]

        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)

        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(
                rawValue: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ),
            size: CVImageSize(outputSize, rounded: .up)
        )
        let receiver = writer.inputPixelBufferReceiver(
            for: writerInput,
            pixelBufferAttributes: attributes
        )

        try writer.start()
        writer.startSession(atSourceTime: .zero)

        do {
            let endTime = try await writeFrames(
                from: imageSource,
                frameCount: frameCount,
                originalSize: originalSize,
                outputSize: outputSize,
                renderContext: renderContext,
                receiver: receiver
            )

            writer.endSession(atSourceTime: endTime)
            receiver.finish()
            try await finishWriting(writer: writer)
            try Task.checkCancellation()
            metadataPreserver.preserveMetadata(from: sourceURL, to: temporaryOutputURL)
            outputURL = try moveOutputFile(from: temporaryOutputURL, for: sourceURL)
            try Task.checkCancellation()
            return outputURL!
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: temporaryOutputURL)
            if let outputURL {
                try? FileManager.default.removeItem(at: outputURL)
            }
            throw error
        }
    }

    private func writeFrames(
        from imageSource: CGImageSource,
        frameCount: Int,
        originalSize: CGSize,
        outputSize: CGSize,
        renderContext: CIContext,
        receiver: AVAssetWriterInput.PixelBufferReceiver
    ) async throws -> CMTime {
        var presentationTime = CMTime.zero

        for index in 0..<frameCount {
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateImageAtIndex(imageSource, index, nil) else {
                throw GIFConversionError.invalidGIF
            }

            guard let pixelBuffer = makePixelBuffer(
                from: image,
                originalSize: originalSize,
                outputSize: outputSize,
                pool: receiver.pixelBufferPool,
                renderContext: renderContext
            ) else {
                throw GIFConversionError.cannotCreatePixelBuffer
            }

            try await receiver.append(
                CVReadOnlyPixelBuffer(pixelBuffer),
                with: presentationTime
            )
            presentationTime = CMTimeAdd(
                presentationTime,
                CMTime(seconds: frameDelay(for: index, in: imageSource), preferredTimescale: 1_000)
            )
        }

        return presentationTime
    }

    private func temporaryOutputURL(for sourceURL: URL) -> URL {
        let directory = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        return directory
            .appendingPathComponent(".\(baseName).gif2mp4-\(UUID().uuidString)")
            .appendingPathExtension("mp4")
    }

    private func moveOutputFile(from temporaryURL: URL, for sourceURL: URL) throws -> URL {
        while true {
            let destinationURL = uniqueOutputURL(for: sourceURL)
            try Task.checkCancellation()
            // Claim the final name atomically, even if two different GIFs need the same suffix.
            if renamex_np(temporaryURL.path, destinationURL.path, UInt32(RENAME_EXCL)) == 0 {
                return destinationURL
            }
            let error = errno
            if error == ENOTSUP || error == EOPNOTSUPP {
                do {
                    try moveUsingReservation(from: temporaryURL, to: destinationURL)
                    return destinationURL
                } catch let failure as POSIXError where failure.code == .EEXIST {
                    continue
                }
            }
            guard error == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        }
    }

    // ExFAT lacks RENAME_EXCL. Reserve the name before replacing our empty file
    // so simultaneous conversions cannot overwrite one another.
    func moveUsingReservation(from temporaryURL: URL, to destinationURL: URL) throws {
        let descriptor = open(destinationURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }

        guard rename(temporaryURL.path, destinationURL.path) == 0 else {
            let error = errno
            unlink(destinationURL.path)
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }

    func makePixelBuffer(
        from image: CGImage,
        originalSize: CGSize,
        outputSize: CGSize,
        pool: CVMutablePixelBuffer.Pool?,
        renderContext: CIContext
    ) -> CVMutablePixelBuffer? {
        guard let pixelBuffer = try? pool?.makeMutablePixelBuffer() else {
            return nil
        }

        let background = CIImage(color: .black)
            .cropped(to: CGRect(origin: .zero, size: outputSize))
        let frameImage = CIImage(cgImage: image)
            .transformed(by: CGAffineTransform(translationX: 0, y: outputSize.height - originalSize.height))
        let composedImage = frameImage.composited(over: background)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        pixelBuffer.withUnsafeBuffer { buffer in
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
            if let iccProfile = colorSpace.copyICCData() {
                CVBufferSetAttachment(buffer, kCVImageBufferICCProfileKey, iccProfile, .shouldPropagate)
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            renderContext.render(
                composedImage,
                to: buffer,
                bounds: CGRect(origin: .zero, size: outputSize),
                colorSpace: colorSpace
            )
        }

        return pixelBuffer
    }

    private func gifCanvasSize(from imageSource: CGImageSource) throws -> CGSize {
        if
            let properties = CGImageSourceCopyProperties(imageSource, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double,
            width > 0,
            height > 0
        {
            return CGSize(width: width, height: height)
        }

        guard let firstImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw GIFConversionError.invalidGIF
        }

        return CGSize(width: firstImage.width, height: firstImage.height)
    }

    private func frameDelay(for index: Int, in imageSource: CGImageSource) -> Double {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? [CFString: Any],
            let gifProperties = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        else {
            return 0.1
        }

        let unclamped = gifProperties[kCGImagePropertyGIFUnclampedDelayTime] as? Double
        let clamped = gifProperties[kCGImagePropertyGIFDelayTime] as? Double
        let delay = unclamped ?? clamped ?? 0.1

        return delay >= 0.02 ? delay : 0.1
    }

    private func evenDimension(for value: CGFloat) -> CGFloat {
        let intValue = max(2, Int(value.rounded(.up)))
        return CGFloat(intValue.isMultiple(of: 2) ? intValue : intValue + 1)
    }

    func averageBitRate(for size: CGSize, codec: VideoCodec, highQuality: Bool) -> Int {
        let pixelsPerSecond = size.width * size.height * CGFloat(framesPerSecond)

        switch codec {
        case .h264:
            let multiplier = highQuality ? 0.525 : 0.2625
            let minimum = highQuality ? 1_350_000 : 675_000
            let maximum = highQuality ? 30_000_000 : 15_000_000
            return min(maximum, max(minimum, Int(pixelsPerSecond * multiplier)))
        case .hevc:
            let multiplier = highQuality ? 0.48 : 0.24
            let minimum = highQuality ? 1_350_000 : 675_000
            let maximum = highQuality ? 24_000_000 : 12_000_000
            return min(maximum, max(minimum, Int(pixelsPerSecond * multiplier)))
        }
    }

    private func finishWriting(writer: AVAssetWriter) async throws {
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }

        if writer.status == .failed {
            throw writer.error ?? GIFConversionError.cannotCreateWriter
        }
    }
}
