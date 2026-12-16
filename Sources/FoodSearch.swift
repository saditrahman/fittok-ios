import SwiftUI

struct SearchFood: Codable {
    let name: String
    let brand: String?
    let imageUrl: String?
    let barcode: String?
    let source: String?
    let calories: Double
    let protein: Double?
    let carbs: Double?
    let fat: Double?
    let fiber: Double?
    let sugar: Double?
    let sodium: Double?
    let servingSize: Double?
    let servingUnit: String?
    let servings: Double?
}

struct FoodSearchResult: Decodable { let foods: [SearchFood] }

struct FoodSearchScreen: View {
    let api: API
    let day: String
    let meal: String
    let onSaved: () -> Void
    @State private var query = ""
    @State private var catalogue = "all"
    @State private var results: [SearchFood] = []
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        List {
            Picker("Catalogue", selection: $catalogue) {
                Text("All foods").tag("all")
                Text("AU restaurants").tag("restaurant")
                Text("AU retail").tag("retail")
            }
            .disabled(loading || saving)
            .onChange(of: catalogue) { _, _ in
                results = []
                error = nil
                Task { await search() }
            }
            if loading || saving { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(Array(results.enumerated()), id: \.offset) { _, food in
                Button {
                    Task { await add(food) }
                } label: {
                    HStack(spacing: 12) {
                        if let image = URL.fitTokMedia(food.imageUrl) {
                            AsyncImage(url: image) { thumbnail in
                                thumbnail.resizable().scaledToFill()
                            } placeholder: { Color.secondary.opacity(0.12) }
                            .frame(width: 60, height: 60).clipped()
                        }
                        VStack(alignment: .leading) {
                        Text(food.name).font(.headline)
                        if let brand = food.brand, !brand.isEmpty { Text(brand).font(.caption) }
                        Text("\(food.calories.formatted(.number.precision(.fractionLength(0)))) kcal per serving")
                            .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(saving)
            }
        }
        .navigationTitle("Food search")
        .searchable(text: $query, prompt: "Search foods")
        .onSubmit(of: .search) { Task { await search() } }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, text.count >= 2 else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let options = [URLQueryItem(name: "q", value: text)]
            let response: FoodSearchResult = try await api.request(
                catalogue == "all" ? "calories/food-search" : "calories/au-catalogue",
                query: catalogue == "all" ? options : options + [.init(name: "kind", value: catalogue)])
            results = response.foods
            if results.isEmpty { error = "No foods found." }
        } catch { self.error = error.localizedDescription }
    }

    private func add(_ food: SearchFood) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let _: CalorieLog = try await api.request("calories/\(day)/\(meal)", method: "POST",
                payload: JSONEncoder().encode(food))
            onSaved()
        } catch { self.error = error.localizedDescription }
    }
}
