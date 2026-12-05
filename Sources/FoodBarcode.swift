import AVFoundation
import SwiftUI
import VisionKit

struct FoodBarcodeScreen: View {
    let scan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permitted = false
    @State private var error: String?
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                if permitted && DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    BarcodeScanner { finish($0) }
                        .frame(height: 275)
                        .listRowInsets(EdgeInsets())
                    Text("Point the camera at a food barcode.")
                }
                if let error { Text(error) }
                TextField("Barcode number", text: $code).keyboardType(.numberPad)
                Button("Look up barcode") { finish(code) }
                    .disabled(code.isEmpty)
            }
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

struct BarcodeProduct: Decodable {
    struct Product: Decodable {
        let product_name: String?
        let image_front_url: String?
        let nutriments: [String: Double]?

        private enum CodingKeys: String, CodingKey { case product_name, image_front_url, nutriments }
        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            product_name = try data.decodeIfPresent(String.self, forKey: .product_name)
            image_front_url = try data.decodeIfPresent(String.self, forKey: .image_front_url)
            let nutrients = try? data.nestedContainer(keyedBy: Nutrient.self, forKey: .nutriments)
            var numbers: [String: Double] = [:]
            for key in nutrients?.allKeys ?? [] {
                if let value = try? nutrients?.decode(Double.self, forKey: key) { numbers[key.stringValue] = value }
            }
            nutriments = numbers
        }
    }

    private struct Nutrient: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    let product: Product?

    static func lookup(_ barcode: String) async throws -> Product {
        let endpoint = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(barcode).json")!
        var request = URLRequest(url: endpoint.appending(queryItems: [
            .init(name: "fields", value: "product_name,image_front_url,nutriments")
        ]))
        request.setValue("FitTok-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let item = try JSONDecoder().decode(Self.self, from: data).product,
              item.product_name != nil else {
            throw APIError(message: "No matching food. You can enter it manually.")
        }
        return item
    }
}
