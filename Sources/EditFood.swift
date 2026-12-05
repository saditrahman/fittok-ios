import SwiftUI

struct FoodEditTarget: Identifiable {
    let meal: String
    let day: String
    let food: Food
    var id: String { food.id }
}

struct EditFoodScreen: View {
    let api: API
    let target: FoodEditTarget
    let onSave: (CalorieLog) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var calories = 0.0
    @State private var protein = 0.0
    @State private var servings = 1.0
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Food name", text: $name)
                TextField("Calories per serving", value: $calories, format: .number).keyboardType(.decimalPad)
                TextField("Protein per serving (g)", value: $protein, format: .number).keyboardType(.decimalPad)
                TextField("Servings", value: $servings, format: .number).keyboardType(.decimalPad)
                if let error { Text(error).foregroundStyle(.red) }
                Button(busy ? "Saving…" : "Save food") { Task { await save() } }
                    .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              !calories.isFinite || calories < 0 || !protein.isFinite || protein < 0 ||
                              !servings.isFinite || servings <= 0)
            }
            .navigationTitle("Edit food")
            .toolbar { Button("Cancel") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
        }
        .onAppear {
            name = target.food.name ?? ""
            calories = target.food.calories ?? 0
            protein = target.food.protein ?? 0
            servings = target.food.servings ?? 1
        }
    }

    private struct Edit: Encodable {
        let name: String
        let calories: Double
        let protein: Double
        let servings: Double
    }

    private func save() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let edited = Edit(name: name.trimmingCharacters(in: .whitespacesAndNewlines), calories: calories,
                              protein: protein, servings: servings)
            let log: CalorieLog = try await api.request("calories/\(target.day)/\(target.meal)/\(target.food.id)",
                method: "PUT", payload: JSONEncoder().encode(edited))
            onSave(log)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
