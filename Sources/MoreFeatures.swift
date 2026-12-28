import SwiftUI
import PhotosUI
import ImageIO

struct RecipeEntry: Decodable, Identifiable {
    struct Ingredient: Codable {
        let name: String
        var quantity: Double = 1
        var unit = "serving"
    }
    let _id: String
    let title: String
    let description: String?
    let ingredients: [Ingredient]?
    let image: URL?
    let author: User?
    let comments: [VideoComment]?
    let calories: Double?
    let createdAt: String?
    var id: String { _id }
}

struct RecipePage: Decodable { let recipes: [RecipeEntry] }

struct RecipeFeedCard: View {
    let recipe: RecipeEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(1.78, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        AsyncImage(url: URL.fitTokMedia(recipe.image?.absoluteString)) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "fork.knife").font(.largeTitle)
                                .foregroundStyle(FitPalette.muted)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(FitPalette.mint)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Label("Recipe", systemImage: "fork.knife")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(10).background(FitPalette.ink.opacity(0.85), in: Capsule())
                        .padding(12)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(recipe.title).font(.headline).foregroundStyle(FitPalette.ink).lineLimit(2)
                HStack {
                    if let author = recipe.author?.displayName ?? recipe.author?.username { Text(author) }
                    if let calories = recipe.calories, calories > 0 { Text("\(calories.formatted()) kcal") }
                }
                .font(.subheadline).foregroundStyle(FitPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .background(.white, in: .rect(cornerRadius: 20))
        .clipShape(.rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(FitPalette.line))
        .accessibilityElement(children: .combine)
    }
}

struct RecipesScreen: View {
    let api: API
    let feedChanged: () -> Void
    @State private var revision = 0

    var body: some View {
        RemoteList(title: "Recipes", load: { () async throws -> [RecipeEntry] in
            let result: RecipePage = try await api.request("recipes/feed")
            return result.recipes
        }) { recipe in
            NavigationLink(recipe.title) {
                RecipeDetails(api: api, recipe: recipe, refresh: refresh)
            }
        }
        .id(revision)
        .toolbar {
            if api.token != nil {
                NavigationLink {
                    RecipeEditor(api: api, recipe: nil, saved: refresh)
                } label: {
                    Label("New recipe", systemImage: "plus")
                }
            }
        }
    }

    private func refresh() {
        revision += 1
        feedChanged()
    }
}

struct RecipeDetails: View {
    @EnvironmentObject private var live: LiveSessions
    @Environment(\.dismiss) private var dismiss
    let api: API
    @State var recipe: RecipeEntry
    let refresh: () -> Void
    @State private var comment = ""
    @State private var status: String?
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let image = recipe.image, image.scheme == "https" {
                AsyncImage(url: image) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                    .frame(maxHeight: 220)
            }
            if let description = recipe.description { Text(description) }
            if let calories = recipe.calories { LabeledContent("Calories", value: calories.formatted() + " kcal") }
            Section("Ingredients") {
                ForEach(Array((recipe.ingredients ?? []).enumerated()), id: \.offset) { _, item in
                    LabeledContent(item.name, value: "\(item.quantity.formatted()) \(item.unit)")
                }
            }
            if api.token != nil {
                Button("Like or unlike", systemImage: "heart") { Task { await react() } }.disabled(busy)
            }
            Section("Comments") {
                ForEach(recipe.comments ?? []) { row in
                    VStack(alignment: .leading) {
                        Text(row.author?.username ?? "FitTok member").font(.caption.bold())
                        Text(row.text ?? "")
                    }
                }
                if api.token != nil {
                    TextField("Write a comment", text: $comment)
                    Button("Post comment") { Task { await reply() } }
                        .disabled(busy || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || comment.count > 500)
                }
            }
            if let status { Text(status) }
        }
        .navigationTitle(recipe.title)
        .toolbar {
            if let account = live.account, account == recipe.author?._id {
                Menu("Manage recipe", systemImage: "ellipsis.circle") {
                    NavigationLink("Edit recipe") { RecipeEditor(api: api, recipe: recipe, saved: refresh) }
                    Button("Delete recipe", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .confirmationDialog("Delete this recipe?", isPresented: $confirmDelete) {
            Button("Delete recipe", role: .destructive) { Task { await remove() } }
        }
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        do { recipe = try await api.request("recipes/\(recipe.id)") }
        catch { status = error.localizedDescription }
    }

    private func react() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let result: RecipeReaction = try await api.request("recipes/\(recipe.id)/like", method: "POST")
            status = result.liked == true ? "Recipe liked." : "Like removed."
        } catch { status = error.localizedDescription }
    }

    private func reply() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let _: VideoComment = try await api.request("recipes/\(recipe.id)/comment", method: "POST", body: ["text": comment])
            comment = ""
            await reload()
        } catch { status = error.localizedDescription }
    }

    private func remove() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let _: ServerMessage = try await api.request("recipes/\(recipe.id)", method: "DELETE")
            dismiss()
            refresh()
        } catch { status = error.localizedDescription }
    }
}

private struct RecipeReaction: Decodable { let liked: Bool? }

private struct RecipeDraft: Encodable {
    let title: String
    let description: String
    let ingredients: [RecipeEntry.Ingredient]
    let calories: Double
}

private struct RecipeSaveResult: Decodable { let _id: String }

struct RecipeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let api: API
    let recipe: RecipeEntry?
    let saved: () -> Void
    @State private var title = ""
    @State private var description = ""
    @State private var selection: PhotosPickerItem?
    @State private var photo: Data?
    @State private var loadingPhoto = false
    @State private var uploadProgress: Double?
    @State private var postID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)).lowercased()
    @State private var ingredients = ""
    @State private var calories = 0.0
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section("Recipe details") {
                FitInput(title: "Title") { TextField("Name your recipe", text: $title) }
                FitInput(title: "Description") {
                    TextField("Describe the dish and preparation", text: $description, axis: .vertical).lineLimit(2...8)
                }
            }
            if recipe == nil {
                PhotosPicker(selection: $selection, matching: .images) {
                    Label(photo == nil ? "Choose recipe photo" : "Replace photo", systemImage: "photo")
                }
                Text("Your recipe and photo will appear in the public feed.")
                    .font(.footnote).foregroundStyle(.secondary)
                if loadingPhoto { ProgressView("Preparing photo…") }
                if let photo, let preview = UIImage(data: photo) {
                    Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 240)
                        .accessibilityLabel("Recipe photo preview")
                }
            }
            Section("Nutrition and ingredients") {
                LabeledContent("Calories") {
                    TextField("Calories", value: $calories, format: .number).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).monospacedDigit()
                    Text("kcal")
                }
                FitInput(title: "Ingredients") {
                    TextField("One ingredient per line", text: $ingredients, axis: .vertical).lineLimit(3...8)
                        .disabled(recipe != nil)
                }
            }
            Button(busy ? "Saving…" : (recipe == nil ? "Publish recipe" : "Save recipe")) { Task { await save() } }
                .fitFormAction()
                .disabled(loadingPhoto || (recipe == nil && photo == nil) || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          ingredients.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let uploadProgress { ProgressView(value: uploadProgress) }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .navigationBarBackButtonHidden(busy)
        .fitForm()
        .navigationTitle(recipe == nil ? "New recipe" : "Edit recipe")
        .task(id: selection) { await preparePhoto(selection) }
        .onAppear {
            if let recipe {
                title = recipe.title
                description = recipe.description ?? ""
                ingredients = recipe.ingredients?.map(\.name).joined(separator: "\n") ?? ""
                calories = recipe.calories ?? 0
            }
        }
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false; uploadProgress = nil }
        do {
            let items = recipe?.ingredients ?? ingredients.split(whereSeparator: \.isNewline)
                .map { RecipeEntry.Ingredient(name: String($0).trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.name.isEmpty }
            guard !items.isEmpty, items.count <= 40, items.allSatisfy({ $0.name.count <= 150 }),
                  title.count <= 100, description.count <= 2000, (0...10000).contains(calories) else {
                throw APIError(message: "Use up to 100 characters for the title, 2,000 for the description, and 40 ingredients. Calories must be between 0 and 10,000.")
            }
            let draft = RecipeDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                    description: description, ingredients: items, calories: calories)
            let payload = try JSONEncoder().encode(draft)
            if let recipe {
                let _: RecipeSaveResult = try await api.request("recipes/\(recipe.id)", method: "PUT", payload: payload)
            } else if let photo {
                uploadProgress = 0
                let _: RecipeSaveResult = try await api.uploadFile("recipes/upload", field: "photo", filename: "recipe.jpg",
                    mime: "image/jpeg", file: photo, fields: ["draft": String(decoding: payload, as: UTF8.self), "postId": postID],
                    progress: { value in Task { @MainActor in if busy { uploadProgress = value } } })
            } else { return }
            dismiss()
            saved()
        } catch { self.error = error.localizedDescription }
    }

    private func preparePhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingPhoto = true
        photo = nil
        error = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600,
                  ] as CFDictionary),
                  let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85), jpeg.count <= 5 * 1024 * 1024 else {
                throw APIError(message: "This photo could not be prepared. Choose another image.")
            }
            guard !Task.isCancelled else { return }
            photo = jpeg
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
        if !Task.isCancelled { loadingPhoto = false }
    }
}

struct InboxItem: Decodable, Identifiable {
    let _id: String
    let type: String?
    let read: Bool?
    let sender: User?
    var id: String { _id }
}

struct NotificationsScreen: View {
    let api: API
    @State private var items: [InboxItem] = []
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if items.isEmpty && !busy && error == nil { Text("No notifications yet").foregroundStyle(.secondary) }
            ForEach(items) { item in
                Button {
                    Task { await update("notifications/\(item.id)/read", method: "PUT") }
                } label: {
                    HStack {
                        if item.read != true { Circle().fill(FitPalette.coral).frame(width: 8, height: 8) }
                        Text(item.sender?.displayName ?? item.sender?.username ?? "FitTok")
                        Spacer()
                        Text((item.type ?? "Update").replacingOccurrences(of: "_", with: " ").capitalized)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { Task { await update("notifications/\(item.id)", method: "DELETE") } }
                }
            }
        }
        .navigationTitle("Notifications")
        .toolbar {
            Button("Mark all read") { Task { await update("notifications/mark-read", method: "PUT") } }
                .disabled(busy || items.isEmpty)
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { items = try await api.request("notifications"); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func update(_ path: String, method: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let _: ServerMessage = try await api.request(path, method: method)
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

struct SharedAchievement: Decodable {
    let title: String
    let value: String?
    let subtitle: String?
    let imageUrl: URL?
}

struct SharedAchievementScreen: View {
    let api: API
    @State private var link = ""
    @State private var result: SharedAchievement?
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        Form {
            FitInput(title: "Share link or code") {
                TextField("Paste a FitTok link or code", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button("Open achievement") { Task { await openShare() } }
                .fitFormAction().disabled(busy || link.isEmpty)
            if let status { Text(status) }
            if let result {
                Section(result.title) {
                    if let image = result.imageUrl, image.scheme == "https" {
                        AsyncImage(url: image) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 160)
                    }
                    if let value = result.value { Text(value).font(.title2.bold()) }
                    if let note = result.subtitle { Text(note) }
                }
            }
        }
        .fitForm()
        .navigationTitle("Shared achievement")
    }

    private func openShare() async {
        let slug = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines))?.lastPathComponent ?? ""
        guard !busy, !slug.isEmpty, slug.count <= 80, slug.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            status = "Enter a valid FitTok share code."
            return
        }
        busy = true; defer { busy = false }
        do { result = try await api.request("shares/\(slug)"); status = nil }
        catch { result = nil; status = error.localizedDescription }
    }
}
