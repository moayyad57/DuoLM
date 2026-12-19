import Foundation

public enum Role: String, Codable, Sendable { case system, user, assistant, tool }

public struct ToolCall: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var arguments: [String: JSONValue]
    public init(id: String = String(UUID().uuidString.prefix(8)).lowercased(), name: String, arguments: [String: JSONValue]) {
        self.id = id; self.name = name; self.arguments = arguments
    }
    public func string(_ key: String) -> String? { arguments[key]?.stringValue }
}

/// One entry of a conversation. A tool result is its own entry with the role `tool`.
public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var role: Role
    public var text: String
    public var thinking: String
    public var calls: [ToolCall]
    public var toolName: String?
    public var toolFailed: Bool
    public var attachmentName: String?
    public var attachmentText: String?
    public var date: Date

    public init(_ role: Role, _ text: String, thinking: String = "", calls: [ToolCall] = [], toolName: String? = nil,
                toolFailed: Bool = false, attachmentName: String? = nil, attachmentText: String? = nil) {
        id = UUID(); date = Date()
        self.role = role; self.text = text; self.thinking = thinking; self.calls = calls
        self.toolName = toolName; self.toolFailed = toolFailed
        self.attachmentName = attachmentName; self.attachmentText = attachmentText
    }
}

/// What an engine receives: plain text per role, already alternating.
public struct PromptMessage: Equatable, Sendable {
    public var role: Role
    public var text: String
    public init(_ role: Role, _ text: String) { self.role = role; self.text = text }
}

public struct GenerationOptions: Equatable, Sendable {
    public var maxTokens: Int
    public var temperature: Float
    public var topP: Float
    public var thinking: Bool
    public init(maxTokens: Int = 2048, temperature: Float = 0.7, topP: Float = 0.95, thinking: Bool = false) {
        self.maxTokens = maxTokens; self.temperature = temperature; self.topP = topP; self.thinking = thinking
    }
}

public struct GenerationStats: Equatable, Sendable {
    public var promptTokens = 0, reusedTokens = 0, generatedTokens = 0
    public var promptSeconds = 0.0, generateSeconds = 0.0
    public var hitLimit = false
    public init() {}
    public var readSpeed: Double { promptSeconds > 0 ? Double(promptTokens - reusedTokens) / promptSeconds : 0 }
    public var writeSpeed: Double { generateSeconds > 0 ? Double(generatedTokens) / generateSeconds : 0 }
}

public enum GenerationEvent: Equatable, Sendable { case text(String), done(GenerationStats) }

/// Anything that can continue a conversation. Cancelling the consuming task stops the generation.
public protocol TextEngine: Sendable {
    func generate(_ messages: [PromptMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error>
}

/// Collects bytes until they form whole characters, because a token can end in the middle of one (very common in Arabic).
public struct UTF8Assembler: Sendable {
    private var pending: [UInt8] = []
    public init() {}

    public mutating func append(_ bytes: some Sequence<UInt8>) -> String {
        pending.append(contentsOf: bytes)
        var end = pending.count
        // Look back at most three bytes for a character that has started but not finished.
        for back in 1...3 where back <= pending.count {
            let b = pending[pending.count - back]
            if b & 0b1100_0000 == 0b1000_0000 { continue }
            let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            if need > back { end = pending.count - back }
            break
        }
        let out = String(decoding: pending[..<end], as: UTF8.self)
        pending.removeFirst(end)
        return out
    }

    public mutating func finish() -> String {
        defer { pending = [] }
        return String(decoding: pending, as: UTF8.self)
    }
}
