import Foundation

extension URL {
    static func fitTokMedia(_ value: String?) -> URL? {
        guard let value, !value.isEmpty, let url = URL(string: value),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }
}

struct User: Decodable {
    let _id: String?
    let bio: String?
    private let avatarValue: String?
    private let coverPhotoValue: String?
    let followers: [String]?
    let username: String?
    let displayName: String?
    let email: String?

    var avatar: URL? { URL.fitTokMedia(avatarValue) }
    var coverPhoto: URL? { URL.fitTokMedia(coverPhotoValue) }

    private enum CodingKeys: String, CodingKey {
        case _id, bio, followers, username, displayName, email
        case avatarValue = "avatar"
        case coverPhotoValue = "coverPhoto"
    }
}

struct Authentication: Decodable {
    let token: String?
    let user: User?
    let pendingId: String?
    let emailVerificationRequired: Bool?
}

struct Video: Decodable, Identifiable {
    let _id: String
    let title: String?
    let description: String?
    let videoUrl: String?
    let visibility: String?
    let photos: [PostPhoto]?
    let editor: PostStyle?
    let thumbnail: String?
    let likes: [String]?
    let isLiked: Bool?
    let author: User?
    var id: String { _id }
}

struct Food: Decodable, Identifiable {
    let _id: String
    let name: String?
    let calories: Double?
    let protein: Double?
    let servings: Double?
    private let imageValue: String?
    var imageUrl: URL? { URL.fitTokMedia(imageValue) }

    private enum CodingKeys: String, CodingKey {
        case _id, name, calories, protein, servings
        case imageValue = "imageUrl"
    }

    var totalCalories: Double { (calories ?? 0) * (servings ?? 1) }
    var id: String { _id }
}

struct CalorieLog: Decodable {
    let breakfast: [Food]?
    let lunch: [Food]?
    let dinner: [Food]?
    let snacks: [Food]?
    let calorieGoal: Int?

    func entries(for meal: String) -> [Food] {
        switch meal {
        case "breakfast": return breakfast ?? []
        case "lunch": return lunch ?? []
        case "dinner": return dinner ?? []
        default: return snacks ?? []
        }
    }
}

struct WorkoutHistory: Decodable {
    let sessions: [Workout]
    let total: Int?
}

struct Workout: Codable, Identifiable {
    let _id: String
    let type: String?
    let distanceKm: Double?
    let durationSeconds: Int?
    let totalReps: Int?
    let steps: Int?
    let createdAt: String?
    let recordedAt: String?
    let cardioMode: CardioMode?

    var id: String { _id }
    var sport: TrainingSport { type == "cardio" ? .cardio : (type == "jog" ? .run : .strength) }
    var activityDate: Date? {
        guard let createdAt = recordedAt ?? createdAt else { return nil }
        return (try? Date(createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(createdAt, strategy: .iso8601))
    }
    var distance: Double { distanceKm.map { $0.isFinite ? max(0, $0) : 0 } ?? 0 }
    var seconds: Int { max(0, durationSeconds ?? 0) }
    var repetitions: Int { max(0, totalReps ?? 0) }
}

struct APIError: LocalizedError {
    let message: String
    let status: Int?

    init(message: String, status: Int? = nil) {
        self.message = message
        self.status = status
    }

    var errorDescription: String? { message }
}

struct API {
    static let expiredSession = Notification.Name("app.fittok.sessionExpired")

    let token: String?
    var sessionID: UUID? = nil
    let base = URL(string: "https://fittok-server.onrender.com/api/")!

    func addFood(_ food: NewFood, day: String, meal: String) async throws -> CalorieLog {
        try await request("calories/\(day)/\(meal)", method: "POST", payload: JSONEncoder().encode(food))
    }

    func request<Response: Decodable>(
        _ path: String,
        method: String = "GET",
        body: [String: String]? = nil,
        query: [URLQueryItem] = []
    ) async throws -> Response {
        let payload = try body.map { try JSONEncoder().encode($0) }
        return try await request(path, method: method, payload: payload, query: query)
    }

    func request<Response: Decodable>(
        _ path: String, method: String, payload: Data?, contentType: String = "application/json", query: [URLQueryItem] = [],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Response {
        let data = try await responseData(path, method: method, payload: payload, contentType: contentType, query: query, progress: progress)
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch is DecodingError { throw APIError(message: "FitTok sent an unexpected response. Please try again.") }
    }

    func exportCalories(day: String) async throws -> String {
        let query = [URLQueryItem(name: "from", value: day), URLQueryItem(name: "to", value: day)]
        let data = try await responseData("calories/export/csv", method: "GET", payload: nil,
                                          contentType: "text/csv", query: query)
        return String(decoding: data, as: UTF8.self)
    }

    private func responseData(_ path: String, method: String, payload: Data?,
                              contentType: String, query: [URLQueryItem],
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
        let endpoint = base.appendingPathComponent(path)
        let url = query.isEmpty ? endpoint : endpoint.appending(queryItems: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue(contentType == "text/csv" ? contentType : "application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let payload {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
        }
        let (data, response): (Data, URLResponse)
        do {
            if let progress, let payload {
                request.httpBody = nil
                (data, response) = try await URLSession.shared.upload(for: request, from: payload,
                    delegate: UploadProgressDelegate(progress: progress))
            } else {
                (data, response) = try await URLSession.shared.data(for: request)
            }
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw APIError(message: "Check your internet connection and try again.")
            case .timedOut, .cannotConnectToHost, .cannotFindHost:
                throw APIError(message: "FitTok couldn’t connect. Please try again shortly.")
            default: throw error
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError(message: "FitTok returned an invalid response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401, let sessionID, token != nil, path != "auth/login" {
                NotificationCenter.default.post(name: Self.expiredSession, object: sessionID)
            }
            let details = try? JSONDecoder().decode([String: String].self, from: data)
            throw APIError(message: details?["message"] ?? details?["error"] ?? "FitTok returned HTTP \(http.statusCode).", status: http.statusCode)
        }
        return data
    }
}

struct NewFood: Encodable {
    let name: String
    let calories: Double
    let protein: Double
    let source = "custom"
    let barcode: String
    let imageUrl: String
    let servingSize: Int
    let servingUnit: String
    let servings = 1
}


private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    let progress: @Sendable (Double) -> Void

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
