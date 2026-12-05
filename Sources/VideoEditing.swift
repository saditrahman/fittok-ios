import AVFoundation
import CoreGraphics
import Foundation

struct VideoEdits {
    let start: Double
    let end: Double
    let speed: Double
    let rotation: Int
    let muted: Bool
    let replacementAudio: URL?

    func export(_ source: URL) async throws -> URL {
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
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1280x720) else {
            throw APIError(message: "Could not export the edited video.")
        }
        let result = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        exporter.shouldOptimizeForNetworkUse = true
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
            return result
        } catch {
            try? FileManager.default.removeItem(at: result)
            throw error
        }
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
