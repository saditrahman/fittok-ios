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
    @State private var results: [SearchFood] = []
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        List {
            if loading || saving { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(Array(results.enumerated()), id: \.offset) { _, food in
                Button {
                    Task { await add(food) }
                } label: {
                    VStack(alignment: .leading) {
                        Text(food.name).font(.headline)
                        if let brand = food.brand, !brand.isEmpty { Text(brand).font(.caption) }
                        Text("\(food.calories.formatted(.number.precision(.fractionLength(0)))) kcal per serving")
                            .font(.subheadline).foregroundStyle(.secondary)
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
            let response: FoodSearchResult = try await api.request("calories/food-search",
                query: [URLQueryItem(name: "q", value: text)])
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
