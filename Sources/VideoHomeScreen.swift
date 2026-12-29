import SwiftUI

/// The Home tab is intentionally small: a searchable, video-only feed.
struct VideoHomeScreen: View {
    let api: API
    let openProfile: () -> Void
    let revision: Int
    @State private var videos: [Video] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var selectedVideo: Video?
    @State private var showSearch = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if loading && videos.isEmpty {
                Spacer()
                ProgressView("Loading videos…")
                Spacer()
            } else if let error, videos.isEmpty {
                Spacer()
                LoadStatus(loading: false, error: error, empty: "", retry: load)
                Spacer()
            } else if videos.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 52)).foregroundStyle(FitPalette.lime)
                    Text("You’re all caught up")
                        .font(.title2.bold()).foregroundStyle(FitPalette.ink)
                    Text("New FitTok videos will appear here.")
                        .foregroundStyle(FitPalette.muted)
                }
                .multilineTextAlignment(.center)
                Spacer()
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 18) {
                        ForEach(videos) { video in
                            Button { selectedVideo = video } label: {
                                VideoCard(video: video)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home-video-\(video.id)")
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                }
                .refreshable { await load() }
            }
        }
        .background(FitPalette.cream)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: revision) { await load() }
        .fullScreenCover(item: $selectedVideo) { video in
            NavigationStack {
                PostDetail(api: api, video: video, url: URL.fitTokMedia(video.videoUrl))
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close", systemImage: "xmark") { selectedVideo = nil }
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: $showSearch) {
            NavigationStack { UniversalSearchScreen(api: api) }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack {
                FitWordmark()
                Spacer()
                Button(action: openProfile) {
                    Label(api.token == nil ? "Sign in" : "Profile", systemImage: "person.crop.circle")
                }
                .font(.subheadline.weight(.semibold))
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(FitPalette.muted)
                TextField("Search people, videos, or recipes", text: $query)
                    .submitLabel(.search)
                    .onSubmit { showSearch = true }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(FitPalette.muted)
                }
                Button { showSearch = true } label: { Text("Search").fontWeight(.semibold) }
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(.white, in: Capsule())
            .overlay(Capsule().strokeBorder(FitPalette.line))
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
    }

    private func load() async {
        loading = true; error = nil
        do {
            let result: [Video] = try await api.request("videos/feed")
            guard !Task.isCancelled else { return }
            videos = result.filter { URL.fitTokMedia($0.videoUrl) != nil || $0.photos?.isEmpty == false }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loading = false
    }
}

struct UniversalSearchScreen: View {
    let api: API
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var users: [User] = []
    @State private var videos: [Video] = []
    @State private var recipes: [RecipeEntry] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if loading { ProgressView("Searching…") }
            if let error { Text(error).foregroundStyle(.red) }
            if !users.isEmpty {
                Section("People") {
                    ForEach(users, id: \._id) { user in
                        if let username = user.username {
                            NavigationLink(user.displayName ?? "@\(username)") {
                                PublicProfile(api: api, username: username)
                            }
                        }
                    }
                }
            }
            if !videos.isEmpty {
                Section("Videos") {
                    ForEach(videos) { video in
                        NavigationLink(video.title ?? "FitTok video") {
                            PostDetail(api: api, video: video, url: URL.fitTokMedia(video.videoUrl))
                        }
                    }
                }
            }
            if !recipes.isEmpty {
                Section("Recipes") {
                    ForEach(recipes) { recipe in
                        NavigationLink(recipe.title) {
                            RecipeDetails(api: api, recipe: recipe, refresh: {})
                        }
                    }
                }
            }
            if !loading && error == nil && users.isEmpty && videos.isEmpty && recipes.isEmpty && !query.isEmpty {
                ContentUnavailableView("No results", systemImage: "magnifyingglass", description: Text("Try another search.") )
            }
        }
        .navigationTitle("Search FitTok")
        .searchable(text: $query, prompt: "People, videos, or recipes")
        .onSubmit(of: .search) { Task { await search() } }
        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } } }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            async let people: [User] = api.request("users/search", query: [.init(name: "q", value: term)])
            async let foundVideos: [Video] = api.request("videos/search", query: [.init(name: "q", value: term)])
            async let page: RecipePage = api.request("recipes/feed")
            let (peopleResult, videoResult, recipePage) = try await (people, foundVideos, page)
            users = peopleResult
            videos = videoResult.filter { URL.fitTokMedia($0.videoUrl) != nil || $0.photos?.isEmpty == false }
            recipes = recipePage.recipes.filter { $0.title.localizedCaseInsensitiveContains(term) }
        } catch let requestError { error = requestError.localizedDescription }
    }
}
