import AVFoundation
import ImageIO
import SwiftUI
import Vision

enum PoseExercise: String, Codable, CaseIterable, Identifiable {
    case squats = "Squats"
    case lunges = "Lunges"
    case press = "Shoulder press"
    case curls = "Bicep curls"
    case pushUps = "Push-ups"
    case jumpingJacks = "Jumping jacks"
    case jog = "Jogging in place"

    var id: Self { self }
    var unit: String { self == .jog ? "steps" : "reps" }
    static var strength: [Self] { allCases.filter { $0 != .jog } }

    var cue: String {
        switch self {
        case .squats: return "Stand side-on. Sit your hips back, then stand tall."
        case .lunges: return "Stand side-on. Step back, bend both knees, then return to standing."
        case .press: return "Face the camera. Start at shoulder height, press overhead, then lower."
        case .curls: return "Stand side-on. Keep your elbow by your ribs, curl up, then lower slowly."
        case .pushUps: return "Stand the phone at floor level, side-on. Lower your chest, then straighten your arms."
        case .jumpingJacks: return "Face the camera. Jump feet apart as arms rise, then return to the start."
        case .jog: return "Stand side-on in frame. Jog in place and alternate lifting your knees."
        }
    }

    var focusedJoints: Set<AdvancedPoseFrame.Joint> {
        switch self {
        case .squats, .lunges: return [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        case .press, .curls, .pushUps: return [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist]
        case .jog: return [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee]
        case .jumpingJacks: return [.leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist,
                                    .leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        }
    }

    var angleName: String? {
        switch self {
        case .squats, .lunges: return "Knee angle"
        case .press, .curls, .pushUps: return "Elbow angle"
        case .jog: return "Hip angle"
        case .jumpingJacks: return nil
        }
    }

    func position(_ value: Double) -> RepPosition? {
        switch self {
        case .squats: return value >= 155 ? .ready : value <= 112 ? .engaged : nil
        case .lunges: return value >= 153 ? .ready : value <= 110 ? .engaged : nil
        case .press: return value <= 108 ? .ready : value >= 155 ? .engaged : nil
        case .curls: return value >= 150 ? .ready : value <= 74 ? .engaged : nil
        case .pushUps: return value >= 150 ? .ready : value <= 108 ? .engaged : nil
        case .jumpingJacks: return value <= 0.85 ? .ready : value >= 1.0 ? .engaged : nil
        case .jog: return value >= 151 ? .ready : value <= 131 ? .engaged : nil
        }
    }
}

enum RepPosition { case ready, engaged }

struct RepCycle {
    private var phase: RepPosition?
    private var previous: RepPosition?
    private var consecutive = 0

    mutating func update(_ position: RepPosition?, countOnEngage: Bool = false) -> Bool {
        guard let position else {
            previous = nil
            consecutive = 0
            return false
        }
        if previous == position { consecutive = min(2, consecutive + 1) }
        else { previous = position; consecutive = 1 }
        guard consecutive == 2, phase != position else { return false }
        guard let old = phase else {
            if position == .ready { phase = position }
            return false
        }
        phase = position
        return countOnEngage ? old == .ready && position == .engaged : old == .engaged && position == .ready
    }
}

final class PoseCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureFileOutputRecordingDelegate {
    @Published private(set) var count = 0
    @Published private(set) var status = "Allow camera access to count repetitions."
    @Published private(set) var recording = false
    @Published private(set) var recordingURL: URL?
    @Published private(set) var canRecord = false
    private let movieOutput = AVCaptureMovieFileOutput()
    private var exercise = PoseExercise.squats
    let capture = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.fittok.pose", qos: .userInitiated)
    private let request = VNDetectHumanBodyPoseRequest()
    private var configured = false
    private var active = false
    private var primary = RepCycle()
    private var secondary = RepCycle()
    private var lastTracked = 0.0
    private var repetitions = 0
    private var previousTime = 0.0
    let workoutVideo = WorkoutVideoSource()
    private var countingEnabled = true
    private var rotateVideo = true
    private var advanced = false
    private var landmarks = PoseLandmarkFilter<AdvancedPoseFrame.Joint>()
    private var selectedSide: Int?
    let advancedDisplay = AdvancedPoseDisplay()

    func setAdvanced(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.advanced != enabled else { return }
            self.advanced = enabled
            self.clearTracking()
            self.updateOverlay(nil)
        }
    }

    func setCounting(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.countingEnabled = enabled
            self.clearTracking()
            self.updateOverlay(nil)
        }
    }

    func start() {
        queue.async { [weak self] in self?.active = true }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] authorized in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.active else { return }
                if authorized { self.configureAndStart() }
                else { self.publish("Allow camera access in Settings to track your movements.") }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.active = false
            self.clearTracking()
            self.updateOverlay(nil)
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
            if self.capture.isRunning { self.capture.stopRunning() }
        }
    }

    private func configureAndStart() {
        if !configured {
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
                  let input = try? AVCaptureDeviceInput(device: camera) else {
                publish("A front camera is needed for pose tracking.")
                return
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.setSampleBufferDelegate(self, queue: queue)
            capture.beginConfiguration()
            defer { capture.commitConfiguration() }
            guard capture.canAddInput(input), capture.canAddOutput(output) else {
                publish("Could not configure the camera.")
                return
            }
            capture.addInput(input)
            capture.addOutput(output)
            if let connection = output.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                    rotateVideo = false
                }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
            }
            if capture.canAddOutput(movieOutput) {
                capture.addOutput(movieOutput)
                DispatchQueue.main.async { [weak self] in self?.canRecord = true }
            }
            configured = true
            queue.async { [weak self] in self?.configureAndStart() }
            return
        }
        guard active, !capture.isRunning else { return }
        previousTime = 0
        capture.startRunning()
        publish(exercise.cue)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
        let time = CMTimeGetSeconds(timestamp)
        guard active, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        workoutVideo.send(image, at: timestamp, orientation: rotateVideo ? .left : .up)
        guard countingEnabled, time.isFinite, time - previousTime >= (advanced ? 0.085 : 0.13) else { return }
        previousTime = time
        let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: rotateVideo ? .leftMirrored : .upMirrored)
        guard (try? handler.perform([request])) != nil, let observations = request.results else {
            trackingLost(at: time)
            return
        }
        let confidence: Float = advanced ? 0.52 : 0.35
        let candidates = advanced ? observations : Array(observations.prefix(1))
        let visible = candidates.compactMap { person -> [AdvancedPoseFrame.Joint: CGPoint]? in
            guard let joints = try? person.recognizedPoints(.all) else { return nil }
            let points = joints.compactMapValues { $0.confidence >= confidence ? $0.location : nil }
            return !advanced || (points.count >= 4 && (points[.root] != nil || points[.neck] != nil)) ? points : nil
        }
        if advanced && visible.count > 1 {
            clearTracking()
            updateOverlay(nil)
            publish("Multiple people in frame. Keep one person in view to count.")
            return
        }
        guard let visibleJoints = visible.first else { trackingLost(at: time); return }
        let joints = advanced ? landmarks.update(visibleJoints, at: time) : visibleJoints
        let width = Double(CVPixelBufferGetWidth(image))
        let height = Double(CVPixelBufferGetHeight(image))
        guard width > 0, height > 0 else { trackingLost(at: time); return }
        let aspect = rotateVideo ? height / width : width / height
        func joint(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let point = joints[name] else { return nil }
            return CGPoint(x: point.x * aspect, y: point.y)
        }
        func bend(_ start: VNHumanBodyPoseObservation.JointName,
                  _ center: VNHumanBodyPoseObservation.JointName,
                  _ end: VNHumanBodyPoseObservation.JointName) -> Double? {
            guard let a = joint(start), let b = joint(center), let c = joint(end) else { return nil }
            let first = atan2(a.y - b.y, a.x - b.x)
            let second = atan2(c.y - b.y, c.x - b.x)
            let degrees = abs(first - second) * 180 / .pi
            return min(degrees, 360 - degrees)
        }
        var measurements: [Double?]
        switch exercise {
        case .squats, .lunges:
            measurements = [bend(.leftHip, .leftKnee, .leftAnkle), bend(.rightHip, .rightKnee, .rightAnkle)]
        case .press, .curls, .pushUps:
            measurements = [bend(.leftShoulder, .leftElbow, .leftWrist), bend(.rightShoulder, .rightElbow, .rightWrist)]
            if exercise == .press,
               max(joint(.leftWrist)?.y ?? 0, joint(.rightWrist)?.y ?? 0) <
               min(joint(.leftShoulder)?.y ?? 1, joint(.rightShoulder)?.y ?? 1) {
                measurements = [nil, nil]
            }
        case .jog:
            measurements = [bend(.leftShoulder, .leftHip, .leftKnee), bend(.rightShoulder, .rightHip, .rightKnee)]
        case .jumpingJacks:
            if let leftWrist = joint(.leftWrist), let rightWrist = joint(.rightWrist),
               let leftShoulder = joint(.leftShoulder), let rightShoulder = joint(.rightShoulder),
               let leftAnkle = joint(.leftAnkle), let rightAnkle = joint(.rightAnkle) {
                let shoulderWidth = abs(leftShoulder.x - rightShoulder.x)
                if shoulderWidth > 0.025 {
                    let stance = abs(leftAnkle.x - rightAnkle.x) / shoulderWidth
                    let overhead = (min(leftWrist.y, rightWrist.y) - max(leftShoulder.y, rightShoulder.y)) / shoulderWidth
                    if stance <= 0.95 && overhead <= -0.25 { measurements = [0] }
                    else if stance >= 1.18 && overhead >= 0.12 { measurements = [1] }
                    else { measurements = [0.92] }
                } else { measurements = [] }
            } else { measurements = [] }
        }
        let available = measurements.compactMap { $0 }
        guard !available.isEmpty else { trackingLost(at: time); return }
        lastTracked = time
        if advanced {
            let estimate = exercise.angleName == nil ? nil : available.first.map { Int(($0 / 5).rounded()) * 5 }
            updateOverlay(AdvancedPoseFrame(landmarks: joints,
                imageSize: rotateVideo ? CGSize(width: height, height: width) : CGSize(width: width, height: height),
                focusedJoints: exercise.focusedJoints, angle: estimate, angleName: exercise.angleName))
        }
        if exercise == .jog {
            if primary.update(measurements[0].flatMap(exercise.position), countOnEngage: true) { repetitions += 1 }
            if secondary.update(measurements[1].flatMap(exercise.position), countOnEngage: true) { repetitions += 1 }
        } else if advanced && (exercise == .curls || exercise == .pushUps) {
            let side = selectedSide.flatMap { measurements[$0] != nil ? $0 : nil }
                ?? (measurements[0] == nil ? 1 : 0)
            if selectedSide != side { primary = RepCycle(); selectedSide = side }
            if primary.update(measurements[side].flatMap(exercise.position)) { repetitions += 1 }
        } else if exercise == .curls || exercise == .pushUps {
            let left = primary.update(measurements[0].flatMap(exercise.position))
            let right = secondary.update(measurements[1].flatMap(exercise.position))
            // A bilateral curl or push-up is one repetition. Favor the visible side.
            if measurements[0] == nil ? right : left { repetitions += 1 }
        } else {
            let joint = exercise == .squats ? available.reduce(0, +) / Double(available.count) :
                exercise == .press ? available.max() : available.min()
            if primary.update(joint.flatMap(exercise.position), countOnEngage: exercise == .press) { repetitions += 1 }
        }
        publish("Tracking movement · " + exercise.cue)
    }

    private func trackingLost(at time: Double) {
        if time - lastTracked > (advanced ? 0.25 : 0.6) { clearTracking() }
        updateOverlay(nil)
        publish("Move into frame so FitTok can see the joints used for this exercise.")
    }

    private func clearTracking() {
        primary = RepCycle()
        secondary = RepCycle()
        selectedSide = nil
        landmarks.reset()
    }

    private func updateOverlay(_ frame: AdvancedPoseFrame?) {
        DispatchQueue.main.async { [weak self] in
            guard let display = self?.advancedDisplay, display.current != nil || frame != nil else { return }
            display.current = frame
        }
    }

    func select(_ value: PoseExercise) {
        queue.async { [weak self] in
            guard let self else { return }
            self.exercise = value
            self.clearTracking()
            self.updateOverlay(nil)
            self.repetitions = 0
            self.publish("Step into view to begin.")
        }
    }

    func toggleRecording() {
        queue.async { [weak self] in
            guard let self, self.capture.isRunning,
                  self.movieOutput.connection(with: .video) != nil else { return }
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
            else {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
                self.movieOutput.startRecording(to: url, recordingDelegate: self)
            }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { [weak self] in self?.recording = true }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { try? FileManager.default.removeItem(at: fileURL); return }
            self.recording = false
            if let error {
                self.status = error.localizedDescription
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                if let old = self.recordingURL { try? FileManager.default.removeItem(at: old) }
                self.recordingURL = fileURL
            }
        }
    }

    private func publish(_ message: String) {
        let repetitions = self.repetitions
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.status != message { self.status = message }
            if self.count != repetitions { self.count = repetitions }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let capture: AVCaptureSession

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyPortraitPreview()
        }

        func applyPortraitPreview() {
            guard let connection = preview.connection else { return }
            if connection.isVideoRotationAngleSupported(90), connection.videoRotationAngle != 90 {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoMirroringSupported, !connection.isVideoMirrored {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = capture
        return view
    }

    func updateUIView(_ uiView: Surface, context: Context) { uiView.applyPortraitPreview() }
}

struct PoseScreen: View {
    let add: (PoseExercise, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = PoseCamera()
    @State var exercise = PoseExercise.squats
    @State private var showDemo = true

    var body: some View {
        VStack(spacing: 16) {
            CameraPreview(capture: camera.capture)
                .background(FitPalette.ink)
                .clipShape(.rect(cornerRadius: 17))
                .overlay(alignment: .bottomTrailing) {
                    if showDemo {
                        ExerciseAnimation(exercise: exercise)
                            .frame(width: 132, height: 112)
                            .background(FitPalette.cream, in: .rect(cornerRadius: 12))
                            .padding(8)
                    }
                }
            Picker("Exercise", selection: $exercise) {
                ForEach(PoseExercise.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .onChange(of: exercise) { _, value in camera.select(value) }
            Text("\(camera.count) \(exercise.unit)").font(.largeTitle.bold()).monospacedDigit()
            Text(camera.status).font(.footnote).multilineTextAlignment(.center)
            Toggle("Animated exercise demo", isOn: $showDemo)
            HStack {
                if camera.canRecord {
                    Button(camera.recording ? "Stop recording" : "Record workout") { camera.toggleRecording() }
                }
                if let url = camera.recordingURL { ShareLink("Share video", item: url) }
            }
            Button("Add to session") {
                add(exercise, camera.count)
                dismiss()
            }
            .buttonStyle(FitButton())
            .disabled(camera.count == 0)
        }
        .padding()
        .background(FitPalette.cream)
        .navigationTitle("Pose session")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { camera.select(exercise); camera.start() }
        .onDisappear { camera.stop() }
    }
}

struct ExerciseAnimation: View {
    let exercise: PoseExercise
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let speed = exercise == .jog ? 1.1 : 0.45
            let t = reduceMotion ? 0.5 : (1 - cos(context.date.timeIntervalSinceReferenceDate * speed * 2 * .pi)) / 2
            let poses = frames
            Canvas { canvas, size in
                let scale = min(size.width, size.height)
                let offset = CGPoint(x: (size.width - scale) / 2, y: (size.height - scale) / 2)
                let points = zip(poses.0, poses.1).map { a, b in
                    CGPoint(x: offset.x + (a.x + (b.x - a.x) * t) * scale,
                            y: offset.y + (a.y + (b.y - a.y) * t) * scale)
                }
                let floor = offset.y + scale * 0.91
                let ground = Path { path in
                    path.move(to: CGPoint(x: offset.x + scale * 0.1, y: floor))
                    path.addLine(to: CGPoint(x: offset.x + scale * 0.9, y: floor))
                }
                canvas.stroke(ground, with: .color(FitPalette.ink.opacity(0.2)), lineWidth: 1)
                let bones = [(1,2),(2,3),(3,4),(1,5),(5,6),(6,7),(1,8),(8,9),(9,10),(8,11),(11,12)]
                for (from, to) in bones {
                    let segment = Path { path in path.move(to: points[from]); path.addLine(to: points[to]) }
                    canvas.stroke(segment, with: .color(FitPalette.ink), style: StrokeStyle(lineWidth: scale * 0.04, lineCap: .round))
                }
                let radius = scale * 0.057
                canvas.fill(Path(ellipseIn: CGRect(x: points[0].x - radius, y: points[0].y - radius,
                                                  width: radius * 2, height: radius * 2)), with: .color(FitPalette.ink))
            }
        }
        .accessibilityLabel("Animated demonstration of \(exercise.rawValue)")
    }

    // Head, torso, two arms and two legs, in normalized drawing coordinates.
    private var frames: ([CGPoint], [CGPoint]) {
        let standing = pose([(50,20),(50,32),(47,34),(46,46),(46,56),(53,34),(56,46),(56,56),(50,56),(46,72),(45,89),(54,72),(55,89)])
        switch exercise {
        case .squats:
            return (standing, pose([(55,33),(51,45),(48,46),(60,50),(73,50),(54,46),(64,51),(76,51),(40,65),(58,70),(46,89),(59,72),(55,89)]))
        case .lunges:
            return (standing, pose([(52,30),(51,42),(48,45),(46,55),(51,57),(54,45),(57,53),(57,61),(49,62),(65,68),(68,89),(32,83),(24,89)]))
        case .press:
            return (pose([(50,24),(50,36),(41,37),(33,44),(33,32),(59,37),(67,44),(67,32),(50,57),(44,72),(43,89),(56,72),(57,89)]),
                    pose([(50,24),(50,36),(41,37),(39,25),(38,12),(59,37),(61,25),(62,12),(50,57),(44,72),(43,89),(56,72),(57,89)]))
        case .curls:
            return (standing, pose([(50,20),(50,32),(47,34),(47,47),(59,36),(53,34),(53,47),(65,37),(50,56),(46,72),(45,89),(54,72),(55,89)]))
        case .pushUps:
            return (pose([(24,53),(33,59),(32,61),(34,74),(35,89),(35,61),(38,75),(39,89),(57,70),(70,77),(87,89),(72,77),(89,89)]),
                    pose([(23,73),(32,77),(34,77),(46,80),(35,89),(36,75),(48,79),(39,89),(57,80),(71,84),(87,89),(73,83),(89,89)]))
        case .jumpingJacks:
            return (standing, pose([(50,20),(50,32),(43,34),(33,24),(26,11),(57,34),(67,24),(74,11),(50,55),(36,72),(25,89),(64,72),(75,89)]))
        case .jog:
            let stride = pose([(54,20),(52,32),(48,34),(43,47),(55,51),(55,34),(66,43),(72,37),(49,55),(61,64),(53,77),(36,69),(38,87)])
            return (stride, pose([(54,20),(52,32),(48,34),(61,43),(67,37),(55,34),(49,47),(61,51),(49,55),(35,68),(39,87),(62,64),(53,77)]))
        }
    }

    private func pose(_ coordinates: [(Double, Double)]) -> [CGPoint] {
        coordinates.map { CGPoint(x: $0.0 / 100, y: $0.1 / 100) }
    }
}
