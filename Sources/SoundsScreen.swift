import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SoundItem: Decodable, Identifiable {
    let _id: String
    let title: String
    let artist: String?
    let audioUrl: URL?
    let usageCount: Int?
    var id: String { _id }
}

private struct SoundList: Decodable { let sounds: [SoundItem] }
private struct SoundDetail: Decodable { let sound: SoundItem; let posts: [Video] }

struct SoundsScreen: View {
    let api: API
    var pick: ((SoundItem) -> Void)? = nil
    @State private var query = ""
    @State private var sounds: [SoundItem] = []
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        List {
            if busy { ProgressView() }
            if let status { Text(status) }
            ForEach(sounds) { sound in
                if let pick {
                    Button { pick(sound) } label: { label(sound) }
                        .disabled(sound.audioUrl?.scheme != "https")
                } else {
                    NavigationLink { SoundDetailsScreen(api: api, sound: sound) } label: { label(sound) }
                }
            }
        }
        .navigationTitle("Sounds")
        .searchable(text: $query, prompt: "Title or artist")
        .onSubmit(of: .search) { Task { await load() } }
        .task { await load() }
        .refreshable { await load() }
        .toolbar {
            if api.token != nil && pick == nil {
                NavigationLink { SoundUploadScreen(api: api) { sound in sounds.insert(sound, at: 0) } } label: {
                    Label("Upload sound", systemImage: "plus")
                }
            }
        }
    }

    private func label(_ sound: SoundItem) -> some View {
        VStack(alignment: .leading) {
            Text(sound.title).font(.headline)
            if let artist = sound.artist, !artist.isEmpty { Text(artist).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let result: SoundList = try await api.request("sounds", query: [.init(name: "q", value: query)])
            sounds = result.sounds
            status = sounds.isEmpty ? "No sounds found." : nil
        } catch { status = error.localizedDescription }
    }
}

struct SoundDetailsScreen: View {
    let api: API
    let sound: SoundItem
    @State private var posts: [Video] = []
    @State private var error: String?

    var body: some View {
        List {
            if let url = sound.audioUrl, url.scheme == "https" {
                NavigationLink("Play sound") { PlaybackScreen(url: url).navigationTitle(sound.title) }
            }
            if let count = sound.usageCount { LabeledContent("Posts using this sound", value: count.formatted()) }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(posts) { post in
                let media = post.videoUrl.flatMap(URL.init(string:))
                let url = media?.scheme == "https" ? media : nil
                if url != nil || post.photos?.isEmpty == false {
                    NavigationLink(post.title ?? "Post") { PostDetail(api: api, video: post, url: url) }
                }
            }
        }
        .navigationTitle(sound.title)
        .task {
            do {
                let result: SoundDetail = try await api.request("sounds/\(sound.id)")
                posts = result.posts
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SoundUploadScreen: View {
    let api: API
    let saved: (SoundItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source: URL?
    @State private var selecting = false
    @State private var title = ""
    @State private var artist = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Button(source?.lastPathComponent ?? "Choose audio file") { selecting = true }.disabled(busy)
            Section("Sound details") {
                FitInput(title: "Title") { TextField("Name your sound", text: $title) }
                FitInput(title: "Artist") { TextField("Artist name", text: $artist) }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button(busy ? "Uploading…" : "Upload sound") { Task { await upload() } }
                .fitFormAction()
                .disabled(busy || source == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .fitForm()
        .navigationTitle("Upload sound")
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.audio]) { result in
            switch result { case .success(let url): source = url; case .failure(let error): self.error = error.localizedDescription }
        }
    }

    private func upload() async {
        guard let source, !busy else { return }
        busy = true; defer { busy = false }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let ext = source.pathExtension.lowercased()
            guard ["mp3", "m4a", "wav", "ogg", "aac", "webm"].contains(ext),
                  let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= API.maxUploadBytes else {
                throw APIError(message: "Choose a supported audio file of 10 MB or less.")
            }
            let duration = try await AVURLAsset(url: source).load(.duration).seconds
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "audio/\(ext)"
            let sound: SoundItem = try await api.uploadFile("sounds", field: "audio", filename: "sound.\(ext)", mime: mime,
                file: Data(contentsOf: source), fields: ["title": title, "artist": artist,
                    "duration": duration.isFinite ? String(duration) : "0"])
            saved(sound)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
