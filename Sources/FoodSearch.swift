import SwiftUI

struct SearchFood: Codable {
    let name: String
    let brand: String?
    let imageUrl: String?
    let barcode: String?
    let source: String?
    let calories: Double?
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
    @Environment(\.dismiss) private var dismiss
    let onChoose: (SearchFood) -> Void
    @State private var query = ""
    @State private var catalogue = "all"
    @State private var results: [SearchFood] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            Picker("Catalogue", selection: $catalogue) {
                Text("All foods").tag("all")
                Text("AU restaurants").tag("restaurant")
                Text("AU retail").tag("retail")
            }
            .disabled(loading)
            .onChange(of: catalogue) { _, _ in
                results = []
                error = nil
                Task { await search() }
            }
            TextField("Food or brand name", text: $query)
                .submitLabel(.search)
                .onSubmit { Task { await search() } }
            Button("Search") { Task { await search() } }
                .disabled(loading || query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
            if loading { ProgressView("Searching…") }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(Array(results.enumerated()), id: \.offset) { _, food in
                Button {
                    onChoose(food)
                    dismiss()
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
                        Text("\((food.calories ?? 0).formatted(.number.precision(.fractionLength(0)))) kcal per serving")
                            .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Food search")
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, text.count >= 2 else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let options = [URLQueryItem(name: "q", value: text)]
            var found: [SearchFood]
            var usedFallback = false
            do {
                let response: FoodSearchResult = try await api.request(
                catalogue == "all" ? "calories/food-search" : "calories/au-catalogue",
                query: catalogue == "all" ? options : options + [.init(name: "kind", value: catalogue)])
                found = response.foods.filter { $0.calories != nil }
            } catch {
                guard catalogue == "all" || catalogue == "retail" else { throw error }
                usedFallback = true
                found = try await OpenFoodLookup.search(text)
            }
            if found.isEmpty, !usedFallback, catalogue != "restaurant" {
                found = (try? await OpenFoodLookup.search(text)) ?? []
            }
            results = found
            if results.isEmpty { error = "No matching foods with calorie information. Try a different name or enter the label manually." }
        } catch { self.error = error.localizedDescription }
    }

}
