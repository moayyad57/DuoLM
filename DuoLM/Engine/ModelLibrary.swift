import CryptoKit
import DuoCore
import Foundation
import Observation

struct LocalModel: Identifiable, Equatable, Sendable {
    var id: String          // path of the first file inside Documents/Models
    var title: String
    var url: URL
    var files: [URL]
    var bytes: Int
    var info: GGUFInfo?
}

struct DownloadState: Equatable, Identifiable {
    var remote: RemoteModel
    var received = 0
    var checking = false
    var error: String?
    var id: String { remote.id }
    var fraction: Double { remote.size > 0 ? min(1, Double(received) / Double(remote.size)) : 0 }
}

/// The models on the phone: found in Documents/Models, imported from Files, or downloaded from Hugging Face in the background.
@MainActor @Observable
final class ModelLibrary: NSObject {
    private(set) var models: [LocalModel] = []
    private(set) var downloads: [DownloadState] = []
    private(set) var importing: String?
    var message: String?

    nonisolated static let folder = URL.documentsDirectory.appending(path: "Models", directoryHint: .isDirectory)
    nonisolated private static let sessionID = "duolm.models"
    nonisolated private static let ticketName = ".download.json"

    @ObservationIgnored private var session: URLSession!
    /// Bytes received so far for each running task, by download and file.
    @ObservationIgnored private var partial: [String: [String: Int]] = [:]
    @ObservationIgnored var backgroundEventsDone: (() -> Void)?

    override init() {
        super.init()
        var folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.allowsCellularAccess = false
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        Task { await refresh(); await restoreDownloads() }
    }

    private static var cachedFreeBytes: (value: Int, date: Date) = (0, .distantPast)

    static var freeBytes: Int {
        let now = Date()
        if now.timeIntervalSince(cachedFreeBytes.date) < 10, cachedFreeBytes.value > 0 {
            return cachedFreeBytes.value
        }
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let bytes = Int(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        cachedFreeBytes = (bytes, now)
        return bytes
    }

    // MARK: On the phone

    func refresh() async {
        models = await Task.detached { Self.scan() }.value
    }

    nonisolated private static func scan() -> [LocalModel] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return [] }
        var groups: [String: [URL]] = [:]
        while let url = walker.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "gguf", !url.lastPathComponent.lowercased().hasPrefix("mmproj"),
                  !fm.fileExists(atPath: url.deletingLastPathComponent().appending(path: ticketName).path) else { continue }
            groups[HuggingFace.baseName(url.path), default: []].append(url)
        }
        return groups.values.map { urls in
            let files = urls.sorted { $0.path < $1.path }
            let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            let id = files[0].standardizedFileURL.path.replacingOccurrences(of: folder.standardizedFileURL.path + "/", with: "")
            return LocalModel(id: id, title: HuggingFace.baseName(files[0].lastPathComponent), url: files[0], files: files, bytes: bytes, info: try? GGUFReader.read(files[0]))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func delete(_ model: LocalModel) {
        for file in model.files { try? FileManager.default.removeItem(at: file) }
        let parent = model.url.deletingLastPathComponent()
        if parent.standardizedFileURL != Self.folder.standardizedFileURL, (try? FileManager.default.contentsOfDirectory(atPath: parent.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: parent)
        }
        models.removeAll { $0.id == model.id }
    }

    /// Copies chosen files in. On the same storage iOS makes an instant copy that takes no extra space.
    func importFiles(_ urls: [URL]) async {
        importing = urls.first?.lastPathComponent
        defer { importing = nil }
        let problem: String? = await Task.detached {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    _ = try GGUFReader.read(url)
                    let target = Self.folder.appending(path: url.lastPathComponent)
                    if FileManager.default.fileExists(atPath: target.path) {
                        return L("عندك ملف بنفس الاسم: \(url.lastPathComponent)", "You already have a file with this name: \(url.lastPathComponent)")
                    }
                    try FileManager.default.copyItem(at: url, to: target)
                } catch is GGUFError {
                    return L("\(url.lastPathComponent) ليس ملف GGUF سليمًا. DuoLM يشغّل صيغة GGUF فقط.", "\(url.lastPathComponent) is not a valid GGUF file. DuoLM runs GGUF files only.")
                } catch { return error.localizedDescription }
            }
            return nil
        }.value
        message = problem
        await refresh()
    }

    // MARK: Hugging Face

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        if let token = Keychain.read("hfToken") { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request(url))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 401, 403: throw SimpleError(L("هذا النموذج يحتاج إذنًا. وافق على شروطه في Hugging Face وأضف رمزك في الإعدادات.", "This model needs permission. Accept its terms on Hugging Face and add your token in Settings."))
        case 404: throw SimpleError(L("ما لقيت هذا النموذج في Hugging Face.", "Hugging Face has no such model."))
        case let code: throw SimpleError(L("Hugging Face رد بالرمز \(code).", "Hugging Face answered with code \(code)."))
        }
    }

    func search(_ text: String) async throws -> [HuggingFace.SearchHit] {
        try JSONDecoder().decode([HuggingFace.SearchHit].self, from: await fetch(HuggingFace.searchURL(text)))
    }

    func versions(of repo: String) async throws -> [RemoteModel] {
        try HuggingFace.models(repo: repo, tree: await fetch(HuggingFace.treeURL(repo)))
    }

    func download(_ wanted: RemoteModel) async {
        guard !downloads.contains(where: { $0.id == wanted.id && $0.error == nil }) else { return }
        // Asking again gives the files' current sizes and checksums, which the suggestions do not carry.
        var remote = wanted
        if remote.files.contains(where: { $0.sha256 == nil }) {
            do {
                guard let fresh = try await versions(of: wanted.repo).first(where: { $0.id == wanted.id }) else {
                    message = L("الملف لم يعد موجودًا في المستودع.", "The file is no longer in the repository."); return
                }
                remote = fresh
            } catch { message = error.localizedDescription; return }
        }
        guard Self.freeBytes > remote.size + 2 << 30 else {
            message = L("المساحة لا تكفي. يحتاج \(remote.size.sizeText) مع 2 GB احتياط.", "Not enough space. It needs \(remote.size.sizeText) plus 2 GB to spare."); return
        }
        let folder = Self.home(of: remote)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(remote).write(to: folder.appending(path: Self.ticketName), options: .atomic)
        } catch { message = error.localizedDescription; return }
        downloads.removeAll { $0.id == remote.id }
        downloads.append(DownloadState(remote: remote))
        start(remote)
    }

    nonisolated private static func home(of remote: RemoteModel) -> URL {
        folder.appending(path: remote.repo.replacingOccurrences(of: "/", with: "_") + "_" + remote.title, directoryHint: .isDirectory)
    }

    private func start(_ remote: RemoteModel) {
        let folder = Self.home(of: remote)
        var sizes: [String: Int] = [:]
        for file in remote.files {
            if FileManager.default.fileExists(atPath: folder.appending(path: file.fileName).path) { sizes[file.path] = file.size; continue }
            let resume = folder.appending(path: file.fileName + ".resume")
            let task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: resume) {
                task = session.downloadTask(withResumeData: data)
                try? FileManager.default.removeItem(at: resume)
            } else {
                task = session.downloadTask(with: request(HuggingFace.fileURL(remote.repo, file.path)))
            }
            task.taskDescription = Ticket(remote: remote, path: file.path).text
            task.countOfBytesClientExpectsToReceive = Int64(file.size)
            task.resume()
        }
        partial[remote.id] = sizes
        update(remote.id) { $0.received = sizes.values.reduce(0, +); $0.error = nil }
        if sizes.count == remote.files.count { finishIfComplete(remote) }
    }

    func cancel(_ state: DownloadState) {
        downloads.removeAll { $0.id == state.id }
        partial[state.id] = nil
        let id = state.id
        session.getAllTasks { tasks in
            for t in tasks where Ticket(t.taskDescription)?.remote.id == id { t.cancel() }
        }
        try? FileManager.default.removeItem(at: Self.home(of: state.remote))
    }

    func retry(_ state: DownloadState) { start(state.remote) }

    /// After a restart: picks up what the system kept downloading, and restarts what it did not.
    private func restoreDownloads() async {
        let running = await session.allTasks
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appending(path: Self.ticketName)), let remote = try? JSONDecoder().decode(RemoteModel.self, from: data),
                  !downloads.contains(where: { $0.id == remote.id }) else { continue }
            downloads.append(DownloadState(remote: remote))
            if running.contains(where: { Ticket($0.taskDescription)?.remote.id == remote.id && $0.state != .completed }) {
                partial[remote.id] = partial[remote.id] ?? [:]
            } else { start(remote) }
        }
    }

    private func update(_ id: String, _ change: (inout DownloadState) -> Void) {
        if let i = downloads.firstIndex(where: { $0.id == id }) { change(&downloads[i]) }
    }

    private func finishIfComplete(_ remote: RemoteModel) {
        let folder = Self.home(of: remote)
        guard remote.files.allSatisfy({ FileManager.default.fileExists(atPath: folder.appending(path: $0.fileName).path) }) else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: Self.ticketName))
        downloads.removeAll { $0.id == remote.id }
        partial[remote.id] = nil
        Task { await refresh() }
    }

    fileprivate struct Ticket: Codable {
        var remote: RemoteModel, path: String
        init(remote: RemoteModel, path: String) { self.remote = remote; self.path = path }
        init?(_ text: String?) {
            guard let text, let t = try? JSONDecoder().decode(Ticket.self, from: Data(text.utf8)) else { return nil }
            self = t
        }
        var text: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    }

    nonisolated private static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try handle.read(upToCount: 8 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension ModelLibrary: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let ticket = Ticket(downloadTask.taskDescription) else { return }
        Task { @MainActor in
            self.partial[ticket.remote.id]?[ticket.path] = Int(written)
            let sum = self.partial[ticket.remote.id]?.values.reduce(0, +) ?? 0
            self.update(ticket.remote.id) { $0.received = sum }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let ticket = Ticket(downloadTask.taskDescription), let file = ticket.remote.files.first(where: { $0.path == ticket.path }) else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let folder = Self.home(of: ticket.remote), target = folder.appending(path: file.fileName), holding = folder.appending(path: file.fileName + ".checking")
        var problem: String?
        do {
            guard (200...299).contains(code) else { throw SimpleError(L("رد الخادم بالرمز \(code)", "The server answered with code \(code)")) }
            // The system deletes `location` when this method returns, so the file is moved first and checked after.
            try? FileManager.default.removeItem(at: holding)
            try FileManager.default.moveItem(at: location, to: holding)
        } catch { problem = error.localizedDescription }
        let firstProblem = problem
        Task.detached {
            await MainActor.run { self.update(ticket.remote.id) { $0.checking = firstProblem == nil; $0.error = firstProblem } }
            guard firstProblem == nil else { return }
            var problem: String?
            do {
                if let want = file.sha256, try Self.sha256(holding) != want {
                    try? FileManager.default.removeItem(at: holding)
                    throw SimpleError(L("الملف وصل تالفًا. أعد المحاولة.", "The file arrived damaged. Try again."))
                }
                try FileManager.default.moveItem(at: holding, to: target)
            } catch { problem = error.localizedDescription }
            let result = problem
            await MainActor.run {
                self.update(ticket.remote.id) { $0.checking = false; $0.error = result }
                if result == nil { self.finishIfComplete(ticket.remote) }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let ticket = Ticket(task.taskDescription), (error as? URLError)?.code != .cancelled else { return }
        if let data = (error as? URLError)?.downloadTaskResumeData {
            let name = ticket.path.split(separator: "/").last.map(String.init) ?? ticket.path
            try? data.write(to: Self.home(of: ticket.remote).appending(path: name + ".resume"))
        }
        Task { @MainActor in self.update(ticket.remote.id) { $0.error = error.localizedDescription } }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in self.backgroundEventsDone?(); self.backgroundEventsDone = nil }
    }
}

struct SimpleError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension Int {
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file) }
}
