import Darwin
import DuoCore
import Foundation
import Observation
import os

// MARK: - Persistent Memory

struct MemoryFact: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var enabled: Bool = true
    var createdAt: Date = .now
}

@MainActor @Observable
final class PersistentMemoryStore {
    private(set) var facts: [MemoryFact] = []
    private let fileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DuoLM", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("persistent_memory.json")
        load()
    }

    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        facts.insert(MemoryFact(text: trimmed), at: 0)
        save()
    }

    func toggle(_ id: UUID) {
        guard let idx = facts.firstIndex(where: { $0.id == id }) else { return }
        facts[idx].enabled.toggle()
        save()
    }

    func delete(_ id: UUID) {
        facts.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        facts.removeAll()
        save()
    }

    func promptBlock(maxChars: Int = 2000) -> String {
        let active = facts.filter(\.enabled).map(\.text)
        guard !active.isEmpty else { return "" }
        var out = ""
        for fact in active {
            let line = "- \(fact)\n"
            if out.count + line.count > maxChars { break }
            out += line
        }
        return out.isEmpty ? "" : "\nPersistent memory about the user and preferences:\n" + out
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([MemoryFact].self, from: data) else { return }
        facts = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(facts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Prompt Engineering Presets

struct PromptPreset: Identifiable {
    let id: String
    let titleAr: String
    let titleEn: String
    let prompt: String

    var title: String { L(titleAr, titleEn) }

    static let all: [PromptPreset] = [
        PromptPreset(
            id: "concise",
            titleAr: "مختصر ومباشر",
            titleEn: "Concise & Direct",
            prompt: "Answer clearly and concisely in short bullet points. Avoid filler or unnecessary disclaimers."
        ),
        PromptPreset(
            id: "engineer",
            titleAr: "مهندس برمجيات",
            titleEn: "Software Engineer",
            prompt: "You are a senior software engineer. Provide clean, production-ready code, explain trade-offs briefly, and catch edge cases before finalizing."
        ),
        PromptPreset(
            id: "analyst",
            titleAr: "محلل وباحث",
            titleEn: "Analyst & Researcher",
            prompt: "Break down the problem step by step, separate verified facts from assumptions, and present a structured recommendation."
        ),
        PromptPreset(
            id: "writer",
            titleAr: "كاتب ومحرّر",
            titleEn: "Writer & Editor",
            prompt: "Write naturally with high clarity, strong rhythm, and zero clichés. Adapt tone to the user's audience."
        ),
        PromptPreset(
            id: "translator",
            titleAr: "مترجم دقيق",
            titleEn: "Accurate Translator",
            prompt: "Translate faithfully preserving meaning, tone, and technical terms. Never omit details."
        )
    ]
}

// MARK: - On-Device RAG Knowledge Box (Named KB Collections + Indexing)

struct RAGDocument: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var chunks: [String]
    var createdAt: Date = .now

    var totalChars: Int { chunks.reduce(0) { $0 + $1.count } }
}

struct RAGCollection: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var isActive: Bool = true
    var isIndexed: Bool = false
    var lastIndexedAt: Date?
    var documents: [RAGDocument] = []
    var createdAt: Date = .now

    var totalChunks: Int { documents.reduce(0) { $0 + $1.chunks.count } }
    var totalChars: Int { documents.reduce(0) { $0 + $1.totalChars } }
}

@MainActor @Observable
final class RAGStore {
    private(set) var collections: [RAGCollection] = []
    private(set) var isIndexing = false
    /// In-memory inverted term frequency index keyed by collectionID -> docIndex -> chunkIndex -> tokenCounts.
    @ObservationIgnored private var indexCache: [UUID: [(docTitle: String, chunk: String, counts: [String: Int], length: Int)]] = [:]
    private let fileURL: URL
    private let legacyFileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DuoLM", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("rag_collections.json")
        legacyFileURL = dir.appendingPathComponent("rag_box.json")
        load()
        rebuildAllIndexes()
    }

    var documents: [RAGDocument] { collections.flatMap(\.documents) }
    var activeCollections: [RAGCollection] { collections.filter(\.isActive) }
    var totalChunks: Int { collections.reduce(0) { $0 + $1.totalChunks } }
    var totalChars: Int { collections.reduce(0) { $0 + $1.totalChars } }

    @discardableResult
    func createCollection(name: String) -> UUID {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let col = RAGCollection(name: clean.isEmpty ? L("مجموعة جديدة", "New Collection") : clean)
        collections.insert(col, at: 0)
        save()
        return col.id
    }

    func toggleCollection(_ id: UUID, active: Bool? = nil) {
        guard let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[idx].isActive = active ?? !collections[idx].isActive
        save()
    }

    func renameCollection(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[idx].name = clean
        save()
    }

    func deleteCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        indexCache[id] = nil
        save()
    }

    func addDocument(title: String, text: String) {
        // Convenience helper used by Web Search or quick notes: stores in the first active collection or creates a default one.
        let targetID = collections.first(where: { $0.name == "General" || $0.name == "عام" })?.id
            ?? collections.first?.id
            ?? createCollection(name: L("عام", "General"))
        addDocument(to: targetID, title: title, text: text)
    }

    func addDocument(to collectionID: UUID, title: String, text: String) {
        guard let idx = collections.firstIndex(where: { $0.id == collectionID }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chunks = Self.chunk(text: text, chunkSize: 700, overlap: 120)
        guard !chunks.isEmpty else { return }
        let doc = RAGDocument(title: cleanTitle.isEmpty ? L("ملاحظة", "Note") : cleanTitle, chunks: chunks)
        collections[idx].documents.insert(doc, at: 0)
        collections[idx].isIndexed = false
        save()
    }

    func deleteDocument(_ docID: UUID, from collectionID: UUID) {
        guard let idx = collections.firstIndex(where: { $0.id == collectionID }) else { return }
        collections[idx].documents.removeAll { $0.id == docID }
        collections[idx].isIndexed = false
        save()
    }

    func delete(_ id: UUID) {
        for i in collections.indices {
            collections[i].documents.removeAll { $0.id == id }
        }
        rebuildAllIndexes()
        save()
    }

    func clearAll() {
        collections.removeAll()
        indexCache.removeAll()
        save()
    }

    /// Explicitly indexes a KB Collection with Arabic-normalized term frequency counts for fast, accurate RAG retrieval.
    func indexCollection(_ id: UUID) async -> Int {
        guard let idx = collections.firstIndex(where: { $0.id == id }) else { return 0 }
        isIndexing = true
        defer { isIndexing = false }
        let col = collections[idx]
        let built = await Task.detached(priority: .userInitiated) {
            Self.buildIndex(for: col)
        }.value
        indexCache[id] = built
        if let refreshIdx = collections.firstIndex(where: { $0.id == id }) {
            collections[refreshIdx].isIndexed = true
            collections[refreshIdx].lastIndexedAt = Date()
            save()
        }
        return built.count
    }

    /// Searches ONLY active (`isActive == true`) KB Collections and returns top matching cited snippets.
    func retrieve(for query: String, maxChars: Int = 2800) -> String {
        let active = collections.filter(\.isActive)
        guard !active.isEmpty else { return "" }
        let queryTokens = Self.tokenize(query)
        guard !queryTokens.isEmpty else { return "" }

        var scored: [(score: Double, source: String, chunk: String)] = []
        for col in active {
            if indexCache[col.id] == nil {
                indexCache[col.id] = Self.buildIndex(for: col)
            }
            guard let entries = indexCache[col.id], !entries.isEmpty else { continue }
            let avgLen = max(1.0, Double(entries.reduce(0) { $0 + $1.length }) / Double(entries.count))
            let k1 = 1.2, b = 0.75

            for entry in entries {
                var score = 0.0
                for term in queryTokens {
                    guard let tf = entry.counts[term], tf > 0 else { continue }
                    let tfD = Double(tf)
                    let norm = tfD + k1 * (1.0 - b + b * Double(entry.length) / avgLen)
                    score += (tfD * (k1 + 1.0)) / norm
                }
                if score > 0 {
                    scored.append((score, "\(col.name) • \(entry.docTitle)", entry.chunk))
                }
            }
        }

        guard !scored.isEmpty else { return "" }
        scored.sort { $0.score > $1.score }

        var result = ""
        for item in scored.prefix(4) {
            let block = "[\(item.source)]\n\(item.chunk)\n\n"
            if result.count + block.count > maxChars { break }
            result += block
        }
        return result.isEmpty ? "" : "\nRelevant knowledge from the user's active KB collections (answer strictly using these facts when relevant):\n" + result
    }

    private func rebuildAllIndexes() {
        indexCache.removeAll()
        for col in collections {
            indexCache[col.id] = Self.buildIndex(for: col)
        }
    }

    nonisolated private static func buildIndex(for col: RAGCollection) -> [(docTitle: String, chunk: String, counts: [String: Int], length: Int)] {
        var out: [(String, String, [String: Int], Int)] = []
        for doc in col.documents {
            for chunk in doc.chunks {
                let toks = tokenizeList(chunk)
                guard !toks.isEmpty else { continue }
                var counts: [String: Int] = [:]
                for t in toks { counts[t, default: 0] += 1 }
                out.append((doc.title, chunk, counts, toks.count))
            }
        }
        return out
    }

    nonisolated private static func chunk(text: String, chunkSize: Int, overlap: Int) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        let chars = Array(normalized)
        let capped = chars.count > 150_000 ? Array(chars.prefix(150_000)) : chars
        var chunks: [String] = []
        var start = 0
        let step = max(120, chunkSize - overlap)
        while start < capped.count {
            let end = min(start + chunkSize, capped.count)
            let piece = String(capped[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { chunks.append(piece) }
            if end == capped.count { break }
            start += step
        }
        return chunks
    }

    nonisolated private static func normalizeArabic(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "[\\u{064B}-\\u{065F}\\u{0670}\\u{0640}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[أإآٱ]", with: "ا", options: .regularExpression)
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ى", with: "ي")
    }

    nonisolated private static func tokenizeList(_ text: String) -> [String] {
        let norm = normalizeArabic(text)
        return norm.split { !$0.isLetter && !$0.isNumber }.compactMap { sub in
            var s = String(sub)
            // Strip common Arabic definite article "ال" on longer words so "السيارة" matches "سيارة".
            if s.hasPrefix("ال") && s.count > 4 { s = String(s.dropFirst(2)) }
            return s.count >= 2 ? s : nil
        }
    }

    nonisolated private static func tokenize(_ text: String) -> Set<String> {
        Set(tokenizeList(text))
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([RAGCollection].self, from: data) {
            collections = decoded
            return
        }
        // Seamless migration from legacy flat `rag_box.json`.
        if let data = try? Data(contentsOf: legacyFileURL),
           let legacyDocs = try? JSONDecoder().decode([RAGDocument].self, from: data),
           !legacyDocs.isEmpty {
            collections = [RAGCollection(name: L("عام", "General"), isActive: true, isIndexed: true, lastIndexedAt: Date(), documents: legacyDocs)]
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(collections) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Token Compression & Tail Eviction

enum TokenCompactor {
    /// Conservative estimate (~3.2 chars/token works well for mixed Arabic/English).
    static func estimateTokens(_ text: String) -> Int {
        max(1, Int(ceil(Double(text.count) / 3.2)))
    }

    /// Compresses whitespace, shrinks bloated older tool outputs, and evicts oldest turns
    /// from the back of the history when the character budget is exceeded.
    static func compact(_ messages: [ChatMessage], maxChars: Int) -> [ChatMessage] {
        guard !messages.isEmpty else { return [] }
        let safeBudget = max(2000, maxChars)

        // 1. Compress whitespace and trim old tool outputs (> 600 chars except the latest 2 messages).
        var cleaned: [ChatMessage] = messages.enumerated().map { idx, msg in
            var copy = msg
            let isRecent = idx >= max(0, messages.count - 2)
            var t = msg.text.replacingOccurrences(of: "[ \t]{2,}", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            if msg.role == .tool && !isRecent && t.count > 600 {
                t = String(t.prefix(600)) + "\n…[compacted]"
            }
            copy.text = t
            if !isRecent { copy.thinking = "" }
            return copy
        }

        // 2. Evict oldest turns while over budget (always keep the newest message).
        var total = cleaned.reduce(0) { $0 + $1.text.count + ($1.attachmentText?.count ?? 0) }
        while cleaned.count > 2 && total > safeBudget {
            let removed = cleaned.removeFirst()
            total -= removed.text.count + (removed.attachmentText?.count ?? 0)
        }
        return cleaned
    }
}

// MARK: - Real-Time Thermal, RAM & Token Burn Monitor

@MainActor @Observable
final class DeviceMonitor {
    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private(set) var availableRAMMB: Int = 0
    private(set) var usedRAMMB: Int = 0
    var sessionTokensBurned: Int = 0
    var lastAutoStopReason: String?

    @ObservationIgnored private var timer: Timer?

    init() {
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func sample() {
        thermalState = ProcessInfo.processInfo.thermalState
        availableRAMMB = Int(os_proc_available_memory() / (1024 * 1024))
        usedRAMMB = Self.appFootprintMB()
    }

    func resetTokenCounter() {
        sessionTokensBurned = 0
    }

    var thermalLabel: String {
        switch thermalState {
        case .nominal: L("عادي", "Normal")
        case .fair: L("دافئ", "Warm")
        case .serious: L("ساخن", "Hot")
        case .critical: L("حرج!", "Critical!")
        @unknown default: L("غير معروف", "Unknown")
        }
    }

    var isUnderPressure: Bool {
        thermalState == .serious || thermalState == .critical || availableRAMMB < 260
    }

    /// Returns a human warning before executing a heavy action (large model load or big context).
    func riskWarning(forModelBytes bytes: Int, contextTokens: Int) -> String? {
        sample()
        let modelMB = bytes / (1024 * 1024)
        if thermalState == .critical {
            return L("الجهاز في حالة حرارة حرجة الآن. يُنصح بالانتظار حتى يبرد قبل تحميل النموذج.",
                     "Device temperature is critical. Please wait for it to cool down before loading this model.")
        }
        if availableRAMMB > 0 && Double(modelMB) > Double(availableRAMMB) * 0.78 {
            return L("تنبيه ذاكرة: حجم النموذج (\(modelMB) MB) قريب جداً من الذاكرة المتاحة (\(availableRAMMB) MB) وقد يؤدي إلى تعليق أو إغلاق التطبيق.",
                     "Memory warning: model size (\(modelMB) MB) is very close to available RAM (\(availableRAMMB) MB) and may cause freezes or crashes.")
        }
        if contextTokens >= 32768 && availableRAMMB < 1200 {
            return L("تنبيه: السياق الكبير (\(contextTokens / 1024)K) مع الذاكرة المتاحة (\(availableRAMMB) MB) قد يرفع حرارة الجهاز ويملأ الكاش بسرعة.",
                     "Warning: large context (\(contextTokens / 1024)K) with \(availableRAMMB) MB free RAM may heat up the device and fill the cache quickly.")
        }
        return nil
    }

    /// Checked while generating tokens to prevent overheating, hangs, or Jetsam termination.
    func shouldAutoStop(minSafeRAMMB: Int) -> String? {
        sample()
        if thermalState == .critical {
            return L("تم إيقاف التوليد تلقائياً لأن حرارة الجهاز وصلت إلى مستوى حرج.",
                     "Generation auto-stopped because device temperature reached a critical level.")
        }
        if availableRAMMB > 0 && availableRAMMB < minSafeRAMMB {
            return L("تم إيقاف التوليد تلقائياً لحماية الذاكرة (المتاح \(availableRAMMB) MB فقط).",
                     "Generation auto-stopped to protect memory (only \(availableRAMMB) MB left).")
        }
        return nil
    }

    private static func appFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }
}

// MARK: - Unsloth-Style QLoRA & MTP Training Lab

struct DatasetEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var instruction: String
    var output: String
}

struct UnslothConfig: Codable, Equatable {
    var baseModel: String = "unsloth/Qwen2.5-3B-Instruct-bnb-4bit"
    var loraRank: Int = 16
    var loraAlpha: Int = 32
    var learningRate: String = "2e-4"
    var epochs: Int = 2
    var maxSeqLength: Int = 2048
    var use4bit: Bool = true
    var gradientCheckpointing: Bool = true
    var packing: Bool = true
    var mtpEnabled: Bool = true
    var draftTokens: Int = 4
    var draftModelHint: String = "optional-small-draft.gguf"

    var estimatedVRAMGB: Double {
        let base: Double = baseModel.contains("1.5B") || baseModel.contains("1B") ? 2.2
            : baseModel.contains("7B") || baseModel.contains("8B") ? 6.4
            : 3.6
        let bitFactor: Double = use4bit ? 1.0 : 2.1
        let rankOverhead = Double(loraRank) * 0.025
        let seqOverhead = Double(maxSeqLength) / 4096.0 * (gradientCheckpointing ? 0.5 : 1.8)
        let mtpOverhead = mtpEnabled ? 0.35 : 0.0
        return ((base * bitFactor) + rankOverhead + seqOverhead + mtpOverhead)
    }
}

enum UnslothTrainerExport {
    static func exportBundle(config: UnslothConfig, dataset: [DatasetEntry]) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DuoLM/Training", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. Write dataset.jsonl
        var lines: [String] = []
        for entry in dataset {
            let obj: [String: String] = ["instruction": entry.instruction, "output": entry.output]
            if let data = try? JSONSerialization.data(withJSONObject: obj),
               let str = String(data: data, encoding: .utf8) {
                lines.append(str)
            }
        }
        let jsonlURL = dir.appendingPathComponent("dataset.jsonl")
        try lines.joined(separator: "\n").write(to: jsonlURL, atomically: true, encoding: .utf8)

        // 2. Write ready-to-run Unsloth QLoRA + GGUF export Python script
        let mtpComment = config.mtpEnabled
            ? "# MTP / Speculative decoding hint: pair with \(config.draftModelHint) (draft_tokens=\(config.draftTokens))"
            : "# MTP disabled"

        let script = """
        # Generated by DuoLM — Unsloth QLoRA + GGUF Training Pipeline
        # Run on Google Colab / GPU workstation, then copy the exported .gguf back to Files > DuoLM > Models
        # \(mtpComment)

        from datasets import load_dataset
        from unsloth import FastLanguageModel
        from trl import SFTTrainer
        from transformers import TrainingArguments

        MAX_SEQ_LENGTH = \(config.maxSeqLength)
        MODEL_NAME = "\(config.baseModel)"

        model, tokenizer = FastLanguageModel.from_pretrained(
            model_name=MODEL_NAME,
            max_seq_length=MAX_SEQ_LENGTH,
            dtype=None,
            load_in_4bit=\(config.use4bit ? "True" : "False"),
        )

        model = FastLanguageModel.get_peft_model(
            model,
            r=\(config.loraRank),
            lora_alpha=\(config.loraAlpha),
            lora_dropout=0,
            bias="none",
            use_gradient_checkpointing=\(config.gradientCheckpointing ? "\"unsloth\"" : "False"),
            target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
        )

        dataset = load_dataset("json", data_files="dataset.jsonl", split="train")
        def format_row(ex):
            return {"text": f"### Instruction:\\n{ex['instruction']}\\n\\n### Response:\\n{ex['output']}"}
        dataset = dataset.map(format_row)

        trainer = SFTTrainer(
            model=model,
            tokenizer=tokenizer,
            train_dataset=dataset,
            dataset_text_field="text",
            max_seq_length=MAX_SEQ_LENGTH,
            packing=\(config.packing ? "True" : "False"),
            args=TrainingArguments(
                per_device_train_batch_size=2,
                gradient_accumulation_steps=4,
                num_train_epochs=\(config.epochs),
                learning_rate=\(config.learningRate),
                lr_scheduler_type="cosine",
                optim="adamw_8bit",
                output_dir="outputs",
                report_to="none",
            ),
        )

        trainer.train()

        # Export directly to quantized GGUF (Q4_K_M) for DuoLM on iPhone
        model.save_pretrained_gguf("duolm_custom", tokenizer, quantization_method="q4_k_m")
        print("Done! Copy the .gguf file to On My iPhone > DuoLM > Models")
        """

        let scriptURL = dir.appendingPathComponent("train_duolm_unsloth.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        return dir
    }
}
