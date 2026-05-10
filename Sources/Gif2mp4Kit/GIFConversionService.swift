@preconcurrency import AVFoundation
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
        try await Task.detached(priority: .userInitiated) {
            let preparedURL = try await itemDownloader.prepareFile(at: sourceURL)
            return try convertSync(sourceURL: preparedURL, settings: settings)
        }
        .value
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

        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory
                .appendingPathComponent("\(baseName) \(suffix)")
                .appendingPathExtension("mp4")
            suffix += 1
        }

        return candidate
    }

    private func convertSync(sourceURL: URL, settings: ConversionSettings) throws -> URL {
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
        let outputURL = uniqueOutputURL(for: sourceURL)
        let renderContext = CIContext(options: [.cacheIntermediates: false])

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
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
        writerInput.expectsMediaDataInRealTime = false

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
            kCVPixelBufferWidthKey as String: Int(outputSize.width),
            kCVPixelBufferHeightKey as String: Int(outputSize.height),
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: attributes)

        guard writer.canAdd(writerInput) else {
            throw GIFConversionError.cannotCreateWriterInput
        }
        writer.add(writerInput)

        guard writer.startWriting() else {
            throw writer.error ?? GIFConversionError.cannotCreateWriter
        }
        writer.startSession(atSourceTime: .zero)

        do {
            try writeFrames(
                from: imageSource,
                frameCount: frameCount,
                originalSize: originalSize,
                outputSize: outputSize,
                renderContext: renderContext,
                writerInput: writerInput,
                adaptor: adaptor
            )

            writerInput.markAsFinished()
            try finishWriting(writer: writer)
            metadataPreserver.preserveMetadata(from: sourceURL, to: outputURL)
            return outputURL
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    private func writeFrames(
        from imageSource: CGImageSource,
        frameCount: Int,
        originalSize: CGSize,
        outputSize: CGSize,
        renderContext: CIContext,
        writerInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor
    ) throws {
        let frameDuration = CMTime(value: 1, timescale: framesPerSecond)
        var frameNumber: Int64 = 0

        for index in 0..<frameCount {
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateImageAtIndex(imageSource, index, nil) else {
                throw GIFConversionError.invalidGIF
            }

            let repeats = max(1, Int((frameDelay(for: index, in: imageSource) * Double(framesPerSecond)).rounded()))
            for _ in 0..<repeats {
                try waitUntilReady(for: writerInput)
                guard let pixelBuffer = makePixelBuffer(
                    from: image,
                    originalSize: originalSize,
                    outputSize: outputSize,
                    pool: adaptor.pixelBufferPool,
                    renderContext: renderContext
                ) else {
                    throw GIFConversionError.cannotCreatePixelBuffer
                }

                let presentationTime = CMTimeMultiply(frameDuration, multiplier: Int32(frameNumber))
                guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                    throw GIFConversionError.appendFailed
                }
                frameNumber += 1
            }
        }
    }

    func makePixelBuffer(
        from image: CGImage,
        originalSize: CGSize,
        outputSize: CGSize,
        pool: CVPixelBufferPool?,
        renderContext: CIContext
    ) -> CVPixelBuffer? {
        guard let pool else {
            return nil
        }

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else {
            return nil
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        if let iccProfile = colorSpace.copyICCData() {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferICCProfileKey, iccProfile, .shouldPropagate)
        }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        let background = CIImage(color: .black)
            .cropped(to: CGRect(origin: .zero, size: outputSize))
        let frameImage = CIImage(cgImage: image)
            .transformed(by: CGAffineTransform(translationX: 0, y: outputSize.height - originalSize.height))
        let composedImage = frameImage.composited(over: background)

        renderContext.render(
            composedImage,
            to: pixelBuffer,
            bounds: CGRect(origin: .zero, size: outputSize),
            colorSpace: colorSpace
        )

        return pixelBuffer
    }

    private func waitUntilReady(for writerInput: AVAssetWriterInput) throws {
        while !writerInput.isReadyForMoreMediaData {
            try Task.checkCancellation()
            Thread.sleep(forTimeInterval: 0.002)
        }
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

    private func finishWriting(writer: AVAssetWriter) throws {
        let semaphore = DispatchSemaphore(value: 0)
        var finishError: Error?

        writer.finishWriting {
            finishError = writer.error
            semaphore.signal()
        }

        semaphore.wait()
        if let finishError {
            throw finishError
        }
    }
}
