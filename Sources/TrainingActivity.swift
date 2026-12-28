import MapKit
import SwiftUI

struct TrainingActivityScreen: View {
    @EnvironmentObject private var library: TrainingLibrary
    let workout: Workout

    private var route: RecordedRun? { library.journal.runs[workout.id] }
    private var duration: String { Duration.seconds(workout.seconds).formatted(.time(pattern: .hourMinuteSecond)) }

    var body: some View {
        List {
            ActivityCard(symbol: workout.sport.icon, title: (workout.cardioMode?.title ?? workout.sport.title),
                         value: duration) {
                if let date = workout.activityDate {
                    Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Section("Activity details") {
                if workout.sport == .run || workout.cardioMode != nil {
                    LabeledContent("Distance", value: workout.distance.formatted(.number.precision(.fractionLength(2))) + " km")
                    if let steps = workout.steps { LabeledContent("Steps", value: steps.formatted()) }
                    if workout.distance > 0.1, workout.seconds > 0 {
                        LabeledContent("Average pace",
                                       value: Duration.seconds(Int(Double(workout.seconds) / workout.distance))
                                        .formatted(.time(pattern: .minuteSecond)) + " / km")
                    }
                } else if let steps = workout.steps, steps > 0, workout.repetitions == 0 {
                    LabeledContent("Steps", value: steps.formatted())
                } else {
                    LabeledContent("Reps", value: workout.repetitions.formatted())
                }
            }
            if workout.sport == .run || workout.cardioMode != nil {
                Section("Route") {
                    if let route, route.segments.contains(where: { $0.count > 1 }) {
                        NavigationLink {
                            RunRouteMap(samples: route.samples)
                                .navigationTitle("Run route")
                                .navigationBarTitleDisplayMode(.inline)
                        } label: { Label("View route map", systemImage: "map") }
                        Text("FitTok saves route points on this iPhone.")
                            .font(.footnote).foregroundStyle(FitPalette.muted)
                    } else {
                        Text("GPS routes appear here for new runs recorded on this iPhone with location access.")
                            .font(.footnote).foregroundStyle(FitPalette.muted)
                    }
                }
                if let splits = route?.splits, !splits.isEmpty {
                    Section("Kilometre splits") {
                        ForEach(splits) { split in
                            LabeledContent {
                                Text(Duration.seconds(Int(split.seconds.rounded())).formatted(.time(pattern: .minuteSecond)))
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("Kilometre \(split.kilometre)")
                                    if !split.qualifiesForRecord {
                                        Text("GPS gap").font(.caption).foregroundStyle(FitPalette.muted)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section {
                NavigationLink { ShareActivityCardScreen(workout: workout) } label: {
                    Label("Create share card", systemImage: "square.and.arrow.up")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(FitPalette.cream)
        .navigationTitle("Activity")
    }
}

struct RunRouteMap: View {
    let samples: [RunSample]
    @State private var camera: MapCameraPosition = .automatic

    private var segments: [[CLLocationCoordinate2D]] {
        RecordedRun(samples: samples, metres: 0, seconds: 0).segments
            .map { $0.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }
            .filter { $0.count > 1 }
    }

    var body: some View {
        if segments.isEmpty {
            ContentUnavailableView("Waiting for GPS points", systemImage: "location.slash",
                                   description: Text("Move outdoors with location access enabled to draw your route."))
        } else {
            Map(position: $camera) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    MapPolyline(coordinates: segment).stroke(FitPalette.ink, lineWidth: 6)
                }
                if let start = segments.first?.first {
                    Marker("Start", systemImage: "flag", coordinate: start).tint(FitPalette.ink)
                }
                if let end = segments.last?.last {
                    Marker("Latest point", systemImage: "location.fill", coordinate: end).tint(FitPalette.ink)
                }
            }
            .mapStyle(.standard(elevation: .flat))
            .safeAreaInset(edge: .bottom) {
                Button("Fit route", systemImage: "location.viewfinder") { camera = .automatic }
                    .buttonStyle(.borderedProminent)
                    .padding(.vertical, 8)
            }
        }
    }
}

struct ShareActivityCardScreen: View {
    let workout: Workout
    @State private var asset: URL?
    @State private var error: String?
    @State private var includeDate = true

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ActivityShareGraphic(workout: workout, includeDate: includeDate)
                    .frame(maxWidth: 430)
                Toggle("Include date", isOn: $includeDate)
                if let asset {
                    ShareLink(item: asset, preview: SharePreview("FitTok activity card")) {
                        Label("Share image", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(FitButton(accent: true))
                } else {
                    Button("Prepare image", systemImage: "photo") { render() }.buttonStyle(FitButton(accent: true))
                }
                if let error { Text(error).font(.footnote).foregroundStyle(FitPalette.error) }
            }
            .padding(18)
        }
        .background(FitPalette.cream)
        .navigationTitle("Share activity")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: includeDate) { _, _ in asset = nil; error = nil }
    }

    private func render() {
        let preview = ActivityShareGraphic(workout: workout, includeDate: includeDate)
            .frame(width: 540)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2
        guard let image = renderer.uiImage?.pngData() else {
            error = "FitTok couldn’t prepare this image."
            return
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("FitTok-Activity.png")
            try image.write(to: url, options: .atomic)
            asset = url
            error = nil
        } catch {
            self.error = "FitTok couldn’t save the share image."
        }
    }
}

private struct ActivityShareGraphic: View {
    let workout: Workout
    let includeDate: Bool

    private var value: String {
        if workout.sport == .run || workout.cardioMode != nil {
            return workout.distance.formatted(.number.precision(.fractionLength(2))) + " km"
        }
        if let steps = workout.steps, steps > 0, workout.repetitions == 0 { return steps.formatted() + " steps" }
        return workout.repetitions.formatted() + " reps"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            FitWordmark(inverted: true)
            VStack(alignment: .leading, spacing: 5) {
                Label((workout.cardioMode?.title ?? workout.sport.title), systemImage: workout.sport.icon)
                    .font(.headline).foregroundStyle(FitPalette.softText)
                Text(value).font(.system(.largeTitle, design: .rounded, weight: .bold)).foregroundStyle(FitPalette.lime)
                Text(Duration.seconds(workout.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                    .font(.title3.monospacedDigit().weight(.medium))
                if includeDate, let date = workout.activityDate {
                    Text(date.formatted(.dateTime.month(.wide).day().year())).font(.subheadline)
                        .foregroundStyle(FitPalette.softText)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(27)
        .background {
            FitPalette.hero
            Image(systemName: workout.sport.icon)
                .font(.system(size: 160, weight: .thin))
                .foregroundStyle(FitPalette.lime.opacity(0.16))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
        }
        .clipShape(.rect(cornerRadius: 24))
    }
}
