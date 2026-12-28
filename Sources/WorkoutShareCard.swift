import SwiftUI

struct WorkoutShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let draft: TrainingWorkoutDraft
    @State private var includeRoute = false
    @State private var asset: URL?
    @State private var message: String?

    private var safeRoute: [[RunSample]] {
        guard draft.route.metres >= 500 else { return [] }
        return draft.route.segments.map { segment in
            segment.filter { $0.metres >= 200 && $0.metres <= draft.route.metres - 200 }
        }.filter { $0.count >= 2 }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                WorkoutShareGraphic(draft: draft, route: includeRoute ? safeRoute : [])
                if !safeRoute.isEmpty {
                    Toggle("Include route outline", isOn: $includeRoute)
                    Text("The first and last 200 m stay off the card.").font(.caption).foregroundStyle(FitPalette.muted)
                }
                if let asset {
                    ShareLink(item: asset, preview: SharePreview("FitTok workout")) {
                        Label("Share image", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(FitButton(accent: true))
                } else {
                    Button("Prepare share image", systemImage: "photo", action: render)
                        .buttonStyle(FitButton(accent: true))
                }
                if let message { Text(message).foregroundStyle(FitPalette.error) }
            }
            .frame(maxWidth: 500).padding(18).frame(maxWidth: .infinity)
        }
        .background(FitPalette.cream)
        .navigationTitle("Share workout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .onChange(of: includeRoute) { _, _ in asset = nil; message = nil }
    }

    @MainActor private func render() {
        let view = WorkoutShareGraphic(draft: draft, route: includeRoute ? safeRoute : [])
            .frame(width: 540).environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        do {
            guard let data = renderer.uiImage?.pngData() else { throw APIError(message: "FitTok couldn’t render this image.") }
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("FitTok-Workout-\(UUID().uuidString).png")
            try data.write(to: file, options: .atomic)
            asset = file
        } catch { message = error.localizedDescription }
    }
}

struct WorkoutShareGraphic: View {
    let draft: TrainingWorkoutDraft
    let route: [[RunSample]]

    private var kilometres: Double { draft.route.metres / 1000 }
    private var pace: String {
        guard kilometres >= 0.1, draft.route.seconds > 0 else { return "—" }
        return displayTime(Int((Double(draft.route.seconds) / kilometres).rounded())) + "/km"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            FitWordmark(inverted: true)
            VStack(alignment: .leading, spacing: 6) {
                Label(draft.mode.title, systemImage: draft.mode.isOutdoor ? "figure.run" : "dumbbell.fill")
                    .font(.headline).foregroundStyle(FitPalette.softText)
                Text(draft.mode.isOutdoor
                     ? kilometres.formatted(.number.precision(.fractionLength(2))) + " km"
                     : draft.totalCount.formatted() + (draft.mode.isSteps ? " steps" : " reps"))
                    .font(.system(size: 56, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.5).lineLimit(1).foregroundStyle(FitPalette.lime)
            }
            HStack(spacing: 14) {
                metric("Active time", displayTime(draft.route.seconds))
                if draft.mode.isOutdoor {
                    metric("Steps", draft.steps.formatted())
                    metric("Avg pace", pace)
                } else {
                    metric("Sets", draft.counts.count.formatted())
                }
            }
            if !route.isEmpty {
                RouteOutline(segments: route).frame(height: 125)
                    .padding(12).background(.black.opacity(0.25), in: .rect(cornerRadius: 14))
            }
        }
        .foregroundStyle(.white)
        .padding(23)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitPalette.hero, in: .rect(cornerRadius: 25))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(FitPalette.softText)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.68)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RouteOutline: View {
    let segments: [[RunSample]]

    var body: some View {
        Canvas { context, size in
            let points = segments.flatMap { $0 }
            guard let minX = points.map(\.longitude).min(), let maxX = points.map(\.longitude).max(),
                  let minY = points.map(\.latitude).min(), let maxY = points.map(\.latitude).max() else { return }
            let spanX = max(maxX - minX, 0.00001)
            let spanY = max(maxY - minY, 0.00001)
            let scale = min(size.width / spanX, size.height / spanY) * 0.9
            let x = (size.width - spanX * scale) / 2
            let y = (size.height - spanY * scale) / 2
            for segment in segments {
                let path = Path { path in
                    for (index, point) in segment.enumerated() {
                        let position = CGPoint(x: x + (point.longitude - minX) * scale, y: y + (maxY - point.latitude) * scale)
                        if index == 0 { path.move(to: position) } else { path.addLine(to: position) }
                    }
                }
                context.stroke(path, with: .color(FitPalette.lime), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityLabel("Route outline")
    }
}

struct TrainingPreview {
    let draft: TrainingWorkoutDraft
    let peer: TrainingMetrics?

    static func make(_ name: String) -> Self {
        let strength = name == "strength"
        var draft = TrainingWorkoutDraft(mode: strength ? .exercise(.curls) : .outdoorRun)
        draft.route = RecordedRun(samples: [], metres: strength ? 0 : 5200, seconds: strength ? 74 : 1934)
        draft.counts = strength ? [10, 10] : []
        draft.currentCount = strength ? 7 : 0
        draft.steps = strength ? 0 : 6480
        draft.finished = name == "summary"
        var peer = TrainingMetrics()
        peer.exercise = strength ? "Outdoor run" : "Bicep curls"
        peer.distanceKm = 3.82
        peer.steps = 4728
        peer.sets = 2
        peer.reps = 27
        return .init(draft: draft, peer: draft.finished ? nil : peer)
    }
}

struct TrainingDemoRoute: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.09, green: 0.18, blue: 0.16)))
            for index in 0..<19 {
                let offset = Double(index) * 37
                let street = Path { path in
                    path.move(to: CGPoint(x: 0, y: offset))
                    path.addLine(to: CGPoint(x: w, y: offset + 125))
                    path.move(to: CGPoint(x: offset - 190, y: 0))
                    path.addLine(to: CGPoint(x: offset - 370, y: h))
                }
                context.stroke(street, with: .color(.white.opacity(0.15)), lineWidth: 3)
            }
            let river = Path { path in
                path.move(to: CGPoint(x: -20, y: h * 0.58))
                path.addQuadCurve(to: CGPoint(x: w + 10, y: h * 0.22), control: CGPoint(x: w * 0.95, y: h * 0.64))
            }
            context.stroke(river, with: .color(.cyan.opacity(0.25)), lineWidth: 34)
            let outline = Path { path in
                for (index, point) in [(0.19, 0.47), (0.35, 0.40), (0.49, 0.43), (0.59, 0.30),
                                      (0.73, 0.34), (0.79, 0.49), (0.66, 0.58), (0.46, 0.55), (0.40, 0.66)].enumerated() {
                    let position = CGPoint(x: w * point.0, y: h * point.1)
                    if index == 0 { path.move(to: position) } else { path.addLine(to: position) }
                }
            }
            context.stroke(outline, with: .color(FitPalette.lime.opacity(0.25)), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
            context.stroke(outline, with: .color(FitPalette.lime), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityLabel("Illustrative run route")
    }
}
