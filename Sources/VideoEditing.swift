import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore

struct VideoEdits {
    let start: Double
    let end: Double
    let speed: Double
    let rotation: Int
    let muted: Bool
    let replacementAudio: URL?

    static let deliveryLimit = API.maxUploadBytes

    func export(_ source: URL, watermark: String? = nil, forUpload: Bool = false) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let original = try await asset.loadTracks(withMediaType: .video).first else {
            throw APIError(message: "This file has no video track.")
        }
        let length = try await asset.load(.duration).seconds
        let finish = end > 0 ? min(end, length) : length
        guard length.isFinite, start >= 0, start < finish, (0.5...2).contains(speed) else {
            throw APIError(message: "Choose valid trim times within your clip.")
        }
        let range = CMTimeRange(start: time(start), duration: time(finish - start))
        let outputLength = time((finish - start) / speed)
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw APIError(message: "Could not prepare video.")
        }
        try video.insertTimeRange(range, of: original, at: .zero)
        video.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: outputLength)
        let transform = try await original.load(.preferredTransform)
            .concatenating(CGAffineTransform(rotationAngle: Double(rotation) * .pi / 180))
        let size = try await original.load(.naturalSize)
        let rotated = CGRect(origin: .zero, size: size).applying(transform)
        video.preferredTransform = transform.translatedInOutput(x: -rotated.minX, y: -rotated.minY)

        if !muted, replacementAudio == nil, let originalAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let available = try await originalAudio.load(.timeRange)
            let clip = CMTimeRangeGetIntersection(available, otherRange: range)
            if clip.isValid, clip.duration.seconds > 0 {
                let offset = CMTimeSubtract(clip.start, range.start)
                try audio.insertTimeRange(clip, of: originalAudio, at: offset)
                audio.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: outputLength)
            }
        }
        if let replacementAudio {
            let asset = AVURLAsset(url: replacementAudio)
            guard let replacement = try await asset.loadTracks(withMediaType: .audio).first,
                  let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw APIError(message: "The replacement file has no audio track.")
            }
            let range = try await replacement.load(.timeRange)
            let duration = CMTimeMinimum(range.duration, outputLength)
            try audio.insertTimeRange(CMTimeRange(start: range.start, duration: duration), of: replacement, at: .zero)
        }
        var videoComposition: AVVideoComposition?
        if let watermark {
            let renderSize = CGSize(width: floor(rotated.width / 2) * 2, height: floor(rotated.height / 2) * 2)
            let preview = AVMutableVideoComposition()
            preview.renderSize = renderSize
            let nominalFPS = try await original.load(.nominalFrameRate)
            let fps = nominalFPS.isFinite ? Int32(min(60, max(24, nominalFPS))) : 30
            preview.frameDuration = CMTime(value: 1, timescale: fps)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: outputLength)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(video.preferredTransform, at: .zero)
            instruction.layerInstructions = [layer]
            preview.instructions = [instruction]
            video.preferredTransform = .identity

            let size = min(renderSize.width, renderSize.height)
            let canvas = CALayer()
            canvas.frame = CGRect(origin: .zero, size: renderSize)
            let videoLayer = CALayer()
            videoLayer.frame = canvas.bounds
            canvas.addSublayer(videoLayer)
            let label = CATextLayer()
            label.string = "  " + watermark
            label.fontSize = max(16, size * 0.034)
            label.foregroundColor = CGColor(gray: 1, alpha: 1)
            label.backgroundColor = CGColor(gray: 0, alpha: 0.72)
            label.cornerRadius = size * 0.012
            label.contentsScale = 2
            label.truncationMode = .end
            label.frame = CGRect(x: size * 0.07, y: renderSize.height - size * 0.17,
                                 width: min(renderSize.width * 0.8, size * 0.52), height: size * 0.065)
            canvas.addSublayer(label)
            preview.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: canvas)
            videoComposition = preview
        }

        let presets = forUpload
            ? [AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480, AVAssetExportPresetLowQuality]
            : [AVAssetExportPreset1280x720]
        var lastError: Error?
        for preset in presets {
            try Task.checkCancellation()
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            exporter.videoComposition = videoComposition
            exporter.shouldOptimizeForNetworkUse = true
            if forUpload { exporter.fileLengthLimit = Int64(Self.deliveryLimit) }
            let result = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
            do {
                if #available(iOS 18.0, *) {
                    try await exporter.export(to: result, as: .mp4)
                } else {
                    exporter.outputURL = result
                    exporter.outputFileType = .mp4
                    await exporter.export()
                    guard exporter.status == .completed else {
                        throw exporter.error ?? APIError(message: "Video export failed.")
                    }
                }
                try Task.checkCancellation()
                if forUpload {
                    let size = try result.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    let exported = try await AVURLAsset(url: result).load(.duration).seconds
                    guard size > 0, size <= Self.deliveryLimit, exported.isFinite,
                          abs(exported - outputLength.seconds) < 0.25 else {
                        throw APIError(message: "FitTok couldn’t compress the full clip for upload.")
                    }
                }
                return result
            } catch {
                try? FileManager.default.removeItem(at: result)
                try Task.checkCancellation()
                lastError = error
            }
        }
        if forUpload { throw APIError(message: "FitTok couldn’t fit the full clip within the 10 MB upload limit. Try trimming it or choosing a shorter clip.") }
        throw lastError ?? APIError(message: "Could not export the edited video.")
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }
}

private extension CGAffineTransform {
    func translatedInOutput(x: CGFloat, y: CGFloat) -> Self {
        concatenating(CGAffineTransform(translationX: x, y: y))
    }
}
