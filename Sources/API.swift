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
    let refreshToken: String?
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
    let createdAt: String?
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
    let code: String?

    init(message: String, status: Int? = nil, code: String? = nil) {
        self.message = message
        self.status = status
        self.code = code
    }

    var errorDescription: String? { message }
}

/// A date-only key for the calorie API, using the selected local calendar day.
struct CalorieLogDay: Identifiable, Equatable {
    let id: String

    init(_ date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        id = String(format: "%04d-%02d-%02d", year, month, day)
    }
}

struct API {
    let token: String?
    var accountID: String? = nil
    var resolveToken: (@Sendable (String?) async throws -> String)? = nil
    let base = URL(string: "https://fittok-server.onrender.com/api/")!

    func addFood<FoodInput: Encodable>(_ food: FoodInput, day: CalorieLogDay, meal: String) async throws -> CalorieLog {
        try await request("calories/\(day.id)/\(meal)", method: "POST", payload: JSONEncoder().encode(food))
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
        let accessToken = try await resolveToken?(nil) ?? token
        do {
            return try await send(path, method: method, payload: payload, contentType: contentType,
                                  query: query, progress: progress, accessToken: accessToken)
        } catch let error as APIError where error.code == "SESSION_INVALID" {
            guard let resolveToken, let accessToken else { throw error }
            let refreshed = try await resolveToken(accessToken)
            guard refreshed != accessToken else { throw error }
            return try await send(path, method: method, payload: payload, contentType: contentType,
                                  query: query, progress: progress, accessToken: refreshed)
        }
    }

    private func send(_ path: String, method: String, payload: Data?, contentType: String,
                      query: [URLQueryItem], progress: (@Sendable (Double) -> Void)?,
                      accessToken: String?) async throws -> Data {
        let endpoint = base.appendingPathComponent(path)
        let url = query.isEmpty ? endpoint : endpoint.appending(queryItems: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        switch path {
        case "auth/logout", "auth/apple-push-device": request.timeoutInterval = 8
        case "calories/food-search", "calories/au-catalogue": request.timeoutInterval = 15
        default: request.timeoutInterval = 60
        }
        request.setValue(contentType == "text/csv" ? contentType : "application/json", forHTTPHeaderField: "Accept")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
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
            let details = try? JSONDecoder().decode([String: String].self, from: data)
            let message = details?["message"] ?? details?["error"] ?? "FitTok returned HTTP \(http.statusCode)."
            let legacyRejection = http.statusCode == 401 && ["Invalid token", "User not found"].contains(message)
            throw APIError(message: message, status: http.statusCode,
                           code: legacyRejection ? "SESSION_INVALID" : details?["code"])
        }
        return data
    }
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
