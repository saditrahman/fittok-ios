import Foundation
import SwiftUI
import Vision

enum PosePreferences {
    static let advancedTrackingKey = "fittok.egym.advanced-pose"
    static let restTimerKey = "fittok.egym.rest-seconds"
}

/// Vision points use a bottom-left origin. The camera preview fills its view and crops the excess.
struct PoseOverlayGeometry {
    static func position(_ point: CGPoint, image: CGSize, viewport: CGSize) -> CGPoint? {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0,
              point.x.isFinite, point.y.isFinite else { return nil }
        let scale = max(viewport.width / image.width, viewport.height / image.height)
        let width = image.width * scale
        let height = image.height * scale
        return CGPoint(x: (viewport.width - width) / 2 + point.x * width,
                       y: (viewport.height - height) / 2 + (1 - point.y) * height)
    }
}

/// Apply smoothing only to joints present in the current frame. Occluded joints must not count reps.
struct PoseLandmarkFilter<Key: Hashable> {
    private var points: [Key: CGPoint] = [:]
    private var lastTimestamp: Double?

    mutating func update(_ sample: [Key: CGPoint], at timestamp: Double) -> [Key: CGPoint] {
        guard timestamp.isFinite else { reset(); return [:] }
        let smooth = lastTimestamp.map { timestamp > $0 && timestamp - $0 <= 0.25 } ?? false
        let current = sample.filter {
            $0.value.x.isFinite && $0.value.y.isFinite &&
            (0...1).contains($0.value.x) && (0...1).contains($0.value.y)
        }
        points = current.reduce(into: [:]) { output, joint in
            if smooth, let previous = points[joint.key] {
                let weight = 0.58
                output[joint.key] = CGPoint(x: previous.x + (joint.value.x - previous.x) * weight,
                                            y: previous.y + (joint.value.y - previous.y) * weight)
            } else { output[joint.key] = joint.value }
        }
        lastTimestamp = timestamp
        return points
    }

    mutating func reset() {
        points = [:]
        lastTimestamp = nil
    }
}

struct AdvancedPoseFrame {
    typealias Joint = VNHumanBodyPoseObservation.JointName
    let landmarks: [Joint: CGPoint]
    let imageSize: CGSize
    let focusedJoints: Set<Joint>
    let angle: Int?
    let angleName: String?

    static let connections: [(Joint, Joint)] = [
        (.nose, .neck), (.neck, .leftShoulder), (.neck, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]
}

final class AdvancedPoseDisplay: ObservableObject {
    @Published var current: AdvancedPoseFrame?
}

struct PoseLandmarkOverlay: View {
    @ObservedObject var display: AdvancedPoseDisplay

    var body: some View {
        Canvas { context, size in
            guard let frame = display.current else { return }
            let points = frame.landmarks.compactMapValues {
                PoseOverlayGeometry.position($0, image: frame.imageSize, viewport: size)
            }
            for (start, end) in AdvancedPoseFrame.connections {
                guard let first = points[start], let second = points[end] else { continue }
                let focused = frame.focusedJoints.contains(start) && frame.focusedJoints.contains(end)
                let line = Path { path in path.move(to: first); path.addLine(to: second) }
                context.stroke(line, with: .color(.black.opacity(0.68)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                context.stroke(line, with: .color(focused ? FitPalette.lime : .white.opacity(0.65)),
                               style: StrokeStyle(lineWidth: focused ? 3 : 2, lineCap: .round))
            }
            for (joint, point) in points where frame.focusedJoints.contains(joint) {
                let marker = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                context.fill(marker, with: .color(FitPalette.lime))
                context.stroke(marker, with: .color(.black.opacity(0.65)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PoseAngleReadout: View {
    @ObservedObject var display: AdvancedPoseDisplay

    var body: some View {
        if let frame = display.current, let angle = frame.angle, let name = frame.angleName {
            Label("\(name) · ~\(angle)°", systemImage: "angle")
                .font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundStyle(FitPalette.lime)
                .background(.black.opacity(0.72), in: Capsule())
                .accessibilityLabel("\(name), about \(angle) degrees")
        }
    }
}
