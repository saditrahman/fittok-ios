import PhotosUI
import SwiftUI

struct PostPhoto: Decodable {
    let url: URL
}

struct PostStyle: Decodable {
    let overlayText: String?
    let sticker: String?
    let filter: String?
    let textPosition: String?

    var alignment: Alignment {
        switch textPosition {
        case "top": return .top
        case "bottom": return .bottom
        default: return .center
        }
    }
}

struct PostStyling: ViewModifier {
    let style: PostStyle?

    func body(content: Content) -> some View {
        content
            .saturation(style?.filter == "mono" ? 0 : style?.filter == "vivid" ? 1.45 : 1)
            .overlay {
                if style?.filter == "warm" { Color.orange.opacity(0.13).blendMode(.screen).allowsHitTesting(false) }
            }
            .overlay(alignment: style?.alignment ?? .center) {
                if let caption = style?.overlayText, !caption.isEmpty {
                    Text(caption).font(.headline.bold()).multilineTextAlignment(.center)
                        .padding(8).background(.black.opacity(0.55), in: .capsule)
                        .foregroundStyle(.white).padding(12).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let sticker = style?.sticker, !sticker.isEmpty {
                    Text(sticker).font(.largeTitle).padding().allowsHitTesting(false)
                }
            }
    }
}

struct SlideshowDetail: View {
    let video: Video
    let photos: [PostPhoto]

    var body: some View {
        TabView {
            ForEach(Array(photos.enumerated()), id: \.offset) { _, photo in
                AsyncImage(url: photo.url) { image in
                    image.resizable().scaledToFit().modifier(PostStyling(style: video.editor))
                } placeholder: { ProgressView() }
            }
        }
        .tabViewStyle(.page)
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .background(.black)
        .accessibilityLabel("Photo slideshow")
    }
}

struct PhotoPostScreen: View {
    let api: API
    @State private var selection: [PhotosPickerItem] = []
    @State private var title = ""
    @State private var caption = ""
    @State private var overlay = ""
    @State private var sticker = ""
    @State private var filter = "none"
    @State private var privatePost = false
    @State private var busy = false
    @State private var status: String?

    var body: some View {
        Form {
            PhotosPicker(selection: $selection, maxSelectionCount: 10, selectionBehavior: .ordered, matching: .images) {
                Label(selection.isEmpty ? "Choose 2–10 photos" : "\(selection.count) selected", systemImage: "photo.on.rectangle")
            }
            Section("Post details") {
                FitInput(title: "Title") { TextField("Name your slideshow", text: $title) }
                FitInput(title: "Caption") { TextField("Add a caption", text: $caption, axis: .vertical).lineLimit(1...5) }
            }
            Section("Appearance") {
                FitInput(title: "Overlay text") { TextField("Optional", text: $overlay) }
                FitInput(title: "Sticker") { TextField("Optional", text: $sticker) }
                Picker("Filter", selection: $filter) {
                    ForEach(["none", "vivid", "warm", "mono"], id: \.self) { Text($0.capitalized) }
                }
            }
            Toggle("Private post", isOn: $privatePost)
            Button(busy ? "Uploading…" : "Post slideshow") { Task { await publish() } }
                .fitFormAction()
                .disabled(busy || selection.count < 2 || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let status { Text(status) }
        }
        .fitForm()
        .navigationTitle("Photo slideshow")
    }

    private func publish() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            var photos: [UploadPart] = []
            for (index, item) in selection.enumerated() {
                guard let raw = try await item.loadTransferable(type: Data.self),
                      let photo = UIImage(data: raw)?.jpegData(compressionQuality: 0.72), photo.count < 8 * 1024 * 1024 else {
                    throw APIError(message: "Choose photos under 8 MB each.")
                }
                photos.append(.init(field: "photos", filename: "photo-\(index).jpg", mime: "image/jpeg", data: photo))
            }
            let _: Video = try await api.uploadParts("videos/upload-slideshow", parts: photos,
                fields: ["title": title, "description": caption, "overlayText": overlay, "sticker": sticker,
                         "filter": filter, "visibility": privatePost ? "private" : "public"])
            status = "Slideshow posted."
            selection = []; title = ""; caption = ""; overlay = ""; sticker = ""; filter = "none"
        } catch { status = error.localizedDescription }
    }
}
