import SwiftUI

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
    var id: String { _id }
}

private struct RecipePage: Decodable { let recipes: [RecipeEntry] }

struct RecipesScreen: View {
    let api: API
    @State private var revision = 0

    var body: some View {
        RemoteList(title: "Recipes", load: { () async throws -> [RecipeEntry] in
            let result: RecipePage = try await api.request("recipes/feed")
            return result.recipes
        }) { recipe in
            NavigationLink(recipe.title) {
                RecipeDetails(api: api, recipe: recipe, refresh: { revision += 1 })
            }
        }
        .id(revision)
        .toolbar {
            if api.token != nil {
                NavigationLink {
                    RecipeEditor(api: api, recipe: nil, saved: { revision += 1 })
                } label: {
                    Label("New recipe", systemImage: "plus")
                }
            }
        }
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
    let image: String
    let calories: Double
}

struct RecipeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let api: API
    let recipe: RecipeEntry?
    let saved: () -> Void
    @State private var title = ""
    @State private var description = ""
    @State private var image = ""
    @State private var ingredients = ""
    @State private var calories = 0.0
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Form {
            TextField("Title", text: $title)
            TextField("Description", text: $description, axis: .vertical)
            if recipe == nil {
                TextField("HTTPS image URL", text: $image).keyboardType(.URL).textInputAutocapitalization(.never)
            }
            TextField("Calories", value: $calories, format: .number).keyboardType(.decimalPad)
            TextField("Ingredients (one per line)", text: $ingredients, axis: .vertical).lineLimit(3...8)
                .disabled(recipe != nil)
            Button(busy ? "Saving…" : "Save recipe") { Task { await save() } }
                .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          ingredients.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (recipe == nil && URL(string: image)?.scheme != "https"))
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(recipe == nil ? "New recipe" : "Edit recipe")
        .onAppear {
            if let recipe {
                title = recipe.title
                description = recipe.description ?? ""
                image = recipe.image?.absoluteString ?? ""
                ingredients = recipe.ingredients?.map(\.name).joined(separator: "\n") ?? ""
                calories = recipe.calories ?? 0
            }
        }
    }

    private func save() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let items = recipe?.ingredients ?? ingredients.split(whereSeparator: \.isNewline)
                .map { RecipeEntry.Ingredient(name: String($0).trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.name.isEmpty }
            let draft = RecipeDraft(title: title, description: description, ingredients: items, image: image, calories: calories)
            let endpoint = recipe.map { "recipes/\($0.id)" } ?? "recipes"
            let _: RecipeEntry = try await api.request(endpoint, method: recipe == nil ? "POST" : "PUT",
                payload: JSONEncoder().encode(draft))
            dismiss()
            saved()
        } catch { self.error = error.localizedDescription }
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
            TextField("Share link or code", text: $link).textInputAutocapitalization(.never)
            Button("Open achievement") { Task { await openShare() } }.disabled(busy || link.isEmpty)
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
