import Foundation
import Testing
@testable import DuoCore

/// Replies from a script, and remembers the prompts it was given.
final class ScriptedEngine: TextEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private var seen: [[PromptMessage]] = []
    init(_ replies: [String]) { self.replies = replies }
    var prompts: [[PromptMessage]] { lock.withLock { seen } }
    func generate(_ messages: [PromptMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        let reply: String = lock.withLock { seen.append(messages); return replies.isEmpty ? "done" : replies.removeFirst() }
        return AsyncThrowingStream { c in
            for ch in reply { c.yield(.text(String(ch))) }
            var s = GenerationStats(); s.promptTokens = 10; s.generatedTokens = 5
            c.yield(.done(s)); c.finish()
        }
    }
}

func pieces(_ text: String, chunk: Int) -> [ReplyParser.Piece] {
    var p = ReplyParser(), out: [ReplyParser.Piece] = [], rest = Substring(text)
    while !rest.isEmpty { out += p.append(String(rest.prefix(chunk))); rest = rest.dropFirst(chunk) }
    out += p.finish()
    return out.reduce(into: []) { acc, x in // join neighbours so the chunk size does not matter
        switch (acc.last, x) {
        case (.text(let a), .text(let b)): acc[acc.count - 1] = .text(a + b)
        case (.thinking(let a), .thinking(let b)): acc[acc.count - 1] = .thinking(a + b)
        default: acc.append(x)
        }
    }
}

@Suite struct ParserTests {
    @Test(arguments: [1, 3, 7, 500]) func splitsReply(chunk: Int) {
        let out = pieces("<think>خطة</think>مرحبا <b>x</b> <tool_call>\n{\"name\":\"linux\",\"arguments\":{\"command\":\"ls -la\"}}\n</tool_call> تم", chunk: chunk)
        #expect(out.count == 4)
        #expect(out[0] == .thinking("خطة")); #expect(out[1] == .text("مرحبا <b>x</b> ")); #expect(out[3] == .text(" تم"))
        guard case .call(let c) = out[2] else { Issue.record("no call"); return }
        #expect(c.name == "linux"); #expect(c.string("command") == "ls -la")
    }
    @Test func xmlCall() {
        let c = ReplyParser.parseCall("<function=write_file>\n<parameter=path>\na.txt\n</parameter>\n<parameter=text>\nline 1\nline 2\n</parameter>\n</function>")
        #expect(c?.name == "write_file"); #expect(c?.string("path") == "a.txt"); #expect(c?.string("text") == "line 1\nline 2")
    }
    @Test func brokenJSONCodeRescue() {
        let raw = "{\"name\": \"create_web_app\", \"arguments\": {\"name\": \"tic-tac-toe\", \"html\": \"<!doctype html><html><body><button onclick=\"play(0)\">X</button>\n</body></html>\"}}"
        let c = ReplyParser.parseCall(raw)
        #expect(c?.name == "create_web_app")
        #expect(c?.string("name") == "tic-tac-toe")
        #expect(c?.string("html")?.contains("play(0)") == true)
    }
    @Test func orphanThinkAndUnclosedCall() {
        #expect(pieces("plan</think>answer", chunk: 2) == [.text("plan"), .earlierTextWasThinking, .text("answer")])
        guard case .call(let c)? = pieces("<tool_call>{\"name\":\"battery\"}", chunk: 4).last else { Issue.record("no call"); return }
        #expect(c.name == "battery")
        #expect(pieces("<tool_call>oops</tool_call>", chunk: 5) == [.brokenCall("oops")])
    }
    @Test func utf8AcrossTokens() {
        var a = UTF8Assembler(), s = ""
        for b in Array("السلام 👋🏽 ok".utf8) { s += a.append([b]); #expect(!s.contains("\u{FFFD}")) }
        #expect(s + a.finish() == "السلام 👋🏽 ok")
    }
}

@Suite struct AgentTests {
    let tool = ToolSpec("linux", "run", [.init("command", "string", "c")], risk: .sandbox)

    @Test func callsToolThenAnswers() async throws {
        let engine = ScriptedEngine(["<tool_call>{\"name\":\"linux\",\"arguments\":{\"command\":\"uname\"}}</tool_call>", "It is Linux."])
        let loop = AgentLoop(engine: engine, system: "S", tools: [tool]) { call, _ in ToolResult("Linux for \(call.string("command")!)") }
        var final: [ChatMessage] = []
        for try await e in loop.run([ChatMessage(.user, "what os?")]) { if case .finished(let m) = e { final = m } }
        #expect(final.map(\.role) == [.assistant, .tool, .assistant]); #expect(final.last?.text == "It is Linux.")
        let second = engine.prompts[1]
        #expect(second.map(\.role) == [.system, .user, .assistant, .user])
        #expect(second.last!.text.contains("<tool_response>\nLinux for uname")); #expect(second[0].text.contains("\"name\":\"linux\""))
    }
    @Test func stopsRepeatsUnknownAndMissing() async throws {
        let same = "<tool_call>{\"name\":\"linux\",\"arguments\":{\"command\":\"x\"}}</tool_call>"
        let counter = Counter()
        let engine = ScriptedEngine([same, same, same, "<tool_call>{\"name\":\"nope\"}</tool_call>", "<tool_call>{\"name\":\"linux\"}</tool_call>", "end"])
        let loop = AgentLoop(engine: engine, system: "", tools: [tool]) { _, _ in await counter.add(); return ToolResult("r") }
        var results: [ToolResult] = []
        for try await e in loop.run([ChatMessage(.user, "q")]) { if case .result(_, let r) = e { results.append(r) } }
        #expect(await counter.n == 2); #expect(results.map(\.failed) == [false, false, true, true, true])
        #expect(results[4].text.contains("missing argument: command"))
    }
    @Test func maxStepsEndsWithoutTools() async throws {
        let engine = ScriptedEngine((0..<9).map { "<tool_call>{\"name\":\"linux\",\"arguments\":{\"command\":\"\($0)\"}}</tool_call>" })
        let loop = AgentLoop(engine: engine, system: "", tools: [tool], maxSteps: 3) { _, _ in ToolResult("r") }
        for try await _ in loop.run([ChatMessage(.user, "q")]) {}
        #expect(engine.prompts.count == 3); #expect(!engine.prompts[2].contains { $0.role == .system })
    }
    @Test func budgetKeepsLatestQuestion() {
        let history = (0..<20).flatMap { [ChatMessage(.user, "q\($0) " + String(repeating: "x", count: 100)), ChatMessage(.assistant, "a\($0)")] } + [ChatMessage(.user, String(repeating: "last", count: 200))]
        let out = PromptBuilder.messages(system: "S", history: history, budget: 1200)
        #expect(out.first?.role == .system); #expect(out[1].role == .user); #expect(out.last!.text.hasPrefix("last")); #expect(out.count < 10)
        for (a, b) in zip(out, out.dropFirst()) { #expect(a.role != b.role) }
    }
}
actor Counter { var n = 0; func add() { n += 1 } }

@Suite struct APITests {
    func post(_ body: String, key: String = "k") -> HTTPRequest { .init(method: "POST", path: "/v1/chat/completions", headers: ["authorization": "Bearer \(key)"], body: Data(body.utf8)) }

    @Test func parsesRequestInPieces() {
        var p = HTTPRequestParser()
        #expect(p.append(Data("POST /v1/x?y=1 HTTP/1.1\r\nContent-Le".utf8)) == .needMore)
        #expect(p.append(Data("ngth: 5\r\nAuthorization: Bearer k\r\n\r\nhel".utf8)) == .needMore)
        guard case .complete(let r) = p.append(Data("lo".utf8)) else { Issue.record("incomplete"); return }
        #expect(r.path == "/v1/x"); #expect(r.body == Data("hello".utf8)); #expect(r.headers["authorization"] == "Bearer k")
        var bad = HTTPRequestParser(); #expect(bad.append(Data("GET / HTTP/1.1\r\nContent-Length: -4\r\n\r\n".utf8)) == .invalid(400))
        var big = HTTPRequestParser(maxBody: 10); #expect(big.append(Data("POST / HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) == .invalid(413))
    }
    @Test func refusesWithoutKey() async {
        let h = APIHandler(engine: ScriptedEngine([]), modelName: "m", key: "k")
        for r in [post("{}", key: "wrong"), post("{}", key: ""), HTTPRequest(method: "GET", path: "/v1/models")] {
            guard case .response(let x) = await h.handle(r) else { Issue.record("stream"); return }
            #expect(x.status == 401)
        }
    }
    @Test func completesAndReturnsToolCalls() async {
        let h = APIHandler(engine: ScriptedEngine(["hello", "<tool_call>{\"name\":\"f\",\"arguments\":{\"a\":1}}</tool_call>"]), modelName: "m", key: "k")
        let body = #"{"messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}],"tools":[{"type":"function","function":{"name":"f"}}]}"#
        guard case .response(let a) = await h.handle(post(body)), case .response(let b) = await h.handle(post(body)) else { Issue.record("stream"); return }
        let x = JSONValue.parse(String(decoding: a.body, as: UTF8.self))!, y = JSONValue.parse(String(decoding: b.body, as: UTF8.self))!
        #expect(x["choices"]?.arrayValue?[0]["message"]?["content"]?.stringValue == "hello"); #expect(x["usage"]?["total_tokens"]?.doubleValue == 15)
        let call = y["choices"]?.arrayValue?[0]["message"]?["tool_calls"]?.arrayValue?[0]
        #expect(call?["function"]?["arguments"]?.stringValue == #"{"a":1}"#); #expect(y["choices"]?.arrayValue?[0]["finish_reason"]?.stringValue == "tool_calls")
    }
    @Test func streams() async throws {
        let h = APIHandler(engine: ScriptedEngine(["hey"]), modelName: "m", key: "k")
        guard case .stream(let s) = await h.handle(post(#"{"stream":true,"messages":[{"role":"user","content":"hi"}]}"#)) else { Issue.record("no stream"); return }
        var all = ""; for try await d in s { all += String(decoding: d, as: UTF8.self) }
        #expect(all.hasSuffix("data: [DONE]\n\n"))
        let text = all.components(separatedBy: "\n\n").compactMap { JSONValue.parse(String($0.dropFirst(6)))?["choices"]?.arrayValue?[0]["delta"]?["content"]?.stringValue }.joined()
        #expect(text == "hey")
    }
}

@Suite struct ModelTests {
    static func gguf(_ kv: [(String, UInt32, Data)]) -> Data {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func str(_ s: String) -> Data { le(UInt64(s.utf8.count)) + Data(s.utf8) }
        return Data("GGUF".utf8) + le(UInt32(3)) + le(UInt64(7)) + le(UInt64(kv.count)) + kv.reduce(Data()) { $0 + str($1.0) + le($1.1) + $1.2 }
    }
    static func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    static func s(_ t: String) -> Data { withUnsafeBytes(of: UInt64(t.utf8.count).littleEndian) { Data($0) } + Data(t.utf8) }

    @Test func readsHeader() throws {
        let tokens = Self.u32(8) + withUnsafeBytes(of: UInt64(2).littleEndian) { Data($0) } + Self.s("a") + Self.s("bb")
        let data = Self.gguf([("general.architecture", 8, Self.s("qwen")), ("tokenizer.ggml.tokens", 9, tokens), ("qwen.block_count", 4, Self.u32(32)),
                              ("qwen.embedding_length", 4, Self.u32(2560)), ("qwen.attention.head_count", 4, Self.u32(20)), ("qwen.attention.head_count_kv", 4, Self.u32(5)),
                              ("qwen.context_length", 4, Self.u32(262144)), ("tokenizer.chat_template", 8, Self.s("x"))])
        let i = try GGUFReader.read(data)
        #expect(i.architecture == "qwen"); #expect(i.layers == 32); #expect(i.hasChatTemplate); #expect(i.cacheBytesPerToken == 32 * 5 * 128 * 4)
        #expect(throws: GGUFError.damaged) { try GGUFReader.read(data.prefix(80)) }
        #expect(throws: GGUFError.notGGUF) { try GGUFReader.read(Data(repeating: 1, count: 40)) }
    }
    @Test func plans() {
        var i = GGUFInfo(); i.layers = 32; i.heads = 20; i.kvHeads = 5; i.embedding = 2560; i.contextLength = 262144
        let gb = 1 << 30
        #expect(LoadPlan.make(fileBytes: 3 * gb, info: i, availableBytes: 8 * gb, wantedContext: 16384) == .init(verdict: .fits, contextTokens: 16384, expertCacheBytes: 0))
        #expect(LoadPlan.make(fileBytes: 6 * gb, info: i, availableBytes: Int(7.4 * Double(gb)), wantedContext: 32768).verdict == .tight)
        #expect(LoadPlan.make(fileBytes: 22 * gb, info: i, availableBytes: 8 * gb, wantedContext: 8192).verdict == .tooBig)
        i.experts = 256
        let p = LoadPlan.make(fileBytes: 22 * gb, info: i, availableBytes: 8 * gb, wantedContext: 8192)
        #expect(p.verdict == .streamsExperts); #expect(p.expertCacheBytes > gb)
    }
    @Test func huggingFace() throws {
        #expect(HuggingFace.parse("unsloth/Qwen3.5-9B-GGUF") == .init(repo: "unsloth/Qwen3.5-9B-GGUF", file: nil))
        #expect(HuggingFace.parse(" https://huggingface.co/a/b/resolve/main/x/y.gguf?download=true ") == .init(repo: "a/b", file: "x/y.gguf"))
        #expect(HuggingFace.parse("a/b:Q4_K_M")?.file == "Q4_K_M"); #expect(HuggingFace.parse("https://evil.com/a/b") == nil); #expect(HuggingFace.parse("a") == nil); #expect(HuggingFace.parse("../b") == nil)
        let tree = #"[{"type":"file","path":"Q/m-Q-00002-of-00002.gguf","size":135,"lfs":{"oid":"bb","size":20}},{"type":"file","path":"Q/m-Q-00001-of-00002.gguf","size":135,"lfs":{"oid":"aa","size":10}},{"type":"file","path":"m-Q4.gguf","size":5},{"type":"file","path":"mmproj-F16.gguf","size":5},{"type":"file","path":"z-00001-of-00003.gguf","size":5},{"type":"file","path":"README.md","size":1}]"#
        let m = try HuggingFace.models(repo: "a/b", tree: Data(tree.utf8))
        #expect(m.map(\.title) == ["m-Q4", "m-Q"]); #expect(m[1].size == 30); #expect(m[1].files[0].sha256 == "aa")
        #expect(HuggingFace.fileURL("a/b", "Q/x y.gguf").absoluteString == "https://huggingface.co/a/b/resolve/main/Q/x%20y.gguf?download=true")
    }
    @Test func wispAndWeb() {
        let frames: [WispFrame] = [.connect(stream: 70000, host: "1.2.3.4", port: 443, udp: false), .data(stream: 1, Data([1, 2])), .continue(stream: 0, room: 128), .close(stream: 9, reason: 2)]
        for f in frames { #expect(WispFrame(f.encoded) == f) }
        #expect(WispFrame(Data([1, 0])) == nil)
        #expect(WebText.plain("<head><title>t</title></head><p>Hi &amp; bye</p><script>x()</script><div>2</div>") == "Hi & bye\n2")
        for u in ["http://127.0.0.1/", "http://192.168.1.1", "http://2130706433/", "http://phone.local", "file:///etc", "http://[::1]/", "http://100.64.0.1"] { #expect(!WebText.isPublic(URL(string: u)!), "\(u)") }
        #expect(WebText.isPublic(URL(string: "https://example.com/a")!))
    }
}
