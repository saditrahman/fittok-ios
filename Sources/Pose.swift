import AVFoundation
import ImageIO
import SwiftUI
import Vision

enum PoseExercise: String, CaseIterable, Identifiable {
    case squats = "Squats", lunges = "Lunges", press = "Shoulder press", jog = "Jogging"
    var id: Self { self }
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
    private var phase = Phase.waiting
    private var repetitions = 0
    private var previousTime = 0.0

    private enum Phase { case waiting, upright, lowered }

    func start() {
        queue.async { [weak self] in self?.active = true }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] authorized in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.active else { return }
                if authorized { self.configureAndStart() }
                else { self.publish("Allow camera access in Settings to count squats.") }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.active = false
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
            output.setSampleBufferDelegate(self, queue: queue)
            capture.beginConfiguration()
            defer { capture.commitConfiguration() }
            guard capture.canAddInput(input), capture.canAddOutput(output) else {
                publish("Could not configure the camera.")
                return
            }
            capture.addInput(input)
            capture.addOutput(output)
            if capture.canAddOutput(movieOutput) {
                capture.addOutput(movieOutput)
                DispatchQueue.main.async { [weak self] in self?.canRecord = true }
            }
            configured = true
            queue.async { [weak self] in self?.configureAndStart() }
            return
        }
        guard active, !capture.isRunning else { return }
        capture.startRunning()
        publish("Step back until your hips, knees, and ankles are in view.")
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard time - previousTime >= 0.13, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        previousTime = time
        let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: .leftMirrored)
        guard (try? handler.perform([request])) != nil,
              let person = request.results?.first,
              let joints = try? person.recognizedPoints(.all) else {
            phase = .waiting
            publish("Position your full body in the frame.")
            return
        }
        let arms = exercise == .press
        let angles = arms ? [
            angle(joints[.leftShoulder], joints[.leftElbow], joints[.leftWrist]),
            angle(joints[.rightShoulder], joints[.rightElbow], joints[.rightWrist])
        ].compactMap { $0 } : [
            angle(joints[.leftHip], joints[.leftKnee], joints[.leftAnkle]),
            angle(joints[.rightHip], joints[.rightKnee], joints[.rightAnkle])
        ].compactMap { $0 }
        guard let joint = (exercise == .squats ? angles.reduce(0, +) / Double(max(angles.count, 1)) : angles.min()),
              !angles.isEmpty else {
            phase = .waiting
            publish(arms ? "Keep your shoulder, elbow, and wrist in frame." : "Keep your hip, knee, and ankle in frame.")
            return
        }
        if joint >= 155 {
            if phase == .lowered { repetitions += 1 }
            phase = .upright
        } else if joint < (arms ? 90 : 110) && phase == .upright {
            phase = .lowered
        }
        publish(arms ? "Keep both arms in view." : "Keep your full body in view.")
    }

    func select(_ value: PoseExercise) {
        queue.async { [weak self] in
            guard let self else { return }
            self.exercise = value
            self.phase = .waiting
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

    private func angle(_ hip: VNRecognizedPoint?, _ knee: VNRecognizedPoint?, _ ankle: VNRecognizedPoint?) -> Double? {
        guard let hip, let knee, let ankle,
              min(hip.confidence, knee.confidence, ankle.confidence) >= 0.35 else { return nil }
        let a = atan2(hip.location.y - knee.location.y, hip.location.x - knee.location.x)
        let b = atan2(ankle.location.y - knee.location.y, ankle.location.x - knee.location.x)
        let degrees = abs(a - b) * 180 / .pi
        return min(degrees, 360 - degrees)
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
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = capture
        return view
    }

    func updateUIView(_ uiView: Surface, context: Context) {}
}

struct PoseScreen: View {
    let add: (PoseExercise, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = PoseCamera()
    @State private var exercise = PoseExercise.squats

    var body: some View {
        VStack(spacing: 16) {
            CameraPreview(capture: camera.capture)
                .background(FitPalette.ink)
                .clipShape(.rect(cornerRadius: 17))
            Picker("Exercise", selection: $exercise) {
                ForEach(PoseExercise.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .onChange(of: exercise) { _, value in camera.select(value) }
            Text("\(camera.count) reps").font(.largeTitle.bold()).monospacedDigit()
            Text(camera.status).multilineTextAlignment(.center)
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
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }
}
