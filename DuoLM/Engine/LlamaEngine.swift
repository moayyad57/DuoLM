import DuoCore
import Foundation
import LlamaSwift

enum EngineError: LocalizedError, Equatable {
    case noModel, cannotLoad(String), cannotCreateContext, promptTooLong(Int, Int), decodeFailed(Int)

    var errorDescription: String? {
        switch self {
        case .noModel: L("ما فيه نموذج محمّل. اختر نموذجًا من صفحة النماذج.", "No model is loaded. Choose one on the Models page.")
        case .cannotLoad(let name): L("تعذّر تحميل \(name). قد يكون الملف ناقصًا، أو من نوع لا يدعمه محرك llama.cpp المضمّن.",
                                      "Could not load \(name). The file may be incomplete, or of a kind the built-in llama.cpp does not support.")
        case .cannotCreateContext: L("الذاكرة لا تكفي لهذا النموذج بهذا السياق. قلّل السياق أو اختر نسخة أصغر.",
                                     "Not enough memory for this model with this context. Lower the context or pick a smaller version.")
        case .promptTooLong(let have, let max): L("النص أطول من سياق النموذج (\(have) من \(max)). ابدأ محادثة جديدة أو ارفع السياق.",
                                                  "The text is longer than the model's context (\(have) of \(max)). Start a new chat or raise the context.")
        case .decodeFailed(let code): L("توقف النموذج عن الكتابة (رمز \(code)).", "The model stopped with an error (code \(code)).")
        }
    }
}

/// Runs a GGUF model with llama.cpp: on the GPU while the app is open, and on the CPU when iOS has moved it to the background,
/// because iPhone does not let a background app use the GPU. The switch can happen in the middle of a reply.
final class LlamaEngine: TextEngine, @unchecked Sendable {
    struct Configuration: Equatable, Sendable {
        var path: String
        var name: String
        var contextTokens: Int
        var expertCacheBytes = 0
    }

    private let queue = DispatchQueue(label: "duolm.llama", qos: .userInitiated)
    private static let backend: Void = { llama_log_set({ _, _, _ in }, nil); llama_backend_init() }()

    // Only touched on `queue`.
    private var config: Configuration?
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var onCPU = false
    private var cached: [llama_token] = []

    // Guarded by `stateLock`. `gpuLock` is held while the GPU may be working.
    private let stateLock = NSLock()
    private let gpuLock = NSLock()
    private var foreground = true
    private var runInBackground = false

    deinit { release() }

    // MARK: App state

    /// Call when the app enters or leaves the background. Returns only when no GPU work is in flight.
    func setForeground(_ value: Bool, keepRunning: Bool) {
        gpuLock.withLock { stateLock.withLock { foreground = value; runInBackground = keepRunning } }
    }

    private enum Target { case gpu, cpu, wait }
    private var target: Target { stateLock.withLock { foreground ? .gpu : runInBackground ? .cpu : .wait } }

    // MARK: Loading

    func load(_ configuration: Configuration) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                c.resume(with: Result {
                    self.release()
                    self.config = configuration
                    do { try self.open(cpu: self.target != .gpu) } catch { self.config = nil; throw error }
                })
            }
        }
    }

    func unload() async {
        await withCheckedContinuation { c in queue.async { self.release(); self.config = nil; c.resume() } }
    }

    private func release() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        context = nil; model = nil; cached = []
    }

    private func open(cpu: Bool) throws {
        _ = Self.backend
        guard let config else { throw EngineError.noModel }
        release()
        var mp = llama_model_default_params()
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        mp.n_gpu_layers = cpu ? 0 : 999
        let devices = UnsafeMutablePointer<ggml_backend_dev_t?>.allocate(capacity: 1)
        devices.initialize(to: nil)
        let experts = strdup("\\.ffn_(up|down|gate|gate_up)_(ch|)exps")
        let overrides = UnsafeMutablePointer<llama_model_tensor_buft_override>.allocate(capacity: 2)
        overrides[0] = llama_model_tensor_buft_override(pattern: experts, buft: ggml_backend_cpu_buffer_type())
        overrides[1] = llama_model_tensor_buft_override(pattern: nil, buft: nil)
        defer { devices.deallocate(); overrides.deallocate(); free(experts) }
        if cpu { mp.devices = devices }
        let streams = config.expertCacheBytes > 0 && !cpu
        if streams { mp.tensor_buft_overrides = UnsafePointer(overrides) }

        func make() throws {
            guard let m = llama_model_load_from_file(config.path, mp) else { throw EngineError.cannotLoad(config.name) }
            var cp = llama_context_default_params()
            cp.n_ctx = UInt32(config.contextTokens)
            cp.n_batch = 512
            cp.n_ubatch = 512
            cp.n_seq_max = 1
            let threads = Int32(max(2, min(ProcessInfo.processInfo.activeProcessorCount - 2, 6)))
            cp.n_threads = threads
            cp.n_threads_batch = threads
            if cpu { cp.offload_kqv = false; cp.op_offload = false }
            if streams { cp.moe_cache_size = config.expertCacheBytes }
            guard let c = llama_init_from_model(m, cp) else { llama_model_free(m); throw EngineError.cannotCreateContext }
            model = m; context = c; onCPU = cpu
        }
        if cpu { try make() } else {
            try gpuLock.withLock {
                // The app may have gone to the background while this was waiting.
                guard target == .gpu else { return }
                try make()
            }
            if model == nil { try open(cpu: true) }
        }
    }

    // MARK: Generating

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    func generate(_ messages: [PromptMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let stop = Flag()
            continuation.onTermination = { _ in stop.set() }
            queue.async {
                do {
                    try self.run(messages, options, stop) { continuation.yield($0) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
        }
    }

    /// Feeds tokens, moving the model between GPU and CPU first if the app's state asks for it. Returns false when stopped.
    private func feed(_ tokens: [llama_token], from start: Int, _ stop: Flag) throws -> Bool {
        var position = start
        while position < tokens.count {
            if stop.isSet { return false }
            let want = target
            if want == .wait { Thread.sleep(forTimeInterval: 0.1); continue }
            if context == nil || onCPU != (want == .cpu) {
                try open(cpu: want == .cpu)
                position = 0 // a fresh context has seen nothing
                continue
            }
            let end = min(position + 512, tokens.count)
            var part = Array(tokens[position..<end])
            func decode() -> Int32 { part.withUnsafeMutableBufferPointer { llama_decode(context, llama_batch_get_one($0.baseAddress, Int32($0.count))) } }
            var code: Int32 = 0
            if onCPU { code = decode() } else {
                gpuLock.lock()
                if target == .gpu {
                    code = decode()
                    llama_synchronize(context)
                    gpuLock.unlock()
                } else { gpuLock.unlock(); continue }
            }
            guard code == 0 else { cached = []; llama_memory_clear(llama_get_memory(context), true); throw EngineError.decodeFailed(Int(code)) }
            position = end
            cached = Array(tokens[..<end])
            if ProcessInfo.processInfo.thermalState == .critical { Thread.sleep(forTimeInterval: 0.15) } // let a very hot phone breathe
        }
        return true
    }

    private func run(_ messages: [PromptMessage], _ options: GenerationOptions, _ stop: Flag, _ emit: (GenerationEvent) -> Void) throws {
        guard config != nil else { throw EngineError.noModel }
        while target == .wait { if stop.isSet { return }; Thread.sleep(forTimeInterval: 0.1) }
        if context == nil || onCPU != (target == .cpu) { try open(cpu: target == .cpu) }

        let (prompt, opensThought) = render(messages, thinking: options.thinking)
        var tokens = tokenize(prompt)
        let limit = Int(llama_n_ctx(context))
        guard tokens.count < limit - 16 else { throw EngineError.promptTooLong(tokens.count, limit) }

        var stats = GenerationStats()
        stats.promptTokens = tokens.count
        // Keep what this conversation shares with the last one. At least one token must be fed to get a prediction.
        var shared = 0
        while shared < min(cached.count, tokens.count - 1), cached[shared] == tokens[shared] { shared += 1 }
        if shared < cached.count, !llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(shared), -1) {
            llama_memory_clear(llama_get_memory(context), true) // models with a running state cannot step back
            shared = 0
        }
        cached = Array(tokens[..<shared])
        stats.reusedTokens = shared
        let clock = ContinuousClock(), began = clock.now
        guard try feed(tokens, from: shared, stop) else { return }
        stats.promptSeconds = Double((clock.now - began) / .milliseconds(1)) / 1000
        if opensThought { emit(.text("<think>")) }

        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw EngineError.cannotCreateContext }
        defer { llama_sampler_free(sampler) }
        let nVocab = llama_vocab_n_tokens(llama_model_get_vocab(model))
        // Gentle repeat penalty (window 64, 1.07) stops loops without distorting natural Arabic.
        // Our streaming `detectAndTrimRepetition` guard catches any remaining verbatim repetition.
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(nVocab, 64, 1.07, 0.0, 0.0))
        if options.temperature <= 0 {
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
            llama_sampler_chain_add(sampler, llama_sampler_init_top_p(options.topP, 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.02, 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(options.temperature))
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        }

        var utf8 = UTF8Assembler()
        let started = clock.now
        while true {
            if stop.isSet { return }
            if stats.generatedTokens >= options.maxTokens || tokens.count >= limit - 1 { stats.hitLimit = true; break }
            let next = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(llama_model_get_vocab(model), next) { break }
            stats.generatedTokens += 1
            let text = utf8.append(piece(next))
            if !text.isEmpty { emit(.text(text)) }
            tokens.append(next)
            guard try feed(tokens, from: tokens.count - 1, stop) else { return }
        }
        let rest = utf8.finish()
        if !rest.isEmpty { emit(.text(rest)) }
        stats.generateSeconds = Double((clock.now - started) / .milliseconds(1)) / 1000
        emit(.done(stats))
    }

    /// The prompt text, and whether it already opened a `<think>` block for the model.
    private func render(_ messages: [PromptMessage], thinking: Bool) -> (String, Bool) {
        let template = llama_model_chat_template(model, nil).map { String(cString: $0) }
        var prompt: String?
        if let template {
            let strings = messages.map { (strdup($0.role.rawValue)!, strdup($0.text)!) }
            defer { for (a, b) in strings { free(a); free(b) } }
            let list = strings.map { llama_chat_message(role: UnsafePointer($0.0), content: UnsafePointer($0.1)) }
            var buffer = [CChar](repeating: 0, count: messages.reduce(2048) { $0 + 2 * $1.text.utf8.count + 64 })
            var n = llama_chat_apply_template(template, list, list.count, true, &buffer, Int32(buffer.count))
            if n > Int32(buffer.count) {
                buffer = [CChar](repeating: 0, count: Int(n) + 1)
                n = llama_chat_apply_template(template, list, list.count, true, &buffer, Int32(buffer.count))
            }
            if n > 0 { prompt = String(decoding: buffer[..<Int(n)].map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        }
        var text = prompt ?? PromptBuilder.fallbackPrompt(template: template, messages)
        var opens = false
        if let template, template.contains("enable_thinking"), template.contains("<think>") {
            if thinking { text += "<think>\n"; opens = true } else { text += "<think>\n\n</think>\n\n" }
        }
        return (text, opens)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let vocab = llama_model_get_vocab(model), length = Int32(text.utf8.count)
        var out = [llama_token](repeating: 0, count: Int(length) + 8)
        var n = llama_tokenize(vocab, text, length, &out, Int32(out.count), true, true)
        if n < 0 {
            out = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, length, &out, Int32(out.count), true, true)
        }
        return Array(out.prefix(Int(max(0, n))))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        let vocab = llama_model_get_vocab(model)
        var buffer = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, true)
        if n < 0 {
            buffer = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, true)
        }
        return buffer.prefix(Int(max(0, n))).map { UInt8(bitPattern: $0) }
    }
}
