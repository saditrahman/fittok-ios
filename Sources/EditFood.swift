import SwiftUI

struct FoodEditTarget: Identifiable {
    let meal: String
    let day: String
    let food: Food
    var id: String { food.id }
}

struct FoodValueField: View {
    let title: String
    @Binding var value: Double?
    var unit = ""
    var optional = false

    var body: some View {
        LabeledContent(title) {
            TextField(optional ? "Optional" : "Required", value: $value, format: .number.grouping(.never))
                .keyboardType(.decimalPad)
                .accessibilityLabel(unit.isEmpty ? title : "\(title) in \(unit)")
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .foregroundStyle(FitPalette.ink)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }
}

struct FoodTotalRow: View {
    let calories: Double?
    let servings: Double?

    var body: some View {
        if let calories, let servings, calories >= 0, servings > 0, (calories * servings).isFinite {
            LabeledContent("Calories to log") {
                Text("\((calories * servings).formatted(.number.precision(.fractionLength(0)))) kcal")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .monospacedDigit().foregroundStyle(FitPalette.ink)
            }
            .font(.subheadline.weight(.semibold))
            .listRowBackground(FitPalette.mint)
        }
    }
}

struct EditFoodScreen: View {
    let api: API
    let target: FoodEditTarget
    let onSave: (CalorieLog) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var calories: Double?
    @State private var protein: Double?
    @State private var servings: Double?
    @State private var busy = false
    @State private var error: String?

    private var valid: Bool {
        guard let calories, let servings else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (0...10000).contains(calories) && (0...1000).contains(protein ?? 0) &&
            servings > 0 && servings <= 100
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(target.meal.capitalized) {
                    FitInput(title: "Food name") { TextField("Enter food name", text: $name) }
                    FoodValueField(title: "Servings eaten", value: $servings)
                }
                Section("Per serving") {
                    FoodValueField(title: "Calories", value: $calories, unit: "kcal")
                    FoodValueField(title: "Protein", value: $protein, unit: "g", optional: true)
                }
                FoodTotalRow(calories: calories, servings: servings)
                if let error { Text(error).foregroundStyle(FitPalette.error) }
                Button(busy ? "Saving…" : "Save food") { Task { await save() } }
                    .fitFormAction()
                    .disabled(!valid)
            }
            .fitForm()
            .disabled(busy)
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
        guard !busy, valid, let calories, let servings else { return }
        busy = true; defer { busy = false }
        do {
            let edited = Edit(name: name.trimmingCharacters(in: .whitespacesAndNewlines), calories: calories,
                              protein: protein ?? 0, servings: servings)
            let log: CalorieLog = try await api.request("calories/\(target.day)/\(target.meal)/\(target.food.id)",
                method: "PUT", payload: JSONEncoder().encode(edited))
            onSave(log)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
