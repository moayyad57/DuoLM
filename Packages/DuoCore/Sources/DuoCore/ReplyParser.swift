import Foundation

/// Splits a streamed reply into visible text, thinking and tool calls.
///
/// Understands the two tool call forms open models write inside `<tool_call>` tags:
/// JSON (`{"name": ..., "arguments": {...}}`) and the XML form (`<function=name><parameter=key>value</parameter>`).
public struct ReplyParser: Sendable {
    public enum Piece: Equatable, Sendable {
        case text(String)
        case thinking(String)
        /// The model closed a thought it never opened: everything visible so far was thinking.
        case earlierTextWasThinking
        case call(ToolCall)
        case brokenCall(String)
    }

    private enum Mode { case text, thinking, call }
    private var mode = Mode.text
    private var buffer = ""
    private var sawThinkTag = false
    private static let textTags = ["<think>", "</think>", "<tool_call>"]

    public init() {}

    public mutating func append(_ chunk: String) -> [Piece] {
        buffer += chunk
        var out: [Piece] = []
        while step(&out, final: false) {}
        return out
    }

    public mutating func finish() -> [Piece] {
        var out: [Piece] = []
        while step(&out, final: true) {}
        return out
    }

    private mutating func step(_ out: inout [Piece], final: Bool) -> Bool {
        guard !buffer.isEmpty else { return false }
        switch mode {
        case .text:
            let hits = Self.textTags.compactMap { tag in buffer.range(of: tag).map { (tag, $0) } }
            guard let (tag, range) = hits.min(by: { $0.1.lowerBound < $1.1.lowerBound }) else {
                return flush(&out, holding: Self.textTags, final: final) { .text($0) }
            }
            let before = String(buffer[..<range.lowerBound])
            if !before.isEmpty { out.append(.text(before)) }
            buffer = String(buffer[range.upperBound...])
            switch tag {
            case "<think>": mode = .thinking; sawThinkTag = true
            case "</think>": if !sawThinkTag { out.append(.earlierTextWasThinking); sawThinkTag = true }
            default: mode = .call
            }
            return true
        case .thinking:
            guard let range = buffer.range(of: "</think>") else {
                return flush(&out, holding: ["</think>"], final: final) { .thinking($0) }
            }
            let before = String(buffer[..<range.lowerBound])
            if !before.isEmpty { out.append(.thinking(before)) }
            buffer = String(buffer[range.upperBound...])
            mode = .text
            return true
        case .call:
            if let range = buffer.range(of: "</tool_call>") {
                out.append(Self.piece(String(buffer[..<range.lowerBound])))
                buffer = String(buffer[range.upperBound...])
                mode = .text
                return true
            }
            guard final else { return false }
            out.append(Self.piece(buffer)) // some models stop right after the call without closing it
            buffer = ""; mode = .text
            return false
        }
    }

    /// Emits the buffer except a tail that could still become one of `tags`.
    private mutating func flush(_ out: inout [Piece], holding tags: [String], final: Bool, _ make: (String) -> Piece) -> Bool {
        var keep = 0
        if !final {
            for tag in tags {
                for n in stride(from: min(tag.count - 1, buffer.count), to: keep, by: -1) where buffer.hasSuffix(tag.prefix(n)) {
                    keep = n
                    break
                }
            }
        }
        let cut = buffer.index(buffer.endIndex, offsetBy: -keep)
        if cut > buffer.startIndex { out.append(make(String(buffer[..<cut]))) }
        buffer = String(buffer[cut...])
        return false
    }

    private static func piece(_ body: String) -> Piece {
        parseCall(body).map(Piece.call) ?? .brokenCall(body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func parseCall(_ body: String) -> ToolCall? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let json = JSONValue.parse(text), let name = json["name"]?.stringValue {
            var arguments = (json["arguments"] ?? json["parameters"] ?? json["args"]) ?? .object([:])
            if case .string(let inner) = arguments { arguments = JSONValue.parse(inner) ?? .object([:]) }
            return ToolCall(name: name, arguments: arguments.objectValue ?? [:])
        }
        // XML form: <function=name><parameter=key>value</parameter></function> (immune to quote/newline escaping bugs).
        if let open = text.range(of: "<function="), let close = text[open.upperBound...].firstIndex(of: ">") {
            let name = text[open.upperBound..<close].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            guard !name.isEmpty else { return nil }
            var arguments: [String: JSONValue] = [:]
            var rest = text[text.index(after: close)...]
            if let fnClose = rest.range(of: "</function>", options: .backwards) {
                rest = rest[..<fnClose.lowerBound]
            }
            while let p = rest.range(of: "<parameter="), let end = rest[p.upperBound...].firstIndex(of: ">") {
                let key = rest[p.upperBound..<end].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
                let valueStart = rest.index(after: end)
                let stop = rest[valueStart...].range(of: "</parameter>")
                var value = String(rest[valueStart..<(stop?.lowerBound ?? rest.endIndex)])
                if value.hasPrefix("\n") { value.removeFirst() }
                if value.hasSuffix("\n") { value.removeLast() }
                arguments[key] = .string(value)
                guard let stop else { break }
                rest = rest[stop.upperBound...]
            }
            return ToolCall(name: name, arguments: arguments)
        }
        // Resilient rescue for broken JSON where a small model left raw quotes/newlines inside HTML/code arguments.
        return rescueBrokenJSONCall(text)
    }

    private static func rescueBrokenJSONCall(_ text: String) -> ToolCall? {
        guard text.hasPrefix("{") else { return nil }
        guard let nameRegex = try? NSRegularExpression(pattern: #""name"\s*:\s*"([A-Za-z0-9_]+)""#),
              let nameMatch = nameRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nameRange = Range(nameMatch.range(at: 1), in: text) else { return nil }
        let toolName = String(text[nameRange])
        guard let argsStartRange = text.range(of: #""(?:arguments|parameters|args)"\s*:\s*\{"#, options: .regularExpression) else {
            return nil
        }
        let body = String(text[argsStartRange.upperBound...])
        let knownKeys = ["name", "html", "css", "js", "path", "text", "command", "sql", "url", "title", "seconds", "input", "start", "due", "minutes", "notes", "days", "on", "percent"]
        let keyPattern = #"(?:^|,)\s*"("# + knownKeys.joined(separator: "|") + #")"\s*:\s*"?"#
        guard let keyRegex = try? NSRegularExpression(pattern: keyPattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let matches = keyRegex.matches(in: body, range: NSRange(body.startIndex..., in: body))
        guard !matches.isEmpty else { return nil }
        var args: [String: JSONValue] = [:]
        for (idx, m) in matches.enumerated() {
            guard let kRange = Range(m.range(at: 1), in: body),
                  let fullRange = Range(m.range, in: body) else { continue }
            let key = String(body[kRange])
            let valStart = fullRange.upperBound
            let valEnd: String.Index
            if idx + 1 < matches.count, let nextRange = Range(matches[idx + 1].range, in: body) {
                valEnd = nextRange.lowerBound
            } else {
                valEnd = body.endIndex
            }
            var rawVal = String(body[valStart..<valEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if idx == matches.count - 1 {
                while rawVal.hasSuffix("}") {
                    rawVal.removeLast()
                    rawVal = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if rawVal.hasSuffix(",") { rawVal.removeLast(); rawVal = rawVal.trimmingCharacters(in: .whitespacesAndNewlines) }
            if rawVal.hasSuffix("\"") { rawVal.removeLast() }
            rawVal = rawVal
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            if !rawVal.isEmpty { args[key] = .string(rawVal) }
        }
        guard !args.isEmpty else { return nil }
        return ToolCall(name: toolName, arguments: args)
    }
}
