import AVFoundation
import SwiftUI
import TwilioVideo

private struct RoomCredential: Decodable {
    let token: String
    let roomName: String
}

final class WorkoutVideoSource: NSObject, VideoSource {
    private let lock = NSLock()
    private weak var destination: VideoSink?
    var sink: VideoSink? {
        get { lock.withLock { destination } }
        set { lock.withLock { destination = newValue } }
    }
    var isScreencast: Bool { false }
    func requestOutputFormat(_ format: VideoFormat) { sink?.onVideoFormatRequest(format) }

    func send(_ image: CVPixelBuffer, at time: CMTime, orientation: VideoOrientation) {
        guard let target = sink, let frame = VideoFrame(timestamp: time, buffer: image, orientation: orientation) else { return }
        target.onVideoFrame(frame)
    }
}

final class CallController: NSObject, ObservableObject, RoomDelegate, RemoteParticipantDelegate {
    @Published private(set) var status = "Connecting…"
    @Published private(set) var muted = false
    @Published private(set) var videoEnabled = false
    @Published private(set) var cameraAvailable = false
    @Published private(set) var hasPeer = false

    let remoteView = VideoView()
    private var room: Room?
    private var audio: LocalAudioTrack?
    private var video: LocalVideoTrack?
    private var remote: RemoteVideoTrack?

    @MainActor
    func start(api: API, roomName: String, source: WorkoutVideoSource) async {
        status = "Connecting…"
        do {
            let credential: RoomCredential = try await api.request("twilio/video-token", method: "POST", body: ["roomName": roomName])
            let micAllowed = await AVAudioApplication.requestRecordPermission()
            let cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            if micAllowed { audio = LocalAudioTrack(options: nil, enabled: true, name: "microphone") }
            if cameraAllowed { video = LocalVideoTrack(source: source, enabled: true, name: "camera") }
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
        video = nil
        audio = nil
        hasPeer = false
        cameraAvailable = false
        videoEnabled = false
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
        if room == self.room { hasPeer = false; status = "Waiting for your friend to reconnect…"; display(nil) }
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

struct CallVideoSurface: UIViewRepresentable {
    let view: VideoView
    func makeUIView(context: Context) -> VideoView { view }
    func updateUIView(_ uiView: VideoView, context: Context) {}
}
