import Foundation

/// The OpenAI-compatible API, independent of how the bytes travel.
public struct APIHandler: Sendable {
    public enum Reply: Sendable {
        case response(HTTPResponse)
        case stream(AsyncThrowingStream<Data, Error>)
    }

    public var engine: any TextEngine
    public var modelName: String
    public var key: String
    public var contextCharacters: Int
    public var defaults: GenerationOptions

    public init(engine: any TextEngine, modelName: String, key: String, contextCharacters: Int = 24_000, defaults: GenerationOptions = .init()) {
        self.engine = engine; self.modelName = modelName; self.key = key; self.contextCharacters = contextCharacters; self.defaults = defaults
    }

    /// Compares every byte, so the time taken does not reveal how much of a guess was right.
    static func sameKey(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public func handle(_ request: HTTPRequest) async -> Reply {
        if request.path == "/health", request.method == "GET" { return .response(HTTPResponse(200, json: .object(["status": .string("ok")]))) }
        let auth = request.headers["authorization"] ?? ""
        guard !key.isEmpty, auth.lowercased().hasPrefix("bearer "), Self.sameKey(String(auth.dropFirst(7)), key) else {
            return .response(.error(401, "Missing or wrong API key. Send it as: Authorization: Bearer KEY"))
        }
        switch (request.method, request.path) {
        case ("GET", "/v1/models"):
            let model: JSONValue = .object(["id": .string(modelName), "object": .string("model"), "owned_by": .string("duolm")])
            return .response(HTTPResponse(200, json: .object(["object": .string("list"), "data": .array([model])])))
        case ("POST", "/v1/chat/completions"):
            return await chat(request.body)
        case (_, "/v1/models"), (_, "/v1/chat/completions"):
            return .response(.error(405, "Method not allowed"))
        default:
            return .response(.error(404, "Not found. Available: GET /v1/models, POST /v1/chat/completions"))
        }
    }

    static func history(_ list: [JSONValue]) -> [ChatMessage]? {
        var out: [ChatMessage] = []
        for m in list {
            guard let name = m["role"]?.stringValue, let role = Role(rawValue: name == "developer" ? "system" : name) else { return nil }
            let text: String
            if let parts = m["content"]?.arrayValue { text = parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n") }
            else { text = m["content"]?.stringValue ?? "" }
            let calls = (m["tool_calls"]?.arrayValue ?? []).compactMap { call -> ToolCall? in
                guard let f = call["function"], let fn = f["name"]?.stringValue else { return nil }
                return ToolCall(id: call["id"]?.stringValue ?? "", name: fn, arguments: JSONValue.parse(f["arguments"]?.stringValue ?? "{}")?.objectValue ?? [:])
            }
            out.append(ChatMessage(role, text, calls: calls))
        }
        return out
    }

    private func chat(_ body: Data) async -> Reply {
        guard let json = JSONValue.parse(String(decoding: body, as: UTF8.self)), let list = json["messages"]?.arrayValue, !list.isEmpty,
              let history = Self.history(list) else {
            return .response(.error(400, "The body must be JSON with a non-empty \"messages\" list"))
        }
        var options = defaults
        if let t = json["temperature"]?.doubleValue { options.temperature = Float(max(0, min(t, 2))) }
        if let p = json["top_p"]?.doubleValue { options.topP = Float(max(0.01, min(p, 1))) }
        if let n = (json["max_completion_tokens"] ?? json["max_tokens"])?.doubleValue, n >= 1 { options.maxTokens = Int(min(n, 32_768)) }
        let tools = json["tool_choice"]?.stringValue == "none" ? [] : json["tools"]?.arrayValue ?? []
        let prompt = PromptBuilder.messages(system: "", history: history, toolSchemas: tools, budget: contextCharacters)
        let id = "chatcmpl-" + UUID().uuidString.lowercased(), created = Double(Int(Date().timeIntervalSince1970))
        let events = engine.generate(prompt, options: options)

        func envelope(_ kind: String, _ choice: [String: JSONValue], usage: JSONValue? = nil) -> JSONValue {
            var o: [String: JSONValue] = ["id": .string(id), "object": .string(kind), "created": .number(created), "model": .string(modelName),
                                          "choices": .array([.object(choice.merging(["index": .number(0)]) { a, _ in a })])]
            if let usage { o["usage"] = usage }
            return .object(o)
        }
        func callJSON(_ c: ToolCall, _ index: Int) -> JSONValue {
            .object(["index": .number(Double(index)), "id": .string("call_" + c.id), "type": .string("function"),
                     "function": .object(["name": .string(c.name), "arguments": .string(JSONValue.object(c.arguments).text)])])
        }
        func usage(_ s: GenerationStats) -> JSONValue {
            .object(["prompt_tokens": .number(Double(s.promptTokens)), "completion_tokens": .number(Double(s.generatedTokens)),
                     "total_tokens": .number(Double(s.promptTokens + s.generatedTokens))])
        }

        if json["stream"]?.boolValue == true {
            return .stream(AsyncThrowingStream { out in
                let task = Task {
                    func send(_ value: JSONValue) { out.yield(Data("data: \(value.text)\n\n".utf8)) }
                    func delta(_ d: [String: JSONValue], finish: String? = nil, usage u: JSONValue? = nil) {
                        send(envelope("chat.completion.chunk", ["delta": .object(d), "finish_reason": finish.map(JSONValue.string) ?? .null], usage: u))
                    }
                    do {
                        var parser = ReplyParser(), calls = 0, stats = GenerationStats()
                        delta(["role": .string("assistant"), "content": .string("")])
                        func take(_ pieces: [ReplyParser.Piece]) {
                            for p in pieces {
                                switch p {
                                case .text(let t), .brokenCall(let t): delta(["content": .string(t)])
                                case .thinking(let t): delta(["reasoning_content": .string(t)])
                                case .earlierTextWasThinking: break
                                case .call(let c): delta(["tool_calls": .array([callJSON(c, calls)])]); calls += 1
                                }
                            }
                        }
                        for try await e in events {
                            switch e { case .text(let t): take(parser.append(t)); case .done(let s): stats = s }
                        }
                        take(parser.finish())
                        delta([:], finish: calls > 0 ? "tool_calls" : stats.hitLimit ? "length" : "stop", usage: usage(stats))
                        out.yield(Data("data: [DONE]\n\n".utf8))
                        out.finish()
                    } catch {
                        send(.object(["error": .object(["message": .string(String(describing: error))])]))
                        out.finish()
                    }
                }
                out.onTermination = { _ in task.cancel() }
            })
        }

        do {
            var parser = ReplyParser(), text = "", thinking = "", calls: [ToolCall] = [], stats = GenerationStats()
            func take(_ pieces: [ReplyParser.Piece]) {
                for p in pieces {
                    switch p {
                    case .text(let t), .brokenCall(let t): text += t
                    case .thinking(let t): thinking += t
                    case .earlierTextWasThinking: thinking += text; text = ""
                    case .call(let c): calls.append(c)
                    }
                }
            }
            for try await e in events {
                switch e { case .text(let t): take(parser.append(t)); case .done(let s): stats = s }
            }
            take(parser.finish())
            var message: [String: JSONValue] = ["role": .string("assistant"), "content": .string(text.trimmingCharacters(in: .whitespacesAndNewlines))]
            if !thinking.isEmpty { message["reasoning_content"] = .string(thinking.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if !calls.isEmpty { message["tool_calls"] = .array(calls.enumerated().map { callJSON($1, $0) }) }
            let finish = !calls.isEmpty ? "tool_calls" : stats.hitLimit ? "length" : "stop"
            return .response(HTTPResponse(200, json: envelope("chat.completion", ["message": .object(message), "finish_reason": .string(finish)], usage: usage(stats))))
        } catch {
            return .response(.error(503, String(describing: error)))
        }
    }
}
