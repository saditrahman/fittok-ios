import AVKit
import SwiftUI

struct VideoTrimTimeline: View {
    let url: URL
    @Binding var start: Double
    @Binding var end: Double
    @State private var duration = 0.0
    @State private var frames: [CGImage] = []
    @State private var loading = true
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let player { VideoPlayer(player: player).frame(height: 215) }
            if duration > 0 {
                timeline
                HStack {
                    Text("Start \(timestamp(start))")
                    Spacer()
                    Text("End \(timestamp(trimEnd))")
                }
                .font(.caption.monospacedDigit())
                HStack {
                    Text("Drag either handle to trim. Drag the filmstrip to scrub.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") {
                        start = 0
                        end = 0
                        seek(0)
                    }
                    .font(.caption.bold()).buttonStyle(.borderless)
                    .disabled(start == 0 && end == 0)
                }
            } else if loading {
                ProgressView("Loading timeline…")
            } else {
                Text("This video’s timeline couldn’t be read. Choose another clip.").foregroundStyle(.secondary)
            }
        }
        .task(id: url) { await prepare() }
        .onDisappear { player?.pause() }
    }

    private var trimEnd: Double { end > 0 ? min(end, duration) : duration }
    private var minimumLength: Double { min(0.25, duration) }

    private var timeline: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 22
            let width = max(1, proxy.size.width - inset * 2)
            let lower = inset + width * CGFloat(start / duration)
            let upper = inset + width * CGFloat(trimEnd / duration)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<8) { index in
                        Color.clear.overlay {
                            if index < frames.count {
                                Image(decorative: frames[index], scale: 1).resizable().scaledToFill()
                            } else { FitPalette.line }
                        }
                        .clipped()
                    }
                }
                .frame(width: width, height: 49)
                .background(FitPalette.ink)
                .clipShape(.rect(cornerRadius: 5))
                .position(x: inset + width / 2, y: 27)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("video-trim"))
                    .onChanged { seek(time(for: $0.location.x, inset: inset, width: width)) })
                Rectangle().fill(.black.opacity(0.46))
                    .frame(width: max(0, lower - inset), height: 49)
                    .position(x: (inset + lower) / 2, y: 27)
                    .allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.46))
                    .frame(width: max(0, inset + width - upper), height: 49)
                    .position(x: (inset + width + upper) / 2, y: 27)
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 5).strokeBorder(FitPalette.lime, lineWidth: 3)
                    .frame(width: max(0, upper - lower), height: 51)
                    .position(x: (lower + upper) / 2, y: 27)
                    .allowsHitTesting(false)
                handle(startHandle: true, x: lower, inset: inset, width: width)
                handle(startHandle: false, x: upper, inset: inset, width: width)
            }
            .coordinateSpace(name: "video-trim")
        }
        .frame(height: 54)
    }

    private func handle(startHandle: Bool, x: CGFloat, inset: CGFloat, width: CGFloat) -> some View {
        Image(systemName: startHandle ? "chevron.left" : "chevron.right")
            .font(.system(size: 10, weight: .heavy))
            .frame(width: 16, height: 48)
            .foregroundStyle(FitPalette.ink)
            .background(FitPalette.lime, in: .rect(cornerRadius: 5))
            .frame(width: 32, height: 54)
            .contentShape(Rectangle())
            .position(x: x, y: 27)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("video-trim"))
                .onChanged { adjust(startHandle: startHandle, to: time(for: $0.location.x, inset: inset, width: width)) })
            .accessibilityLabel(startHandle ? "Trim start" : "Trim end")
            .accessibilityValue(timestamp(startHandle ? start : trimEnd))
            .accessibilityAdjustableAction { direction in
                let value = startHandle ? start : trimEnd
                switch direction {
                case .increment: adjust(startHandle: startHandle, to: value + 1)
                case .decrement: adjust(startHandle: startHandle, to: value - 1)
                @unknown default: break
                }
            }
    }

    private func adjust(startHandle: Bool, to seconds: Double) {
        if startHandle {
            start = max(0, min(seconds, trimEnd - minimumLength))
            seek(start)
        } else {
            end = min(duration, max(seconds, start + minimumLength))
            seek(end)
        }
    }

    private func time(for x: CGFloat, inset: CGFloat, width: CGFloat) -> Double {
        Double(min(1, max(0, (x - inset) / width))) * duration
    }

    private func seek(_ seconds: Double) {
        player?.pause()
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func timestamp(_ seconds: Double) -> String {
        let value = Int(seconds)
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private func prepare() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        let asset = AVURLAsset(url: url)
        guard let time = try? await asset.load(.duration), !Task.isCancelled, time.seconds.isFinite, time.seconds > 0 else { return }
        duration = time.seconds
        player = AVPlayer(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 120)
        for index in 0..<8 {
            guard !Task.isCancelled else { return }
            let sample = CMTime(seconds: duration * (Double(index) + 0.5) / 8, preferredTimescale: 600)
            if let result = try? await generator.image(at: sample), !Task.isCancelled {
                frames.append(result.image)
            }
        }
    }
}
