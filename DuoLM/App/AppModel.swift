import DuoCore
import Foundation
import Network
import Observation
import os
import UIKit

struct Approval: Identifiable {
    var call: ToolCall
    var id: String { call.id }
    var answer: (Bool) -> Void
}

/// Ties the parts together and holds the conversation on screen.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    enum EngineState: Equatable { case empty, loading(String), ready(String), failed(String) }

    let settings = Settings()
    let chats = ChatStore()
    let library = ModelLibrary()
    let linux = LinuxMachine()
    let server = ModelServer()
    let voice = Voice()
    let memory = PersistentMemoryStore()
    let rag = RAGStore()
    let monitor = DeviceMonitor()
    @ObservationIgnored let engine = LlamaEngine()
    @ObservationIgnored let keepAlive = KeepAlive()
    @ObservationIgnored private(set) lazy var tools = PhoneTools(linux: linux)

    private(set) var engineState = EngineState.empty
    private(set) var plan: LoadPlan?
    private(set) var chat = Chat()
    private(set) var isWorking = false
    private(set) var liveText = ""
    private(set) var liveThinking = ""
    private(set) var liveTool: ToolCall?
    private(set) var stats: GenerationStats?
    private(set) var approval: Approval?
    private(set) var workStartedAt: Date?
    private(set) var messageDurations: [UUID: TimeInterval] = [:]
    private(set) var toolDurations: [UUID: TimeInterval] = [:]
    private(set) var isInBackground = false
    var problem: String?
    var attachment: (name: String, text: String)?
    var attachmentImage: UIImage?
    var messageImages: [UUID: UIImage] = [:]
    /// Persists composer draft across split/full-screen toggles and tab switches.
    var draftText = ""
    /// Live status string shown inside the Automation Running banner.
    var automationStatusText = ""
    /// Always speaks replies aloud while the full-screen Voice Mode sheet is open.
    var isVoiceModeActive = false

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var sawPrivateData = false
    @ObservationIgnored private var background: UIBackgroundTaskIdentifier = .invalid

    private init() {
        voice.audioFreed = { [weak self] in self?.keepAlive.resume() }
        // Automatically re-select and load the last used model if it fits safely in RAM & thermals.
        Task {
            await library.refresh()
            if let model = library.models.first(where: { $0.id == settings.modelID }),
               monitor.riskWarning(forModelBytes: model.bytes, contextTokens: settings.contextTokens) == nil {
                await load(model)
            }
        }
    }

    var modelName: String { if case .ready(let name) = engineState { name } else { "" } }
    var isReady: Bool { if case .ready = engineState { true } else { false } }

    // MARK: Model

    func plan(for model: LocalModel) -> LoadPlan? {
        guard let info = model.info else { return nil }
        // What iOS will still give this app, plus what the model loaded now would give back.
        let current = plan == nil ? 0 : library.models.first { $0.id == settings.modelID }.map { min($0.bytes, 8 << 30) } ?? 0
        return LoadPlan.make(fileBytes: model.bytes, info: info, availableBytes: Int(os_proc_available_memory()) + current, wantedContext: settings.contextTokens)
    }

    func load(_ model: LocalModel) async {
        stop()
        engineState = .loading(model.title)
        await engine.unload()
        plan = nil
        guard let next = plan(for: model) else {
            engineState = .failed(L("\(model.title) ليس ملف GGUF سليمًا.", "\(model.title) is not a valid GGUF file.")); return
        }
        guard next.verdict != .tooBig else {
            engineState = .failed(L("\(model.title) (\(model.bytes.sizeText)) أكبر من الذاكرة المتاحة الآن. اختر نسخة أصغر، مثل Q4 أو Q3.",
                                    "\(model.title) (\(model.bytes.sizeText)) is larger than the memory available now. Pick a smaller version, such as Q4 or Q3."))
            return
        }
        if let warning = monitor.riskWarning(forModelBytes: model.bytes, contextTokens: next.contextTokens) {
            problem = warning
        }
        do {
            try await engine.load(.init(path: model.url.path, name: model.title, contextTokens: next.contextTokens, expertCacheBytes: next.expertCacheBytes))
            plan = next
            settings.modelID = model.id
            engineState = .ready(model.title)
        } catch { engineState = .failed(error.localizedDescription) }
    }

    func unload() async {
        stop()
        await engine.unload()
        plan = nil
        settings.modelID = ""
        engineState = .empty
    }

    /// Characters of conversation that fit, leaving room for the reply. Arabic takes more tokens per character, so this is cautious.
    private var contextCharacters: Int { max(4000, (plan?.contextTokens ?? 8192) * 2 - 4000) }

    // MARK: Chat

    func newChat() { stop(); chat = Chat(); stats = nil; sawPrivateData = false; attachment = nil; attachmentImage = nil; draftText = "" }
    func open(_ other: Chat) {
        stop()
        chat = other
        stats = nil
        sawPrivateData = other.messages.contains { $0.toolName.map(ToolCatalog.privateReads.contains) ?? false }
    }
    func delete(_ other: Chat) { if chat.id == other.id { newChat() }; chats.delete(other) }

    func attach(_ url: URL) {
        let raw = url.lastPathComponent
        let clean = raw.count > 9 && raw[raw.index(raw.startIndex, offsetBy: 8)] == "_"
            ? String(raw.dropFirst(9)) : raw
        do { attachment = (clean, PromptBuilder.clip(try DocumentReader.text(of: url), to: contextCharacters / 2)) }
        catch { problem = error.localizedDescription }
    }

    func attachText(name: String, text: String, image: UIImage? = nil) {
        attachment = (name, PromptBuilder.clip(text, to: contextCharacters / 2))
        attachmentImage = image
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        let isImageIntent = (Self.looksLikeImageRequest(text) && attachmentImage == nil)
            || (Self.looksLikeImageEditRequest(text) && attachmentImage != nil)
        guard isReady || isImageIntent else { problem = EngineError.noModel.localizedDescription; return }
        let msg = ChatMessage(.user, text, attachmentName: attachment?.name, attachmentText: attachment?.text)
        if let img = attachmentImage { messageImages[msg.id] = img }
        chat.messages.append(msg)
        let pendingImage = attachmentImage
        attachment = nil
        attachmentImage = nil
        draftText = ""
        chats.save(chat)

        // ChatGPT-style multimodal intent routing directly inside the chat!
        if Self.looksLikeImageRequest(text), pendingImage == nil {
            work = Task { await handleChatImageGeneration(prompt: text) }
            return
        }
        if Self.looksLikeImageEditRequest(text), let img = pendingImage {
            work = Task { await handleChatImageEdit(image: img, prompt: text) }
            return
        }
        work = Task { await answer() }
    }

    private static func looksLikeImageRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let triggers = ["ارسم", "ولد صورة", "ولّد صورة", "اصنع صورة", "اعمل صورة", "سوي صورة", "صمم صورة", "انشئ صورة", "أنشئ صورة", "generate image", "create image", "draw a", "draw me", "make an image"]
        return triggers.contains { lower.contains($0) }
    }

    private static func looksLikeImageEditRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let triggers = ["عدل الصورة", "عدّل الصورة", "غير الصورة", "غيّر الصورة", "عدلها", "عدّلها", "edit this image", "modify this image", "change the image"]
        return triggers.contains { lower.contains($0) }
    }

    private func handleChatImageGeneration(prompt: String) async {
        isWorking = true
        defer { isWorking = false }

        // Prefer 100% offline built-in Core ML Stable Diffusion engine if installed!
        if LocalImageEngine.shared.isInstalled {
            do {
                let img = try await LocalImageEngine.shared.generate(prompt: prompt)
                let reply = ChatMessage(.assistant, L("تفضل، تم توليد الصورة محلياً على جهازك (100% بدون نت):", "Here is your locally generated image (100% offline):"))
                messageImages[reply.id] = img
                chat.messages.append(reply)
                chats.save(chat)
                return
            } catch {
                chat.messages.append(ChatMessage(.assistant, L("تعذّر التوليد المحلي: ", "Local generation failed: ") + error.localizedDescription))
                chats.save(chat)
                return
            }
        }

        guard let base = UserDefaults.standard.string(forKey: "mm_serverURL")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty, let url = URL(string: "\(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/images/generations") else {
            let reply = ChatMessage(.assistant, L(
                "محرك الصور المدمج (`Core ML SD 2.1 — ~1.14 GB`) غير منزّل بعد.\n\nافتح **`📎` ← استوديو الصور والفيديو** واضغط **«تنزيل المحرك المدمج»** مرة واحدة، وبعدها أي رسالة مثل «ارسم لي...» ستُولّد الصورة هنا **100% بدون إنترنت وبدون أي سيرفر خارجي!**",
                "The built-in image engine (`Core ML SD 2.1 — ~1.14 GB`) isn't downloaded yet.\n\nOpen **`📎` → Image & Video Studio** and tap **Download Built-in Engine** once, then any prompt like \"draw me...\" generates images right here **100% offline!**"
            ))
            chat.messages.append(reply)
            chats.save(chat)
            return
        }
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key = Keychain.read("mm_apiKey"), !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            var body: [String: Any] = ["prompt": prompt, "n": 1, "size": "1024x1024", "response_format": "b64_json"]
            if let m = UserDefaults.standard.string(forKey: "mm_modelName"), !m.isEmpty { body["model"] = m }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let b64 = (json?["data"] as? [[String: Any]])?.first?["b64_json"] as? String,
                  let imgData = Data(base64Encoded: b64),
                  let img = UIImage(data: imgData) else {
                throw SimpleError(L("لم يُرجع الخادم صورة صالحة.", "Server did not return a valid image."))
            }
            let reply = ChatMessage(.assistant, L("تفضل، تم توليد الصورة:", "Here is your generated image:"))
            messageImages[reply.id] = img
            chat.messages.append(reply)
            chats.save(chat)
        } catch {
            chat.messages.append(ChatMessage(.assistant, L("تعذّر توليد الصورة: ", "Image generation failed: ") + error.localizedDescription))
            chats.save(chat)
        }
    }

    private func handleChatImageEdit(image: UIImage, prompt: String) async {
        isWorking = true
        defer { isWorking = false }

        // Prefer 100% offline built-in Core ML Image-to-Image engine if installed!
        if LocalImageEngine.shared.isInstalled {
            do {
                let out = try await LocalImageEngine.shared.generate(prompt: prompt, startingImage: image, strength: 0.65)
                let reply = ChatMessage(.assistant, L("تفضل، تم تعديل الصورة محلياً على جهازك (100% بدون نت):", "Here is your locally edited image (100% offline):"))
                messageImages[reply.id] = out
                chat.messages.append(reply)
                chats.save(chat)
                return
            } catch {
                chat.messages.append(ChatMessage(.assistant, L("تعذّر التعديل المحلي: ", "Local edit failed: ") + error.localizedDescription))
                chats.save(chat)
                return
            }
        }

        guard let base = UserDefaults.standard.string(forKey: "mm_serverURL")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty,
              let url = URL(string: "\(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/images/edits"),
              let png = image.pngData() else {
            let reply = ChatMessage(.assistant, L(
                "لتعديل الصور مباشرةً داخل المحادثة، افتح **`📎` ← استوديو الصور والفيديو** وأضف رابط خادم GPU يدعم `/images/edits`.",
                "To edit images directly inside Chat, open **`📎` → Image & Video Studio** and configure a GPU server supporting `/images/edits`."
            ))
            chat.messages.append(reply)
            chats.save(chat)
            return
        }
        do {
            let boundary = "DuoLM-\(UUID().uuidString)"
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            if let key = Keychain.read("mm_apiKey"), !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            var body = Data()
            func add(_ k: String, _ v: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8))
            }
            add("prompt", prompt)
            add("response_format", "b64_json")
            if let m = UserDefaults.standard.string(forKey: "mm_modelName"), !m.isEmpty { add("model", m) }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"source.png\"\r\nContent-Type: image/png\r\n\r\n".utf8))
            body.append(png)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            req.httpBody = body
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let b64 = (json?["data"] as? [[String: Any]])?.first?["b64_json"] as? String,
                  let imgData = Data(base64Encoded: b64),
                  let out = UIImage(data: imgData) else {
                throw SimpleError(L("لم يُرجع الخادم صورة معدّلة صالحة.", "Server did not return a valid edited image."))
            }
            let reply = ChatMessage(.assistant, L("تفضل، تم تعديل الصورة:", "Here is your edited image:"))
            messageImages[reply.id] = out
            chat.messages.append(reply)
            chats.save(chat)
        } catch {
            chat.messages.append(ChatMessage(.assistant, L("تعذّر تعديل الصورة: ", "Image edit failed: ") + error.localizedDescription))
            chats.save(chat)
        }
    }

    func stop() {
        approval?.answer(false)
        work?.cancel()
        voice.stopSpeaking()
    }

    func compactCurrentChatNow() {
        let before = chat.messages.count
        chat.messages = TokenCompactor.compact(chat.messages, maxChars: max(4000, settings.maxHistoryChars / 2))
        chats.save(chat)
        let removed = max(0, before - chat.messages.count)
        problem = L(
            "تم ضغط كاش المحادثة وتفريغ \(removed) رسالة قديمة لتخفيف الضغط على الذاكرة.",
            "Chat cache compacted. Evicted \(removed) older turns to free memory."
        )
    }

    private func systemPrompt(for query: String = "") -> String {
        let lang = AppLanguage.effectiveLanguage
        let langRule = lang == .system ? "Answer in the language the person writes in." : "Answer in \(lang.promptName)."
        let base = """
        You are DuoLM, a polite, helpful, and direct AI assistant running locally on the user's iPhone Duo. \(langRule)
        Your capabilities include: offline chat, voice mode, Linux terminal (Alpine), opening native iOS apps via open_link, Calendar, Reminders, Shortcuts, Web Search (when enabled), Browser Harness, Persistent Memory, RAG knowledge box, and reading PDFs/text/images via OCR.
        Always stay directly relevant to the user's exact message, be respectful and warm, and never give sarcastic or off-topic replies.
        Today is \(Date().formatted(date: .complete, time: .shortened)).
        """
        let note = settings.personalNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPrompt = settings.systemInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let memoryBlock = settings.persistentMemoryEnabled ? memory.promptBlock() : ""
        let ragBlock = (settings.ragEnabled && !query.isEmpty) ? rag.retrieve(for: query) : ""

        let automationHint = settings.automationModeEnabled
            ? "\nAUTOMATION MODE IS ON: Proactively chain tool calls. When asked to open an iOS app, ALWAYS use its native URL scheme with open_link instead of a website (e.g. instagram://app, contacts://, whatsapp://, maps://, mobilenotes://, calshow://, shortcuts://, photos-redirect://, music://, App-Prefs://)."
            : ""
        let voiceHint = isVoiceModeActive
            ? "\nVOICE MODE IS ON: Reply naturally, warmly, and concisely in 1-2 short spoken sentences matching the user's exact question (no markdown, no bullet lists, no code blocks)."
            : ""

        return base
            + (settings.agentMode ? "\nWhen a task needs real work, ALWAYS invoke a tool using XML `<tool_call><function=NAME><parameter=KEY>VALUE</parameter></function></tool_call>` (NEVER invent URLs like duo.ai or @dzio/*, NEVER write white inline backgrounds!).\n- Online Enhancement: If internet may be available and you want richer UI/charts/icons/animations, call `fetch_web_library` (e.g. 'all', 'chartjs', 'lucide', 'tailwind', 'alpine', 'animate', 'confetti') to cache them permanently at `/_cache/...` for future offline reuse! Built-in `/_duo/*` assets always work offline.\n- For games/UIs/dashboards/charts/buttons: call `create_web_app` using local `/_duo/duo-ui.css`, `/_duo/duo-icons.js`, `/_duo/duo-charts.js`, `/_duo/duo-db.js`, `/_duo/duo-reactive.js`, `/_duo/duo-motion.js` (and cached `/_cache/...` when available) with DuoLM's dark theme classes. Call `get_skill` ('dashboard', 'game_xo', 'motion_animations', 'online_assets', 'icons', 'sqlite', 'reactive_ts') before building.\n- For databases/SQL: call `sql_query` or use `DuoSQL.exec/query` (native ARM64 SQLite3) / `DuoDB.collection(name)`.\n- For Linux scripts/APIs: Alpine 3.22 ALREADY has `python3` 3.12, `Flask`, `Jinja2`, `Requests`, `PyYAML`, `pytest`, `sqlite3`, `jq`, `bash`, and `nano` pre-installed offline. Write with `write_file` to `/root/...` and execute with `linux` using `python3 /root/file.py`." : "")
            + automationHint
            + voiceHint
            + (customPrompt.isEmpty ? "" : "\nSystem instructions:\n\(customPrompt)")
            + (note.isEmpty ? "" : "\nAbout the person: \(note)")
            + memoryBlock
            + ragBlock
    }

    private func loop(_ history: [ChatMessage], canAsk: Bool) -> AsyncThrowingStream<AgentEvent, Error> {
        let lastUserQuery = history.last(where: { $0.role == .user })?.text ?? ""
        let preparedHistory = settings.autoCompactContext
            ? TokenCompactor.compact(history, maxChars: settings.maxHistoryChars)
            : history
        return AgentLoop(engine: engine, system: systemPrompt(for: lastUserQuery), tools: settings.agentMode ? ToolCatalog.all : [], options: settings.options,
                         contextCharacters: contextCharacters, resultLimit: min(6000, contextCharacters / 4)) { [weak self] call, spec in
            await self?.perform(call, spec, canAsk: canAsk) ?? ToolResult("Error: stopped", failed: true)
        }.run(preparedHistory)
    }

    private func answer() async {
        isWorking = true
        workStartedAt = Date()
        updateKeepAlive()
        liveText = ""; liveThinking = ""; liveTool = nil
        var activeToolStartedAt: Date?
        var appendedAssistant = false
        let chatID = chat.id
        var streamedChars = 0
        var webContext = ""
        if settings.webSearchEnabled, let query = chat.messages.last(where: { $0.role == .user })?.text {
            let online = await WebSearchHelper.hasInternet()
            if !online {
                problem = L("لا يوجد اتصال بالإنترنت حالياً — لا يمكن تنفيذ البحث بالويب.",
                            "No internet connection right now — web search could not run.")
            } else {
                automationStatusText = L("جاري البحث في الويب…", "Searching the web…")
                if isVoiceModeActive {
                    voice.speakFiller(L("خليني أشوفلك بس دقيقة.", "Give me just a second to check."))
                }
                webContext = await WebSearchHelper.search(query: query)
                if !webContext.isEmpty {
                    rag.addDocument(title: "Web: \(String(query.prefix(32)))", text: webContext)
                }
            }
        }
        do {
            for try await event in loop(chat.messages, canAsk: true) {
                switch event {
                case .text(let t):
                    liveText += t
                    streamedChars += t.count
                    monitor.sessionTokensBurned += max(1, t.count / 3)
                    // Real-time repetition loop breaker: stops immediately if the last line repeats verbatim.
                    if streamedChars > 60, let trimmed = Self.detectAndTrimRepetition(liveText) {
                        liveText = trimmed
                        stop()
                        break
                    }
                    if settings.autoStopOnOverheat, streamedChars % 60 == 0,
                       let reason = monitor.shouldAutoStop(minSafeRAMMB: settings.minSafeRAMMB) {
                        monitor.lastAutoStopReason = reason
                        problem = reason
                        stop()
                    }
                case .thinking(let t):
                    liveThinking += t
                    monitor.sessionTokensBurned += max(1, t.count / 3)
                case .earlierTextWasThinking: liveThinking += liveText; liveText = ""
                case .call(let call):
                    chat.messages.append(ChatMessage(.assistant, liveText.trimmingCharacters(in: .whitespacesAndNewlines), thinking: liveThinking, calls: [call]))
                    liveText = ""; liveThinking = ""; liveTool = call
                    activeToolStartedAt = Date()
                    if isInBackground { postLiveNotification(title: L("DuoLM يعمل في الخلفية", "DuoLM working in background"), body: L("جاري تنفيذ: \(ToolCatalog.title(call.name))", "Running: \(ToolCatalog.title(call.name))")) }
                case .result(let call, let result):
                    let toolMsg = ChatMessage(.tool, result.text, toolName: call.name, toolFailed: result.failed)
                    if let started = activeToolStartedAt {
                        toolDurations[toolMsg.id] = Date().timeIntervalSince(started)
                        activeToolStartedAt = nil
                    }
                    chat.messages.append(toolMsg)
                    liveTool = nil
                    if isInBackground, call.name == "create_web_app", !result.failed {
                        postLiveNotification(title: L("التطبيق جاهز في DuoLM!", "App ready in DuoLM!"), body: L("افتح DuoLM لتشغيل \(call.string("name") ?? "تطبيقك") الآن.", "Open DuoLM to run \(call.string("name") ?? "your app") now."))
                    }
                case .stats(let s): stats = s
                case .finished(let added):
                    guard chat.id == chatID, let last = added.last else { break }
                    if last.role == .assistant, last.calls.isEmpty, !last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        chat.messages.append(last)
                        appendedAssistant = true
                        if let start = workStartedAt { messageDurations[last.id] = Date().timeIntervalSince(start) }
                        if !Task.isCancelled, settings.speakReplies || isVoiceModeActive {
                            voice.speak(last.text, voiceID: settings.preferredVoiceID)
                        }
                    }
                }
            }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
        let totalElapsed = workStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        if chat.id == chatID {
            // Keep what was written when the person pressed stop (without duplicating finished replies).
            let rest = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !appendedAssistant, !rest.isEmpty, chat.messages.last?.text != rest {
                let m = ChatMessage(.assistant, rest, thinking: liveThinking)
                chat.messages.append(m)
                messageDurations[m.id] = totalElapsed
            }
            chats.save(chat)
        }
        if isInBackground, settings.keepTaskAliveInBackground {
            let secs = String(format: "%.1f", totalElapsed)
            let body = DuoWebAppStore.shared.activeAppToOpen.map {
                L("اكتمل خلال \(secs) ث • التطبيق جاهز: \($0.title)", "Done in \(secs)s • App ready: \($0.title)")
            } ?? L("اكتمل تنفيذ طلبك خلال \(secs) ثانية.", "Your request completed in \(secs)s.")
            postLiveNotification(title: L("DuoLM: اكتملت المهمة", "DuoLM: Task Completed"), body: body)
        }
        liveText = ""; liveThinking = ""; liveTool = nil
        workStartedAt = nil
        isWorking = false
        updateKeepAlive()
    }

    private func perform(_ call: ToolCall, _ spec: ToolSpec, canAsk: Bool) async -> ToolResult {
        let sensitive = spec.risk == .acts || (sawPrivateData && ToolCatalog.wayOut.contains(call.name))
        let alreadyAllowed = settings.alwaysAllowedTools.contains(call.name)
        let shouldAsk: Bool
        switch settings.approvalMode {
        case .alwaysAllow: shouldAsk = false
        case .askBefore: shouldAsk = !alreadyAllowed
        case .smart: shouldAsk = sensitive && !alreadyAllowed
        }
        if shouldAsk {
            guard canAsk, approval == nil else { return ToolResult("Error: this needs the person's approval, and they are not looking at the app.", failed: true) }
            let allowed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                approval = Approval(call: call) { [weak self] yes in
                    guard self?.approval?.id == call.id else { return } // a second tap must not answer twice
                    self?.approval = nil
                    c.resume(returning: yes)
                }
            }
            guard allowed else { return ToolResult("The person said no. Do not try this again; ask what they would like instead.", failed: true) }
        }
        if ToolCatalog.privateReads.contains(call.name) { sawPrivateData = true }
        return await tools.perform(call)
    }

    /// One question from Shortcuts or Siri, outside the chat on screen.
    func ask(_ question: String) async throws -> String {
        for _ in 0..<600 { // opened by a shortcut: give the model time to load
            if case .loading = engineState { try await Task.sleep(for: .milliseconds(100)) } else if engineState == .empty, !settings.modelID.isEmpty { try await Task.sleep(for: .milliseconds(100)) } else { break }
        }
        guard isReady else { throw EngineError.noModel }
        var answer = ""
        for try await event in loop([ChatMessage(.user, question)], canAsk: true) {
            if case .finished(let added) = event { answer = added.last { $0.role == .assistant }?.text ?? "" }
        }
        return answer
    }

    // MARK: Server and app state

    func startServer() {
        server.start(port: settings.serverPort, onNetwork: settings.serverOnNetwork) { [self] in
            APIHandler(engine: engine, modelName: modelName.isEmpty ? "none" : modelName, key: Keychain.apiKey(), contextCharacters: contextCharacters, defaults: settings.options)
        }
        updateKeepAlive()
    }

    func stopServer() { server.stop(); updateKeepAlive() }
    func updateKeepAlive() {
        #if DEBUG
        let shouldKeepAlive = (server.isRunning && settings.keepRunningInBackground)
            || WebAppLANServer.shared.isRunning
            || (isWorking && settings.keepTaskAliveInBackground)
        keepAlive.set(shouldKeepAlive)
        #else
        keepAlive.set(false)
        #endif
    }

    func enteredBackground() {
        isInBackground = true
        updateKeepAlive()
        if isWorking {
            let toolNote = liveTool.map { L(" • جاري: \(ToolCatalog.title($0.name))", " • Running: \(ToolCatalog.title($0.name))") } ?? ""
            #if DEBUG
            if settings.keepTaskAliveInBackground {
                postLiveNotification(
                    title: L("DuoLM يتابع تنفيذ طلبك بالخلفية", "DuoLM running in background"),
                    body: L("سيصلك تنبيه فور انتهاء المهمة\(toolNote).", "You'll be notified once it finishes\(toolNote).")
                )
            }
            #else
            postLiveNotification(
                title: L("DuoLM أُوقف مؤقتاً في الخلفية", "DuoLM paused in background"),
                body: L("عد للتطبيق لإكمال تنفيذ طلبك\(toolNote).", "Return to the app to finish your request\(toolNote).")
            )
            #endif
        }
        // Returns once the GPU is idle: iOS ends apps that still use it in the background.
        engine.setForeground(false, keepRunning: keepAlive.isOn)
        chats.save(chat)
        guard linux.state == .ready, background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in Task { @MainActor in self?.endBackgroundTask() } }
        Task { await linux.save(); endBackgroundTask() }
    }

    func enteredForeground() {
        isInBackground = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["duolm.live.status"])
        engine.setForeground(true, keepRunning: false)
    }

    private func postLiveNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let send = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                let req = UNNotificationRequest(identifier: "duolm.live.status", content: content, trigger: nil)
                center.add(req)
            }
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                send()
            } else if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
                    if ok { send() }
                }
            }
        }
    }

    private func endBackgroundTask() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private static func detectAndTrimRepetition(_ text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 24 }
        if lines.count >= 2, lines[lines.count - 1] == lines[lines.count - 2] {
            var out = text
            if let range = out.range(of: lines[lines.count - 1], options: .backwards) {
                out.removeSubrange(range)
            }
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}

private enum WebSearchHelper {
    static func hasInternet() async -> Bool {
        await withCheckedContinuation { cont in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "duolm.netcheck")
            monitor.pathUpdateHandler = { path in
                monitor.cancel()
                cont.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: queue)
        }
    }

    static func search(query: String) async -> String {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.duckduckgo.com/?q=\(encoded)&format=json&no_html=1&skip_disambig=1") else { return "" }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
            var snippets: [String] = []
            if let abs = json["AbstractText"] as? String, !abs.isEmpty { snippets.append(abs) }
            if let related = json["RelatedTopics"] as? [[String: Any]] {
                for item in related.prefix(4) {
                    if let t = item["Text"] as? String, !t.isEmpty { snippets.append(t) }
                }
            }
            return snippets.joined(separator: "\n")
        } catch {
            return ""
        }
    }
}
