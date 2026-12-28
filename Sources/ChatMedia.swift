import AVFoundation
import SwiftUI

struct GIFSearch: Decodable { let gifs: [ChatGIF] }
struct ChatGIF: Decodable, Identifiable {
    let id: String
    let title: String?
    let url: URL
}

struct VoiceUpload: Decodable { let url: URL }

struct GIFPicker: View {
    let api: API
    let choose: (URL) -> Void
    @State private var search = "fitness"
    @State private var results: [ChatGIF] = []
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                ForEach(results) { gif in
                    Button { choose(gif.url) } label: {
                        HStack {
                            AsyncImage(url: gif.url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                                .frame(width: 85, height: 65)
                            Text(gif.title ?? "GIF")
                        }
                    }
                }
            }
            .navigationTitle("Send a GIF")
            .searchable(text: $search)
            .onSubmit(of: .search) { Task { await load() } }
            .task { await load() }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result: GIFSearch = try await api.request("messages/gifs", query: [.init(name: "q", value: search)])
            results = result.gifs
            error = results.isEmpty ? "No GIFs found." : nil
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
final class VoiceRecorder: ObservableObject {
    @Published private(set) var recording = false
    private var recorder: AVAudioRecorder?

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission(), !Task.isCancelled else {
            throw APIError(message: "Allow microphone access to record a message.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
        try session.setActive(true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]
        let recorder = try AVAudioRecorder(url: file, settings: settings)
        guard recorder.record() else { throw APIError(message: "Could not record audio.") }
        self.recorder = recorder
        recording = true
    }

    func finish() -> (URL, Int)? {
        guard let recorder else { return nil }
        let duration = Int(recorder.currentTime.rounded(.up))
        recorder.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        self.recorder = nil
        recording = false
        return (recorder.url, duration)
    }

    func cancel() {
        if let (url, _) = finish() { try? FileManager.default.removeItem(at: url) }
    }
}

struct UploadPart {
    let field: String
    let filename: String
    let mime: String
    let data: Data
}

extension API {
    static let maxUploadBytes = 10 * 1024 * 1024

    func uploadFile<Response: Decodable>(_ path: String, field: String, filename: String,
                                         mime: String, file: Data, fields: [String: String] = [:],
                                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> Response {
        try await uploadParts(path, parts: [UploadPart(field: field, filename: filename, mime: mime, data: file)],
                              fields: fields, progress: progress)
    }

    func uploadParts<Response: Decodable>(_ path: String, parts: [UploadPart],
                                          fields: [String: String], progress: (@Sendable (Double) -> Void)? = nil) async throws -> Response {
        guard parts.allSatisfy({ $0.data.count <= Self.maxUploadBytes }) else {
            throw APIError(message: "Uploads are currently limited to 10 MB per file.")
        }
        let boundary = UUID().uuidString
        var payload = Data()
        for (key, value) in fields {
            payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        for part in parts {
            payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(part.field)\"; filename=\"\(part.filename)\"\r\nContent-Type: \(part.mime)\r\n\r\n".utf8))
            payload.append(part.data)
            payload.append(Data("\r\n".utf8))
        }
        payload.append(Data("--\(boundary)--\r\n".utf8))
        return try await request(path, method: "POST", payload: payload,
                                 contentType: "multipart/form-data; boundary=\(boundary)", progress: progress)
    }
}
