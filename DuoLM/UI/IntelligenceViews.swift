import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum IntelligenceTab: String, CaseIterable, Identifiable {
    case memory, prompt, rag, training
    var id: Self { self }

    var title: String {
        switch self {
        case .memory: L("الذاكرة", "Memory")
        case .prompt: L("الأوامر", "Prompt")
        case .rag: "RAG"
        case .training: L("التدريب", "Train")
        }
    }
}

struct IntelligenceHubView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var tab: IntelligenceTab = .memory
    @State private var newFactText = ""
    @State private var newRAGTitle = ""
    @State private var newRAGText = ""
    @State private var picksRAGFile = false

    // Unsloth & MTP Training Lab state
    @State private var config = UnslothConfig()
    @State private var dataset: [DatasetEntry] = []
    @State private var newInst = ""
    @State private var newOut = ""
    @State private var exportStatus: String?

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            VStack(spacing: 0) {
                healthBanner
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                Picker("", selection: $tab) {
                    ForEach(IntelligenceTab.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case .memory: memorySection($settings)
                        case .prompt: promptSection($settings)
                        case .rag: ragSection($settings)
                        case .training: trainingSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(L("الذكاء والذاكرة والتدريب", "Memory, RAG & Training"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("تم", "Done")) { dismiss() }
                }
            }
        }
    }

    // MARK: - Live Health & Token Burn Banner

    private var healthBanner: some View {
        Panel {
            HStack(spacing: 12) {
                metricCell(
                    title: L("الرام المستخدم", "Used RAM"),
                    value: "\(app.monitor.usedRAMMB) MB",
                    color: Color.ink
                )
                Divider().frame(height: 28)
                metricCell(
                    title: L("المتاح", "Free"),
                    value: "\(app.monitor.availableRAMMB) MB",
                    color: app.monitor.availableRAMMB < 260 ? Color.duoRed : Color.duoGreen
                )
                Divider().frame(height: 28)
                metricCell(
                    title: L("الحرارة", "Thermal"),
                    value: app.monitor.thermalLabel,
                    color: app.monitor.thermalState == .nominal ? Color.duoGreen
                        : app.monitor.thermalState == .fair ? Color.orange : Color.duoRed
                )
                Divider().frame(height: 28)
                metricCell(
                    title: L("التوكنز", "Tokens"),
                    value: "\(app.monitor.sessionTokensBurned)",
                    color: Color.ink
                )
            }
        }
    }

    private func metricCell(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.footnote.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.quiet)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 1. Persistent Memory & Token Compaction

    @ViewBuilder
    private func memorySection(_ settings: Bindable<Settings>) -> some View {
        Panel {
            Toggle(L("تفعيل الذاكرة الدائمة (Persistent Memory)", "Enable Persistent Memory"), isOn: settings.persistentMemoryEnabled)
                .tint(Color.duoGreen)
            Text(L(
                "حقائق وتفضيلات محفوظة على جهازك وتُضاف تلقائياً في كل محادثة جديدة.",
                "Facts and preferences saved on-device and automatically included in every chat."
            ))
            .font(.footnote)
            .foregroundStyle(Color.quiet)

            HStack(spacing: 8) {
                TextField(L("أضف معلومة يتذكرها دائماً…", "Add a fact to always remember…"), text: $newFactText)
                    .padding(11)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                Button {
                    app.memory.add(newFactText)
                    newFactText = ""
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.ground)
                        .frame(width: 44, height: 44)
                        .background(Color.ink, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(newFactText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if app.memory.facts.isEmpty {
                Text(L("لا توجد ذكريات محفوظة بعد.", "No saved memories yet."))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
            } else {
                ForEach(app.memory.facts) { fact in
                    HStack(spacing: 10) {
                        Button {
                            app.memory.toggle(fact.id)
                        } label: {
                            Image(systemName: fact.enabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(fact.enabled ? Color.duoGreen : Color.quiet)
                        }
                        .buttonStyle(.plain)

                        Text(fact.text)
                            .font(.footnote)
                            .foregroundStyle(fact.enabled ? Color.ink : Color.quiet)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            app.memory.delete(fact.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(Color.quiet)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                }
            }
        }

        Panel {
            Text(L("ضغط التوكنز وحماية الكاش", "Token Compression & Cache Guard"))
                .font(.headline)
            Toggle(L("ضغط تلقائي وتفريغ من الأخير", "Auto-compact & evict oldest turns"), isOn: settings.autoCompactContext)
                .tint(Color.duoGreen)
            Picker(L("حد المحادثة (أحرف)", "History budget (chars)"), selection: settings.maxHistoryChars) {
                Text("6K").tag(6000)
                Text("12K").tag(12000)
                Text("20K").tag(20000)
                Text("32K").tag(32000)
            }
            Toggle(L("توقف تلقائي عند الحرارة الحرجة أو نفاد الرام", "Auto-stop on critical heat or low RAM"), isOn: settings.autoStopOnOverheat)
                .tint(Color.duoGreen)
            Button {
                app.compactCurrentChatNow()
            } label: {
                Label(L("تفريغ وضغط كاش المحادثة الآن", "Compact & Trim Chat Cache Now"), systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .buttonStyle(QuietButton())

            Button {
                app.monitor.resetTokenCounter()
            } label: {
                Text(L("تصفير عداد التوكنز", "Reset Token Counter"))
            }
            .font(.caption)
            .foregroundStyle(Color.quiet)
        }
    }

    // MARK: - 2. Prompt Engineering & Model Selection

    @ViewBuilder
    private func promptSection(_ settings: Bindable<Settings>) -> some View {
        Panel {
            Text(L("تعليمات النظام الدائمة (Prompt Engineering)", "System Instructions (Every Run)"))
                .font(.headline)
            Text(L(
                "هذه التعليمات تُرسل للمودل في بداية كل محادثة وكل مرة يعمل فيها.",
                "These instructions are injected into the model on every chat and every run."
            ))
            .font(.footnote)
            .foregroundStyle(Color.quiet)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PromptPreset.all) { preset in
                        Button(preset.title) {
                            settings.wrappedValue.systemInstructions = preset.prompt
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.raised, in: Capsule())
                        .foregroundStyle(Color.ink)
                    }
                }
            }

            TextEditor(text: settings.systemInstructions)
                .frame(minHeight: 140)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                .font(.callout)

            HStack {
                Text(L("≈ \(TokenCompactor.estimateTokens(settings.wrappedValue.systemInstructions)) توكن",
                       "≈ \(TokenCompactor.estimateTokens(settings.wrappedValue.systemInstructions)) tokens"))
                    .font(.caption)
                    .foregroundStyle(Color.quiet)
                Spacer()
                Button(L("مسح", "Clear")) {
                    settings.wrappedValue.systemInstructions = ""
                }
                .font(.caption)
                .foregroundStyle(Color.duoRed)
            }
        }

        Panel {
            Text(L("المودل المستخدم حالياً", "Active Model"))
                .font(.headline)
            if app.library.models.isEmpty {
                Text(L("لا توجد نماذج محمّلة بعد. افتح تبويب النماذج لتنزيل نموذج.",
                       "No local models found. Open the Models tab to download one."))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
            } else {
                ForEach(app.library.models) { model in
                    Button {
                        if let warn = app.monitor.riskWarning(forModelBytes: model.bytes, contextTokens: app.settings.contextTokens) {
                            app.problem = warn
                        }
                        Task { await app.load(model) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.title).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                                Text(model.bytes.sizeText).font(.caption).foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            if app.settings.modelID == model.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.duoGreen)
                            }
                        }
                        .padding(10)
                        .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 3. RAG Knowledge Box (KB Collections)

    @ViewBuilder
    private func ragSection(_ settings: Bindable<Settings>) -> some View {
        RAGCollectionsContent()
    }

    // MARK: - 4. Unsloth-Style QLoRA & MTP Lab

    @ViewBuilder
    private var trainingSection: some View {
        Panel {
            HStack {
                Text(L("مختبر التدريب (Unsloth QLoRA & MTP)", "Training Lab (Unsloth QLoRA & MTP)"))
                    .font(.headline)
            }
            Text(L(
                "يطبّق منهجية Unsloth (4-bit QLoRA، packing، gradient checkpointing) وتحضير إعدادات MTP لتصدير سكربت جاهز مع ملف JSONL وتحويله إلى GGUF للاستخدام داخل DuoLM بدون إجهاد حرارة أو ذاكرة الآيفون.",
                "Follows Unsloth's workflow (4-bit QLoRA, packing, gradient checkpointing) plus MTP speculative hints to export a ready-to-run script and JSONL dataset that compiles back to GGUF for DuoLM without overheating your iPhone."
            ))
            .font(.footnote)
            .foregroundStyle(Color.quiet)

            HStack {
                Text(L("تقدير VRAM للتدريب", "Estimated Training VRAM"))
                    .font(.subheadline)
                Spacer()
                Text(String(format: "%.1f GB", config.estimatedVRAMGB))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(config.estimatedVRAMGB > 6.5 ? Color.duoRed : Color.duoGreen)
            }
            .padding(10)
            .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
        }

        Panel {
            Text(L("إعدادات QLoRA و MTP", "QLoRA & MTP Settings")).font(.headline)
            TextField("Base model", text: $config.baseModel)
                .font(.caption.monospaced())
                .environment(\.layoutDirection, .leftToRight)
                .padding(10)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))

            Picker("LoRA Rank (r)", selection: $config.loraRank) {
                ForEach([8, 16, 32, 64], id: \.self) { Text("r = \($0)").tag($0) }
            }
            Picker("Max Sequence Length", selection: $config.maxSeqLength) {
                ForEach([1024, 2048, 4096], id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Epochs", selection: $config.epochs) {
                ForEach([1, 2, 3, 5], id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("4-bit QLoRA (NF4)", isOn: $config.use4bit).tint(Color.duoGreen)
            Toggle("Unsloth Gradient Checkpointing", isOn: $config.gradientCheckpointing).tint(Color.duoGreen)
            Toggle("Sequence Packing", isOn: $config.packing).tint(Color.duoGreen)
            Divider()
            Toggle(L("تفعيل إعدادات MTP (Multi-Token Prediction)", "Enable MTP Config (Speculative Draft)"), isOn: $config.mtpEnabled)
                .tint(Color.duoGreen)
            if config.mtpEnabled {
                Stepper(L("عدد توكنز التوقع (Draft Tokens): \(config.draftTokens)",
                          "Draft Tokens: \(config.draftTokens)"), value: $config.draftTokens, in: 2...8)
            }
        }

        Panel {
            HStack {
                Text(L("بيانات التدريب (JSONL)", "Training Dataset (JSONL)")).font(.headline)
                Spacer()
                Text("\(dataset.count)").font(.caption).foregroundStyle(Color.quiet)
            }

            Button {
                captureCurrentChatIntoDataset()
            } label: {
                Label(L("استخراج من المحادثة الحالية", "Capture from Current Chat"), systemImage: "bubble.left.and.bubble.right")
            }
            .buttonStyle(QuietButton())

            TextField(L("السؤال / الأمر (instruction)", "Instruction"), text: $newInst)
                .padding(10)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
            TextField(L("الإجابة المثالية (output)", "Target output"), text: $newOut)
                .padding(10)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
            Button(L("إضافة مثال", "Add Example")) {
                let i = newInst.trimmingCharacters(in: .whitespacesAndNewlines)
                let o = newOut.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !i.isEmpty, !o.isEmpty else { return }
                dataset.append(DatasetEntry(instruction: i, output: o))
                newInst = ""; newOut = ""
            }
            .buttonStyle(QuietButton())

            if let exportStatus {
                Text(exportStatus)
                    .font(.caption)
                    .foregroundStyle(Color.duoGreen)
            }

            Button {
                do {
                    _ = try UnslothTrainerExport.exportBundle(config: config, dataset: dataset)
                    exportStatus = L(
                        "تم التصدير إلى: Documents/DuoLM/Training (train_duolm_unsloth.py + dataset.jsonl)",
                        "Exported to: Documents/DuoLM/Training (train_duolm_unsloth.py + dataset.jsonl)"
                    )
                } catch {
                    app.problem = error.localizedDescription
                }
            } label: {
                Text(L("تصدير سكربت Unsloth + ملف JSONL", "Export Unsloth Script + JSONL"))
            }
            .buttonStyle(StrongButton())
            .disabled(dataset.isEmpty)
        }
    }

    private func captureCurrentChatIntoDataset() {
        var lastUser = ""
        var added = 0
        for msg in app.chat.messages {
            if msg.role == .user {
                lastUser = msg.text
            } else if msg.role == .assistant, !lastUser.isEmpty, !msg.text.isEmpty {
                dataset.append(DatasetEntry(instruction: lastUser, output: msg.text))
                lastUser = ""
                added += 1
            }
        }
        exportStatus = added > 0
            ? L("تمت إضافة \(added) مثال من المحادثة الحالية.", "Added \(added) examples from current chat.")
            : L("لا توجد محادثات كافية للاستخراج.", "No complete Q/A turns to capture.")
    }
}

// MARK: - Easy Standalone RAG / KB Collections Sheet

struct RAGCollectionsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RAGCollectionsContent()
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L("قاعدة المعرفة (KB / RAG)", "Knowledge Base (KB / RAG)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("تم", "Done")) { dismiss() }
                }
            }
        }
    }
}

struct RAGCollectionsContent: View {
    @Environment(AppModel.self) private var app
    @State private var newCollectionName = ""
    @State private var selectedCollectionID: UUID?

    var body: some View {
        @Bindable var settings = app.settings

        Panel {
            Toggle(L("تفعيل الإجابة من KB Collections النشطة", "Answer using active KB Collections"), isOn: $settings.ragEnabled)
                .tint(Color.duoGreen)
            Text(L(
                "أنشئ مجموعة (KB Collection)، ارفع ملفاتك بداخلها، اضغط «فهرسة»، ثم فعّلها للمحادثة.",
                "Create a KB Collection, upload files inside it, tap Index, then toggle it ON for this chat."
            ))
            .font(.footnote)
            .foregroundStyle(Color.quiet)

            HStack(spacing: 8) {
                TextField(L("اسم KB Collection جديدة (مثل: سياسات العمل)", "New KB Collection name…"), text: $newCollectionName)
                    .padding(11)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                Button {
                    let id = app.rag.createCollection(name: newCollectionName)
                    newCollectionName = ""
                    selectedCollectionID = id
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.ground)
                        .frame(width: 44, height: 44)
                        .background(Color.ink, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }

        if app.rag.collections.isEmpty {
            Panel {
                Text(L("لا توجد مجموعات KB بعد. اكتب اسماً أعلاه لإنشاء أول مجموعة.",
                       "No KB collections yet. Enter a name above to create your first collection."))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
            }
        } else {
            ForEach(app.rag.collections) { col in
                Panel {
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { col.isActive },
                            set: { app.rag.toggleCollection(col.id, active: $0) }
                        ))
                        .labelsHidden()
                        .tint(Color.duoGreen)

                        Button {
                            selectedCollectionID = col.id
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(col.name)
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(L("\(col.documents.count) ملف • \(col.totalChunks) مقطع",
                                           "\(col.documents.count) files • \(col.totalChunks) chunks"))
                                    Text("•")
                                    Text(col.isIndexed ? L("مفهرسة ✓", "Indexed ✓") : L("تحتاج فهرسة", "Needs Index"))
                                        .foregroundStyle(col.isIndexed ? Color.duoGreen : Color.orange)
                                }
                                .font(.caption)
                                .foregroundStyle(Color.quiet)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        Button {
                            app.rag.deleteCollection(col.id)
                        } label: {
                            Image(systemName: "trash").font(.caption).foregroundStyle(Color.quiet)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 8) {
                        Button {
                            selectedCollectionID = col.id
                        } label: {
                            Label(L("رفع ملفات / إدارة", "Upload / Manage"), systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(QuietButton())

                        Button {
                            Task { _ = await app.rag.indexCollection(col.id) }
                        } label: {
                            if app.rag.isIndexing {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Label(L("فهرسة الآن", "Index Now"), systemImage: "sparkles")
                            }
                        }
                        .buttonStyle(QuietButton())
                        .disabled(col.documents.isEmpty || app.rag.isIndexing)
                    }
                }
            }
        }
        Color.clear.frame(height: 1)
            .sheet(item: Binding(
                get: { selectedCollectionID.flatMap { id in app.rag.collections.first(where: { $0.id == id }) } },
                set: { selectedCollectionID = $0?.id }
            )) { col in
                RAGCollectionDetailSheet(collectionID: col.id)
            }
    }
}

private struct RAGCollectionDetailSheet: View {
    let collectionID: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var noteTitle = ""
    @State private var noteText = ""
    @State private var picksFiles = false
    @State private var statusMessage: String?

    private var collection: RAGCollection? {
        app.rag.collections.first(where: { $0.id == collectionID })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let col = collection {
                        Panel {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(col.name).font(.title3.weight(.bold))
                                    Text(L("\(col.documents.count) ملف • \(col.totalChunks) مقطع",
                                           "\(col.documents.count) files • \(col.totalChunks) chunks"))
                                        .font(.caption).foregroundStyle(Color.quiet)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { col.isActive },
                                    set: { app.rag.toggleCollection(col.id, active: $0) }
                                ))
                                .labelsHidden()
                                .tint(Color.duoGreen)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    SystemDocumentPicker.shared.present(allowsMultiple: true) { urls in
                                        guard !urls.isEmpty else { return }
                                        statusMessage = L("جاري قراءة الملفات وفهرستها…", "Reading and indexing files…")
                                        Task {
                                            let parsed = await Task.detached(priority: .userInitiated) { () -> ([(String, String)], String?) in
                                                var items: [(String, String)] = []
                                                var lastErr: String?
                                                for url in urls {
                                                    do {
                                                        let text = try DocumentReader.text(of: url)
                                                        let rawName = url.lastPathComponent
                                                        let cleanName = rawName.count > 9 && rawName[rawName.index(rawName.startIndex, offsetBy: 8)] == "_"
                                                            ? String(rawName.dropFirst(9)) : rawName
                                                        items.append((cleanName, text))
                                                    } catch {
                                                        lastErr = error.localizedDescription
                                                    }
                                                }
                                                return (items, lastErr)
                                            }.value
                                            for (title, text) in parsed.0 {
                                                app.rag.addDocument(to: collectionID, title: title, text: text)
                                            }
                                            if !parsed.0.isEmpty {
                                                let count = await app.rag.indexCollection(collectionID)
                                                statusMessage = L("تم رفع \(parsed.0.count) ملف وفهرسة \(count) مقطع بنجاح!", "Uploaded \(parsed.0.count) file(s) & indexed \(count) chunks!")
                                            } else if let lastErr = parsed.1 {
                                                statusMessage = lastErr
                                            }
                                        }
                                    }
                                } label: {
                                    Label(L("رفع ملفات", "Upload Files"), systemImage: "folder.badge.plus")
                                }
                                .buttonStyle(QuietButton())

                                Button {
                                    Task {
                                        let count = await app.rag.indexCollection(col.id)
                                        statusMessage = L("تمت فهرسة \(count) مقطع بنجاح! جاهزة للإجابة.", "Indexed \(count) chunks! Ready to answer.")
                                    }
                                } label: {
                                    Label(L("فهرسة الآن (Index)", "Index Now"), systemImage: "sparkles")
                                }
                                .buttonStyle(StrongButton(tint: .duoGreen, text: .ground))
                                .disabled(col.documents.isEmpty || app.rag.isIndexing)
                            }

                            if let statusMessage {
                                Text(statusMessage).font(.caption).foregroundStyle(Color.duoGreen)
                            }
                        }

                        Panel {
                            Text(L("أو أضف ملاحظة نصية", "Or add a quick text note")).font(.subheadline.weight(.semibold))
                            TextField(L("العنوان", "Title"), text: $noteTitle)
                                .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                            TextEditor(text: $noteText)
                                .frame(minHeight: 75)
                                .padding(6)
                                .scrollContentBackground(.hidden)
                                .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                            Button(L("إضافة للمجموعة", "Add to Collection")) {
                                app.rag.addDocument(to: col.id, title: noteTitle, text: noteText)
                                noteTitle = ""; noteText = ""
                                statusMessage = L("تمت الإضافة — اضغط «فهرسة الآن» لتحديث الفهرس.", "Added — tap Index Now to update the index.")
                            }
                            .buttonStyle(QuietButton())
                            .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !col.documents.isEmpty {
                            Panel {
                                Text(L("الملفات داخل المجموعة", "Files in Collection")).font(.headline)
                                ForEach(col.documents) { doc in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(doc.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                            Text(L("\(doc.chunks.count) مقطع • \(doc.totalChars) حرف",
                                                   "\(doc.chunks.count) chunks • \(doc.totalChars) chars"))
                                                .font(.caption).foregroundStyle(Color.quiet)
                                        }
                                        Spacer()
                                        Button { app.rag.deleteDocument(doc.id, from: col.id) } label: {
                                            Image(systemName: "trash").foregroundStyle(Color.quiet)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(collection?.name ?? "KB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("تم", "Done")) { dismiss() } }
            }
            .sheet(isPresented: $picksFiles) {
                MultiRAGDocumentPicker { urls in
                    picksFiles = false
                    var added = 0
                    for url in urls {
                        if let text = try? DocumentReader.text(of: url) {
                            app.rag.addDocument(to: collectionID, title: url.lastPathComponent, text: text)
                            added += 1
                        }
                    }
                    if added > 0 {
                        Task {
                            let count = await app.rag.indexCollection(collectionID)
                            statusMessage = L("تم رفع \(added) ملف وفهرسة \(count) مقطع بنجاح!", "Uploaded \(added) file(s) & indexed \(count) chunks!")
                        }
                    }
                }
            }
        }
    }
}

private struct MultiRAGDocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .plainText, .text, .sourceCode, .json, .data], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.directoryURL = URL.documentsDirectory
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onPick([]) }
    }
}
