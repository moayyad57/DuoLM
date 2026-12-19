import DuoCore
import Foundation
import Observation

struct Chat: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var messages: [ChatMessage] = []
    var updated = Date()
}

/// Conversations, one JSON file each, in the app's private storage.
@MainActor @Observable
final class ChatStore {
    private(set) var chats: [Chat] = []
    private let folder: URL

    init() {
        folder = URL.applicationSupportDirectory.appending(path: "Chats", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        chats = files.compactMap { try? JSONDecoder().decode(Chat.self, from: Data(contentsOf: $0)) }.sorted { $0.updated > $1.updated }
    }

    func save(_ chat: Chat) {
        guard !chat.messages.isEmpty else { return }
        var chat = chat
        chat.updated = Date()
        if chat.title.isEmpty, let first = chat.messages.first(where: { $0.role == .user }) {
            chat.title = String(first.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        }
        chats.removeAll { $0.id == chat.id }
        chats.insert(chat, at: 0)
        try? JSONEncoder().encode(chat).write(to: file(chat.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete(_ chat: Chat) {
        chats.removeAll { $0.id == chat.id }
        try? FileManager.default.removeItem(at: file(chat.id))
    }

    private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".json") }
}
