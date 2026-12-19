import DuoCore
import os
import SwiftUI
import UniformTypeIdentifiers

enum ModelFitBadge {
    case comfortable, moderate, heavy

    var label: String {
        switch self {
        case .comfortable: L("مريح", "Light")
        case .moderate: L("متوسط", "Moderate")
        case .heavy: L("يرهق الجهاز", "Heavy")
        }
    }

    var color: Color {
        switch self {
        case .comfortable: Color.duoGreen
        case .moderate: Color.orange
        case .heavy: Color.duoRed
        }
    }

    static func forBytes(_ bytes: Int) -> ModelFitBadge {
        let free = Int(os_proc_available_memory())
        let sizeGB = Double(bytes) / 1_073_741_824.0
        if free > 1_000_000_000 {
            let ratio = Double(bytes) / Double(free)
            if ratio <= 0.48 && sizeGB <= 3.1 { return .comfortable }
            if ratio <= 0.72 && sizeGB <= 4.5 { return .moderate }
            return .heavy
        }
        if sizeGB <= 2.9 { return .comfortable }
        if sizeGB <= 4.3 { return .moderate }
        return .heavy
    }

    /// Best-effort estimate from a Hugging Face repo ID before fetching file sizes.
    static func forRepoName(_ name: String) -> ModelFitBadge? {
        let lower = name.lowercased()
        let heavyTokens = ["12b", "13b", "14b", "20b", "22b", "24b", "27b", "30b", "32b", "34b", "35b", "40b", "70b", "72b", "120b"]
        if heavyTokens.contains(where: { lower.contains($0) }) { return .heavy }
        let modTokens = ["7b", "8b", "9b", "10b", "11b"]
        if modTokens.contains(where: { lower.contains($0) }) { return .moderate }
        let lightTokens = ["0.5b", "0.6b", "1b", "1.5b", "1.7b", "2b", "3b", "4b"]
        if lightTokens.contains(where: { lower.contains($0) }) { return .comfortable }
        return nil
    }

    @ViewBuilder
    func pill() -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var showsFinder = false
    @State private var toDelete: LocalModel?

    var body: some View {
        @Bindable var library = app.library
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Button(L("من Hugging Face", "Hugging Face"), systemImage: "arrow.down.circle") { showsFinder = true }.buttonStyle(QuietButton())
                    Button(L("من الملفات", "Files"), systemImage: "folder") {
                        SystemDocumentPicker.shared.present(allowsMultiple: true) { urls in
                            guard !urls.isEmpty else { return }
                            Task { await app.library.importFiles(urls) }
                        }
                    }.buttonStyle(QuietButton())
                }
                if let name = app.library.importing {
                    HStack(spacing: 10) { DuoDot(live: true); Text(L("ينسخ \(name)", "Copying \(name)")).font(.footnote).foregroundStyle(Color.quiet) }
                }
                if case .failed(let why) = app.engineState { Text(why).font(.footnote).foregroundStyle(Color.duoRed) }
                ForEach(app.library.downloads) { DownloadRow(state: $0) }
                ForEach(app.library.models) { model in
                    ModelRow(model: model) { toDelete = model }
                }
                suggestions
                Text(L("المساحة الفاضية \(ModelLibrary.freeBytes.sizeText)", "\(ModelLibrary.freeBytes.sizeText) free")).font(.caption).foregroundStyle(Color.quiet)
            }
            .padding(16)
        }
        .background(Color.ground)
        .refreshable { await app.library.refresh() }
        .sheet(isPresented: $showsFinder) { FinderView() }
        .alert(L("تنبيه", "Notice"), isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button(L("حسنًا", "OK")) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .confirmationDialog(L("تحذف \(toDelete?.title ?? "")؟", "Delete \(toDelete?.title ?? "")?"), isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button(L("احذف النموذج", "Delete model"), role: .destructive) {
                guard let model = toDelete else { return }
                Task { if app.settings.modelID == model.id { await app.unload() }; app.library.delete(model) }
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        let have = Set(app.library.models.map(\.title)).union(app.library.downloads.map(\.remote.title))
        let left = SuggestedModel.all.filter { !have.contains($0.remote.title) }
        if !left.isEmpty {
            Text(L("مقترحة لذاكرة iPhone Duo", "Suggested for iPhone Duo's memory")).font(.headline).padding(.top, 10)
            ForEach(left) { item in
                Panel {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.remote.title).font(.body.weight(.medium))
                            Spacer()
                            ModelFitBadge.forBytes(item.remote.size).pill()
                        }
                        Text(L(item.noteAr, item.noteEn)).font(.footnote).foregroundStyle(Color.quiet)
                    }
                    Button(L("حمّل \(item.remote.size.sizeText)", "Download \(item.remote.size.sizeText)")) { Task { await app.library.download(item.remote) } }.buttonStyle(QuietButton())
                }
            }
        }
    }
}

private struct ModelRow: View {
    var model: LocalModel
    var delete: () -> Void
    @Environment(AppModel.self) private var app

    private var isCurrent: Bool { app.isReady && app.settings.modelID == model.id }

    var body: some View {
        Panel {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.title).font(.body.weight(.medium))
                        ModelFitBadge.forBytes(model.bytes).pill()
                    }
                    Text(details).font(.footnote).foregroundStyle(Color.quiet)
                }
                Spacer()
                Menu { Button(L("حذف", "Delete"), systemImage: "trash", role: .destructive, action: delete) } label: { Image(systemName: "ellipsis").frame(width: 44, height: 32) }
                    .foregroundStyle(Color.quiet).accessibilityLabel(L("خيارات", "Options"))
            }
            if isCurrent {
                HStack { DuoDot(size: 14); Text(L("يعمل الآن", "In use")).font(.footnote.weight(.medium)); Spacer(); Button(L("أغلقه", "Close")) { Task { await app.unload() } }.font(.footnote) }
            } else if case .loading(let name) = app.engineState, name == model.title {
                HStack(spacing: 10) { DuoDot(live: true); Text(L("يحمّل", "Loading")).font(.footnote).foregroundStyle(Color.quiet) }
            } else {
                Button(L("استخدمه", "Use")) { Task { await app.load(model) } }.buttonStyle(QuietButton())
            }
        }
    }

    private var details: String {
        guard let info = model.info else { return L("الملف غير سليم", "The file is damaged") }
        var parts = [model.bytes.sizeText, info.architecture]
        if isCurrent, let plan = app.plan {
            parts.append(L("سياق \(plan.contextTokens)", "context \(plan.contextTokens)"))
            if plan.verdict == .streamsExperts { parts.append(L("يقرأ من التخزين", "reads from storage")) }
        }
        return parts.joined(separator: ", ")
    }
}

private struct DownloadRow: View {
    var state: DownloadState
    @Environment(AppModel.self) private var app

    var body: some View {
        Panel {
            Text(state.remote.title).font(.body.weight(.medium))
            if let error = state.error {
                Text(error).font(.footnote).foregroundStyle(Color.duoRed)
                HStack {
                    Button(L("أعد المحاولة", "Try again")) { app.library.retry(state) }.buttonStyle(QuietButton())
                    Button(L("ألغِ", "Cancel")) { app.library.cancel(state) }.buttonStyle(QuietButton())
                }
            } else {
                ProgressView(value: state.fraction).tint(Color.duoRed)
                HStack {
                    Text(state.checking ? L("يتحقق من الملف", "Checking the file") : "\(state.received.sizeText) / \(state.remote.size.sizeText)").font(.footnote).monospacedDigit().foregroundStyle(Color.quiet)
                    Spacer()
                    Button(L("ألغِ", "Cancel")) { app.library.cancel(state) }.font(.footnote)
                }
            }
        }
    }
}

/// Search Hugging Face, or paste a link to any GGUF model.
private struct FinderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var hits: [HuggingFace.SearchHit] = []
    @State private var repo: String?
    @State private var versions: [RemoteModel] = []
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem { Text(problem).foregroundStyle(Color.duoRed) }
                if busy { DuoDot(size: 20, live: true) }
                if let repo {
                    Section(repo) {
                        ForEach(versions) { version in
                            Button { Task { await app.library.download(version) }; dismiss() } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(version.title).foregroundStyle(Color.ink)
                                        Text(version.size.sizeText).font(.caption).foregroundStyle(Color.quiet).monospacedDigit()
                                    }
                                    Spacer()
                                    ModelFitBadge.forBytes(version.size).pill()
                                }
                            }
                        }
                    }
                } else {
                    ForEach(hits) { hit in
                        Button { Task { await open(hit.id, file: nil) } } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.id).foregroundStyle(Color.ink)
                                    Text(L("\((hit.downloads ?? 0).formatted()) تنزيل", "\((hit.downloads ?? 0).formatted()) downloads")).font(.caption).foregroundStyle(Color.quiet)
                                }
                                Spacer()
                                if let badge = ModelFitBadge.forRepoName(hit.id) {
                                    badge.pill()
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: L("ابحث أو الصق رابط النموذج", "Search, or paste a model link"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search) { Task { await find() } }
            .navigationTitle("Hugging Face")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("إغلاق", "Close")) { dismiss() } }
                if repo != nil { ToolbarItem(placement: .primaryAction) { Button(L("النتائج", "Results")) { repo = nil; versions = [] } } }
            }
            .overlay {
                if hits.isEmpty, repo == nil, !busy, problem == nil {
                    Text(L("يشغّل DuoLM نماذج GGUF.", "DuoLM runs GGUF models.")).foregroundStyle(Color.quiet)
                }
            }
        }
    }

    private func find() async {
        if let target = HuggingFace.parse(text) { await open(target.repo, file: target.file); return }
        await attempt { hits = try await app.library.search(text); repo = nil; if hits.isEmpty { problem = L("ما فيه نتائج بصيغة GGUF.", "No GGUF results.") } }
    }

    private func open(_ name: String, file: String?) async {
        await attempt {
            var found = try await app.library.versions(of: name)
            if let file { // a link to one file, or a version name such as Q4_K_M
                let exact = found.filter { $0.files.contains { $0.path == file } || $0.title.localizedCaseInsensitiveContains(file) }
                if !exact.isEmpty { found = exact }
            }
            if found.isEmpty { throw SimpleError(L("المستودع ما فيه ملفات GGUF. ابحث عن نفس الاسم مع كلمة GGUF.", "This repository has no GGUF files. Search for the same name with the word GGUF.")) }
            versions = found
            repo = name
        }
    }

    private func attempt(_ action: () async throws -> Void) async {
        busy = true; problem = nil
        do { try await action() } catch { problem = error.localizedDescription }
        busy = false
    }
}
