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
            NavigationStack { UniversalSearchScreen(api: api, initialQuery: query) }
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
    let initialQuery: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var users: [User] = []
    @State private var videos: [Video] = []
    @State private var recipes: [RecipeEntry] = []
    @State private var loading = false
    @State private var error: String?

    init(api: API, initialQuery: String = "") {
        self.api = api
        self.initialQuery = initialQuery
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        List {
            if loading { ProgressView("Searching…") }
            if let error { Text(error).foregroundStyle(.red) }
            if !users.isEmpty {
                Section("People") {
                    ForEach(users, id: \._id) { user in
                        if let username = user.username {
                            NavigationLink {
                                PublicProfile(api: api, username: username)
                            } label: {
                                SearchPersonRow(api: api, user: user)
                            }
                        }
                    }
                }
            }
            if !videos.isEmpty {
                Section("Videos") {
                    ForEach(videos) { video in
                        NavigationLink {
                            PostDetail(api: api, video: video, url: URL.fitTokMedia(video.videoUrl))
                        } label: {
                            SearchVideoRow(video: video)
                        }
                    }
                }
            }
            if !recipes.isEmpty {
                Section("Recipes") {
                    ForEach(recipes) { recipe in
                        NavigationLink {
                            RecipeDetails(api: api, recipe: recipe, refresh: {})
                        } label: {
                            SearchRecipeRow(recipe: recipe)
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
        .task {
            if !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await search()
            }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            async let people: [User] = api.request("users/search", query: [.init(name: "q", value: term)])
            async let foundVideos: [Video] = api.request("videos/search", query: [.init(name: "q", value: term)])
            async let page: RecipePage = api.request("recipes/feed", query: [.init(name: "search", value: term)])
            let (peopleResult, videoResult, recipePage) = try await (people, foundVideos, page)
            users = peopleResult
            videos = videoResult.filter { URL.fitTokMedia($0.videoUrl) != nil || $0.photos?.isEmpty == false }
            recipes = recipePage.recipes
        } catch let requestError { error = requestError.localizedDescription }
    }
}

private struct SearchProfile: Decodable {
    let user: User
    let videos: [Video]
}

private struct SearchPersonRow: View {
    let api: API
    let user: User
    @State private var profile: SearchProfile?

    private var displayedUser: User { profile?.user ?? user }
    private var publicVideos: [Video] { Array((profile?.videos ?? []).prefix(3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cover = displayedUser.coverPhoto {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    FitPalette.mint
                }
                .frame(maxWidth: .infinity).frame(height: 82).clipped()
                .clipShape(.rect(cornerRadius: 10))
            }
            HStack(alignment: .top, spacing: 12) {
                AvatarImage(url: displayedUser.avatar,
                            initials: displayedUser.username ?? displayedUser.displayName ?? "F", size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayedUser.displayName ?? displayedUser.username ?? "FitTok member").font(.headline)
                    if let username = displayedUser.username {
                        Text("@\(username)").font(.subheadline).foregroundStyle(FitPalette.muted)
                    }
                    if let bio = displayedUser.bio, !bio.isEmpty {
                        Text(bio).font(.caption).foregroundStyle(FitPalette.muted).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            if !publicVideos.isEmpty {
                HStack(spacing: 8) {
                    ForEach(publicVideos) { video in
                        MediaThumb(url: URL.fitTokMedia(video.thumbnail) ?? video.photos?.first?.url,
                                   systemName: "play.fill", size: CGSize(width: 78, height: 54))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: user.username) {
            guard let username = user.username else { return }
            profile = try? await api.request("users/\(username)")
        }
    }
}

private struct SearchVideoRow: View {
    let video: Video

    private var preview: URL? {
        URL.fitTokMedia(video.thumbnail) ?? video.photos?.first?.url
    }

    var body: some View {
        HStack(spacing: 12) {
            MediaThumb(url: preview, systemName: "play.fill", size: CGSize(width: 82, height: 62))
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title ?? "FitTok video").font(.headline).lineLimit(2)
                if let author = video.author {
                    Text("@\(author.username ?? author.displayName ?? "member")")
                        .font(.subheadline).foregroundStyle(FitPalette.muted)
                }
                if let description = video.description, !description.isEmpty {
                    Text(description).font(.caption).foregroundStyle(FitPalette.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

private struct SearchRecipeRow: View {
    let recipe: RecipeEntry

    var body: some View {
        HStack(spacing: 12) {
            MediaThumb(url: recipe.image, systemName: "fork.knife", size: CGSize(width: 82, height: 62))
            VStack(alignment: .leading, spacing: 4) {
                Text(recipe.title).font(.headline).lineLimit(2)
                if let author = recipe.author {
                    Text("by \(author.displayName ?? author.username ?? "FitTok member")")
                        .font(.subheadline).foregroundStyle(FitPalette.muted)
                }
                if let calories = recipe.calories { Text("\(calories.formatted()) kcal").font(.caption).foregroundStyle(FitPalette.muted) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

private struct MediaThumb: View {
    let url: URL?
    let systemName: String
    let size: CGSize

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: systemName).foregroundStyle(FitPalette.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(FitPalette.mint)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 10))
    }
}

private struct AvatarImage: View {
    let url: URL?
    let initials: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Text(String(initials.prefix(1)).uppercased())
                .font(.headline.bold()).foregroundStyle(FitPalette.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(FitPalette.mint)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
