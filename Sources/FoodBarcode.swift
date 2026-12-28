import AVFoundation
import SwiftUI
import VisionKit

struct FoodBarcodeScreen: View {
    let scan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permitted = false
    @State private var error: String?
    @State private var code = ""
    @State private var completed = false

    private var digits: String { code.filter { !$0.isWhitespace && $0 != "-" } }
    private var valid: Bool {
        (8...14).contains(digits.count) && digits.utf8.allSatisfy { (48...57).contains($0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if permitted && DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Section {
                        BarcodeScanner { finish($0) }
                            .frame(height: 275)
                            .listRowInsets(EdgeInsets())
                    } footer: {
                        Text("Point the camera at the barcode on the packaging.")
                    }
                }
                if let error {
                    Label(error, systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(FitPalette.muted)
                }
                Section {
                    FitInput(title: "Barcode number") {
                        TextField("Enter 8–14 digits", text: $code)
                            .keyboardType(.numberPad).monospacedDigit()
                    }
                } footer: {
                    if !code.isEmpty && !valid {
                        Text("Enter an 8–14 digit barcode.").foregroundStyle(FitPalette.error)
                    }
                }
                Button("Look up barcode") { finish(digits) }
                    .fitFormAction()
                    .disabled(!valid || completed)
            }
            .fitForm()
            .navigationTitle("Food barcode")
            .toolbar { Button("Cancel") { dismiss() } }
            .task {
                if DataScannerViewController.isSupported {
                    permitted = await AVCaptureDevice.requestAccess(for: .video)
                    if !permitted { error = "Allow camera access or enter the barcode below." }
                }
            }
        }
    }

    private func finish(_ code: String) {
        guard (8...14).contains(code.count), code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            error = "Enter an 8–14 digit barcode."
            return
        }
        guard !completed else { return }
        completed = true
        dismiss()
        scan(code)
    }
}

private struct BarcodeScanner: UIViewControllerRepresentable {
    let scanned: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scanned: scanned) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode()],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let scanned: (String) -> Void
        private var delivered = false
        init(scanned: @escaping (String) -> Void) { self.scanned = scanned }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for case .barcode(let barcode) in addedItems {
                if let code = barcode.payloadStringValue, (8...14).contains(code.count),
                   code.utf8.allSatisfy({ (48...57).contains($0) }) {
                    delivered = true
                    scanner.stopScanning()
                    scanned(code)
                    return
                }
            }
        }
    }
}

struct FoodProduct: Decodable {
    let product_name: String?
    let product_name_en: String?
    let brands: String?
    let image_front_url: String?
    let code: String?
    let serving_quantity: FoodNumber?
    let serving_quantity_unit: String?
    let serving_size: String?
    let product_quantity_unit: String?
    let nutriments: [String: FoodNumber]?

    func food(barcode: String? = nil, requireCalories: Bool = true) -> SearchFood? {
        let name = [product_name, product_name_en].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        guard let name else { return nil }
        let unit = serving_quantity_unit?.lowercased() ?? (serving_size?.lowercased().contains("ml") == true ? "ml" : "g")
        let declared = serving_quantity?.value
        let measured = declared.flatMap { $0 > 0 && ["g", "ml"].contains(unit) ? $0 : nil }
        let hasServing = measured != nil || nutriments?["energy-kcal_serving"]?.value != nil ||
            nutriments?["energy-kj_serving"]?.value != nil || nutriments?["energy_serving"]?.value != nil
        let size = measured ?? (hasServing ? 1 : 100)
        let portionUnit = measured != nil ? unit : hasServing ? "serving" : (product_quantity_unit?.lowercased() == "ml" ? "ml" : unit)
        func nutrient(_ key: String) -> Double? {
            if hasServing, let value = nutriments?[key + "_serving"]?.value { return value }
            let base = nutriments?[key + "_100g"]?.value
            return hasServing ? measured.flatMap { grams in base.map { $0 * grams / 100 } } : base
        }
        let energy = nutrient("energy-kcal") ?? (nutrient("energy-kj") ?? nutrient("energy")).map { $0 / 4.184 }
        guard !requireCalories || energy != nil else { return nil }
        return SearchFood(name: name, brand: brands, imageUrl: image_front_url,
            barcode: barcode ?? code, source: "openfoodfacts", calories: energy, protein: nutrient("proteins"),
            carbs: nutrient("carbohydrates"), fat: nutrient("fat"), fiber: nutrient("fiber"), sugar: nutrient("sugars"),
            sodium: nutrient("sodium").map { $0 * 1000 }, servingSize: size, servingUnit: portionUnit, servings: 1)
    }
}

struct FoodNumber: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let number = (try? container.decode(Double.self)) ?? (try? container.decode(String.self)).flatMap { Double($0) }
        value = number.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

enum OpenFoodLookup {
    private struct BarcodeResponse: Decodable { let product: FoodProduct? }
    private struct SearchResponse: Decodable { let products: [FoodProduct] }

    private static let fields = "product_name,product_name_en,brands,image_front_url,code,serving_size,serving_quantity,serving_quantity_unit,product_quantity_unit,nutriments"

    static func barcode(_ code: String) async throws -> SearchFood {
        let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json")!
        let data = try await get(url, query: [.init(name: "fields", value: fields)])
        guard let result = try JSONDecoder().decode(BarcodeResponse.self, from: data)
            .product?.food(barcode: code, requireCalories: false) else {
            throw APIError(message: "This barcode has no product name. Enter the details from its label.")
        }
        return result
    }

    static func search(_ query: String) async throws -> [SearchFood] {
        let url = URL(string: "https://au.openfoodfacts.org/cgi/search.pl")!
        let data = try await get(url, query: [
            .init(name: "search_terms", value: query), .init(name: "search_simple", value: "1"),
            .init(name: "action", value: "process"), .init(name: "json", value: "1"),
            .init(name: "page_size", value: "20"), .init(name: "fields", value: fields),
        ])
        return try JSONDecoder().decode(SearchResponse.self, from: data).products.compactMap { $0.food() }
    }

    private static func get(_ url: URL, query: [URLQueryItem]) async throws -> Data {
        var request = URLRequest(url: url.appending(queryItems: query), timeoutInterval: 12)
        request.setValue("FitTok-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError(message: "The food database couldn’t return results. Try again or enter the label manually.")
        }
        return data
    }
}
