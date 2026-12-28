import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class BackgroundVideoUploads: NSObject, ObservableObject {
    static let sessionIdentifier = "app.fittok.mobile.ios.video-uploads"
    static let shared = BackgroundVideoUploads()

    struct Upload: Codable, Identifiable {
        enum State: String, Codable { case uploading, failed, published }
        let id: UUID
        let account: String
        let title: String
        var movieBytes: Int?
        var taskID: Int?
        var state: State = .uploading
        var error: String?
    }

    @Published private(set) var uploads: [Upload] = []
    @Published private(set) var fractions: [UUID: Double] = [:]
    @Published private(set) var publishedAccount: String?
    @Published private(set) var publicationVersion = 0
    private var responses: [Int: Data] = [:]
    private var backgroundCompletion: (() -> Void)?
    private var pendingNotifications = 0
    private var eventsDrained = false
    private let key = "fittok.video-uploads.v1"
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 24 * 60 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Upload].self, from: data) {
            uploads = saved
        }
    }

    func activate() { _ = session }

    func reconcileInterruptedUploads() async {
        let pending = Set(uploads.compactMap(\.taskID))
        guard !pending.isEmpty else { return }
        // Give iOS a chance to deliver completions when FitTok is relaunched.
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        let tasks = Set(await session.allTasks.map(\.taskIdentifier))
        let missing = pending.subtracting(tasks)
        for (index, upload) in uploads.enumerated() where upload.taskID.map(missing.contains) == true {
            uploads[index].state = .failed
            uploads[index].error = "Upload interrupted. Retry from Create."
            uploads[index].taskID = nil
            fractions[upload.id] = nil
        }
        if !missing.isEmpty { save() }
    }

    func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        backgroundCompletion = completion
        activate()
        completeBackgroundEventsIfReady()
    }

    func enqueue(movie: URL, fields: [String: String], id: UUID, account: String, api: API) async throws {
        guard api.token != nil else { throw APIError(message: "Sign in before publishing.") }
        guard !uploads.contains(where: { $0.id == id }),
              uploads.filter({ $0.account == account && $0.state != .published }).count < 5 else {
            throw APIError(message: "Finish or remove an existing upload before adding another.")
        }
        let size = try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= VideoEdits.deliveryLimit else {
            throw APIError(message: "This export exceeds FitTok’s 10 MB upload limit. Try trimming the clip.")
        }
        let destination = try bodyFile(id)
        do {
            try await Self.writeUpload(movie: movie, destination: destination, fields: fields, boundary: id.uuidString)
            try Task.checkCancellation()
            var job = Upload(id: id, account: account, title: fields["title"] ?? "Video")
            job.movieBytes = size
            try start(&job, api: api, body: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func retry(_ id: UUID, account: String, api: API) throws {
        guard var upload = uploads.first(where: { $0.id == id && $0.account == account && $0.state == .failed }) else { return }
        let file = try bodyFile(id)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw APIError(message: "The prepared video is unavailable. Choose it again in Create.")
        }
        // Older saved jobs only have the multipart body. Re-prepare oversized legacy jobs.
        let bytes = try upload.movieBytes ?? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let bytes, bytes <= API.maxUploadBytes else {
            throw APIError(message: "Prepare this clip again in Create to fit the 10 MB limit.")
        }
        try start(&upload, api: api, body: file)
    }

    func cancel(_ id: UUID, account: String) async {
        guard let index = uploads.firstIndex(where: { $0.id == id && $0.account == account && $0.state == .uploading }),
              let taskID = uploads[index].taskID else { return }
        uploads[index].state = .failed
        uploads[index].error = "Upload cancelled. You can retry."
        uploads[index].taskID = nil
        fractions[id] = nil
        save()
        for task in await session.allTasks where task.taskIdentifier == taskID { task.cancel() }
    }

    func cancelForSignOut(account: String) async {
        let active = uploads.filter { $0.account == account && $0.state == .uploading }
        for job in active { await cancel(job.id, account: account) }
    }

    func remove(_ id: UUID, account: String) {
        guard let index = uploads.firstIndex(where: { $0.id == id && $0.account == account && $0.state != .uploading }) else { return }
        uploads.remove(at: index)
        if let file = try? bodyFile(id) { try? FileManager.default.removeItem(at: file) }
        save()
    }

    private func start(_ upload: inout Upload, api: API, body: URL) throws {
        guard let token = api.token else { throw APIError(message: "Sign in to retry this upload.") }
        var request = URLRequest(url: api.base.appendingPathComponent("videos/upload"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-FitTok-Video-Prepared")
        request.setValue("multipart/form-data; boundary=\(upload.id.uuidString)", forHTTPHeaderField: "Content-Type")
        let task = session.uploadTask(with: request, fromFile: body)
        task.taskDescription = upload.id.uuidString
        upload.taskID = task.taskIdentifier
        upload.state = .uploading
        upload.error = nil
        fractions[upload.id] = 0
        if let index = uploads.firstIndex(where: { $0.id == upload.id }) { uploads[index] = upload }
        else { uploads.insert(upload, at: 0) }
        save()
        task.resume()
    }

    private func save() {
        var completed = 0
        uploads.removeAll { upload in
            guard upload.state == .published else { return false }
            completed += 1
            return completed > 20
        }
        if let data = try? JSONEncoder().encode(uploads) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func bodyFile(_ id: UUID) throws -> URL {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
            .appendingPathComponent("VideoUploads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var uncached = folder
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try uncached.setResourceValues(attributes)
        return folder.appendingPathComponent(id.uuidString)
    }

    private nonisolated static func writeUpload(movie: URL, destination: URL, fields: [String: String], boundary: String) async throws {
        try Data().write(to: destination, options: .completeFileProtectionUntilFirstUserAuthentication)
        let input = try FileHandle(forReadingFrom: movie)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        for (key, value) in fields {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"video\"; filename=\"fittok.mp4\"\r\nContent-Type: video/mp4\r\n\r\n".utf8))
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    private func finish(taskID: Int, status: Int?, error: Error?) {
        let body = responses.removeValue(forKey: taskID) ?? Data()
        guard let index = uploads.firstIndex(where: { $0.taskID == taskID }) else { return }
        let id = uploads[index].id
        uploads[index].taskID = nil
        fractions[id] = nil
        if error == nil, let status, (200..<300).contains(status) {
            uploads[index].state = .published
            if let file = try? bodyFile(id) { try? FileManager.default.removeItem(at: file) }
            publishedAccount = uploads[index].account
            publicationVersion += 1
        } else {
            uploads[index].state = .failed
            switch status {
            case 401: uploads[index].error = "Sign in again, then retry."
            case 413, 422: uploads[index].error = "FitTok couldn’t publish this export. Try a shorter clip."
            default:
                let details = try? JSONDecoder().decode([String: String].self, from: body)
                let message = details?["message"] ?? details?["error"] ?? ""
                uploads[index].error = message.lowercased().contains("eager")
                    ? "The video provider couldn’t process the export. Try a shorter clip."
                    : "The upload couldn’t finish. You can retry from Create."
            }
        }
        let published = uploads[index].state == .published
        save()
        let content = UNMutableNotificationContent()
        content.title = published ? "FitTok video published" : "FitTok video upload interrupted"
        content.body = published ? "Your video is ready in FitTok." : "Open Create to retry your video upload."
        content.sound = .default
        pendingNotifications += 1
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)) { _ in
            DispatchQueue.main.async {
                self.pendingNotifications -= 1
                self.completeBackgroundEventsIfReady()
            }
        }
    }

    private func completeBackgroundEventsIfReady() {
        guard eventsDrained, pendingNotifications == 0, let completion = backgroundCompletion else { return }
        eventsDrained = false
        backgroundCompletion = nil
        completion()
    }
}

extension BackgroundVideoUploads: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskID = dataTask.taskIdentifier
        DispatchQueue.main.async {
            if self.responses[taskID, default: Data()].count + data.count <= 128 * 1024 {
                self.responses[taskID, default: Data()].append(data)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let taskID = task.taskIdentifier
        DispatchQueue.main.async { self.finish(taskID: taskID, status: status, error: error) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                                totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let taskID = task.taskIdentifier
        let fraction = min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        DispatchQueue.main.async {
            guard let id = self.uploads.first(where: { $0.taskID == taskID })?.id else { return }
            self.fractions[id] = fraction
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.eventsDrained = true
            self.completeBackgroundEventsIfReady()
        }
    }
}
