import AVFoundation
import SwiftUI
import TwilioVideo

private struct RoomCredential: Decodable {
    let token: String
    let roomName: String
}

final class CallController: NSObject, ObservableObject, RoomDelegate, RemoteParticipantDelegate {
    @Published private(set) var status = "Connecting…"
    @Published private(set) var muted = false
    @Published private(set) var videoEnabled = false
    @Published private(set) var cameraAvailable = false
    @Published private(set) var hasPeer = false

    let localView = VideoView()
    let remoteView = VideoView()
    private var room: Room?
    private var camera: CameraSource?
    private var audio: LocalAudioTrack?
    private var video: LocalVideoTrack?
    private var remote: RemoteVideoTrack?

    @MainActor
    func start(api: API, roomName: String) async {
        do {
            let credential: RoomCredential = try await api.request("twilio/video-token", method: "POST", body: ["roomName": roomName])
            let micAllowed = await AVAudioApplication.requestRecordPermission()
            let device = CameraSource.captureDevice(position: .front)
            let cameraAllowed = if device != nil { await AVCaptureDevice.requestAccess(for: .video) } else { false }
            guard !Task.isCancelled else { return }
            if micAllowed { audio = LocalAudioTrack(options: nil, enabled: true, name: "microphone") }
            if cameraAllowed, let device,
               let source = CameraSource(options: CameraSourceOptions { _ in }, delegate: nil) {
                camera = source
                video = LocalVideoTrack(source: source, enabled: true, name: "camera")
                video?.addRenderer(localView)
                localView.shouldMirror = true
                source.startCapture(device: device) { [weak self] _, _, error in
                    if let error {
                        DispatchQueue.main.async { self?.status = error.localizedDescription }
                    }
                }
            }
            cameraAvailable = video != nil
            videoEnabled = cameraAvailable
            muted = audio == nil
            let options = ConnectOptions(token: credential.token) { builder in
                builder.roomName = credential.roomName
                builder.audioTracks = self.audio.map { [$0] } ?? []
                builder.videoTracks = self.video.map { [$0] } ?? []
            }
            room = TwilioVideoSDK.connect(options: options, delegate: self)
        } catch where !Task.isCancelled { status = error.localizedDescription }
        catch {}
    }

    func toggleMute() {
        guard let audio else { return }
        muted.toggle()
        audio.isEnabled = !muted
    }

    func toggleCamera() {
        guard let video else { return }
        videoEnabled.toggle()
        video.isEnabled = videoEnabled
    }

    func stop() {
        room?.disconnect()
        room = nil
        camera?.stopCapture()
        camera = nil
        video?.removeRenderer(localView)
        video = nil
        audio = nil
        display(nil)
    }

    func roomDidConnect(room: Room) {
        guard room == self.room else { return }
        hasPeer = !room.remoteParticipants.isEmpty
        status = room.remoteParticipants.isEmpty ? "Waiting for the other person…" : "Connected"
        for participant in room.remoteParticipants { observe(participant) }
    }

    func roomDidDisconnect(room: Room, error: Error?) {
        guard room == self.room else { return }
        status = error?.localizedDescription ?? "Call disconnected."
        stop()
    }

    func roomDidFailToConnect(room: Room, error: Error) {
        guard room == self.room else { return }
        status = error.localizedDescription
        stop()
    }

    func roomIsReconnecting(room: Room, error: Error) {
        if room == self.room { status = "Reconnecting…" }
    }

    func roomDidReconnect(room: Room) {
        if room == self.room { status = "Connected" }
    }

    func participantDidConnect(room: Room, participant: RemoteParticipant) {
        if room == self.room { status = "Connected"; hasPeer = true; observe(participant) }
    }

    func participantDidDisconnect(room: Room, participant: RemoteParticipant) {
        if room == self.room { status = "The other person left."; display(nil) }
    }

    private func observe(_ participant: RemoteParticipant) {
        participant.delegate = self
        if let track = participant.remoteVideoTracks.compactMap(\.remoteTrack).first { display(track) }
    }

    func didSubscribeToVideoTrack(videoTrack: RemoteVideoTrack, publication: RemoteVideoTrackPublication,
                                  participant: RemoteParticipant) {
        display(videoTrack)
    }

    func didUnsubscribeFromVideoTrack(videoTrack: RemoteVideoTrack, publication: RemoteVideoTrackPublication,
                                      participant: RemoteParticipant) {
        if remote == videoTrack { display(nil) }
    }

    private func display(_ track: RemoteVideoTrack?) {
        guard remote != track else { return }
        remote?.removeRenderer(remoteView)
        remote = track
        remote?.addRenderer(remoteView)
    }
}

private struct CallVideoSurface: UIViewRepresentable {
    let view: VideoView
    func makeUIView(context: Context) -> VideoView { view }
    func updateUIView(_ uiView: VideoView, context: Context) {}
}

struct TrainingVideoPanel: View {
    let api: API
    let room: String
    @State private var retry = 0
    @StateObject private var controller = CallController()

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                CallVideoSurface(view: controller.remoteView).background(.black)
                if controller.videoEnabled {
                    CallVideoSurface(view: controller.localView)
                        .frame(width: 65, height: 86).clipShape(.rect(cornerRadius: 8)).padding(8)
                }
            }
            .frame(height: 170)
            .clipShape(.rect(cornerRadius: 13))
            Text(controller.status).font(.caption).multilineTextAlignment(.center)
            HStack {
                Button(controller.muted ? "Unmute" : "Mute", systemImage: controller.muted ? "mic.slash" : "mic") {
                    controller.toggleMute()
                }
                if controller.cameraAvailable {
                    Button(controller.videoEnabled ? "Camera off" : "Camera on",
                           systemImage: controller.videoEnabled ? "video" : "video.slash") { controller.toggleCamera() }
                }
                Button("Reconnect", systemImage: "arrow.clockwise") { controller.stop(); retry += 1 }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
        }
        .task(id: retry) { await controller.start(api: api, roomName: room) }
        .onDisappear { controller.stop() }
    }
}
