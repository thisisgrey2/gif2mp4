import AVFoundation
import Foundation
import SwiftUI
#if canImport(VideoToolbox)
import VideoToolbox
#endif

public enum VideoCodec: String, CaseIterable, Codable, Sendable {
    case h264
    case hevc

    public var displayName: String {
        switch self {
        case .h264:
            return "H.264"
        case .hevc:
            return "HEVC (H.265)"
        }
    }

    var avVideoCodecType: AVVideoCodecType {
        switch self {
        case .h264:
            return .h264
        case .hevc:
            return .hevc
        }
    }

    public var isAvailable: Bool {
        switch self {
        case .h264:
            return true
        case .hevc:
            #if canImport(VideoToolbox)
            var encoders: CFArray?
            let status = VTCopyVideoEncoderList(nil, &encoders)
            guard status == noErr, let list = encoders as? [[CFString: Any]] else {
                return false
            }

            return list.contains { encoder in
                guard let codecType = encoder[kVTVideoEncoderList_CodecType] as? NSNumber else {
                    return false
                }
                return codecType.uint32Value == kCMVideoCodecType_HEVC
            }
            #else
            return false
            #endif
        }
    }
}

public struct ConversionSettings: Equatable, Sendable {
    public var codec: VideoCodec
    public var keepOriginals: Bool
    public var highQuality: Bool

    public init(
        codec: VideoCodec,
        keepOriginals: Bool = false,
        highQuality: Bool = false
    ) {
        self.codec = codec
        self.keepOriginals = keepOriginals
        self.highQuality = highQuality
    }
}

public struct ConversionJob: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable {
        case queued
        case converting
        case succeeded
        case skipped
        case failed

        public var label: String {
            rawValue.capitalized
        }

        public var color: Color {
            switch self {
            case .queued:
                return .secondary
            case .converting:
                return .orange
            case .succeeded:
                return .green
            case .skipped:
                return .secondary
            case .failed:
                return .red
            }
        }
    }

    public let id: UUID
    public let sourceURL: URL
    public let settings: ConversionSettings
    public var status: Status
    public var outputURL: URL?
    public var sourceFileSize: Int64?
    public var outputFileSize: Int64?
    public var message: String?

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        settings: ConversionSettings,
        status: Status,
        outputURL: URL? = nil,
        sourceFileSize: Int64? = nil,
        outputFileSize: Int64? = nil,
        message: String? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.settings = settings
        self.status = status
        self.outputURL = outputURL
        self.sourceFileSize = sourceFileSize
        self.outputFileSize = outputFileSize
        self.message = message
    }
}

public enum GIFConversionError: LocalizedError, Sendable, Equatable {
    case invalidGIF
    case noFrames
    case notAnimated
    case hevcUnavailable
    case iCloudDownloadTimedOut
    case iCloudDownloadFailed(String)
    case cannotCreateWriter
    case cannotCreateWriterInput
    case cannotCreatePixelBuffer
    case appendFailed

    public var errorDescription: String? {
        switch self {
        case .invalidGIF:
            return "The file could not be read as a GIF."
        case .noFrames:
            return "The GIF does not contain any frames."
        case .notAnimated:
            return "Skipped: the GIF is not animated."
        case .hevcUnavailable:
            return "HEVC is not available on this Mac."
        case .iCloudDownloadTimedOut:
            return "The GIF could not be downloaded from iCloud in time."
        case .iCloudDownloadFailed(let details):
            return "The GIF could not be downloaded from iCloud. \(details)"
        case .cannotCreateWriter:
            return "The MP4 writer could not be created."
        case .cannotCreateWriterInput:
            return "The video writer input could not be configured."
        case .cannotCreatePixelBuffer:
            return "A frame buffer could not be created."
        case .appendFailed:
            return "A video frame could not be written."
        }
    }
}
