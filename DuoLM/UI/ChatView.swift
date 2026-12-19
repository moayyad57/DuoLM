import DuoCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

struct ChatView: View {
    var fullScreenChat: Binding<Bool>? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width
    @State private var showsHistory = false
    @State private var showsIntelligence = false
    @State private var showsBrowser = false
    @State private var showsVoiceMode = false
    @State private var showsKB = false
    @State private var showsStudio = false
    @State private var showsWebApps = false
    @State private var webApps = DuoWebAppStore.shared
    @State private var launchWebApp: DuoWebApp?

    var body: some View {
        VStack(spacing: 0) {
            header
            healthPill
            if app.settings.ragEnabled, !app.rag.activeCollections.isEmpty {
                activeKBPill
            }
            if app.settings.automationModeEnabled {
                automationBanner
            }
            if let readyApp = webApps.activeAppToOpen {
                createdAppBanner(readyApp)
            }
            if app.chat.messages.isEmpty && !app.isWorking { StartView() } else { transcript }
            Composer(showsVoiceMode: $showsVoiceMode, showsKB: $showsKB, showsStudio: $showsStudio, showsWebApps: $showsWebApps)
        }
        .environment(\.duoSplitViewActive, isInSplitView)
        .background(Color.ground)
        .sheet(isPresented: $showsHistory) { HistoryView() }
        .sheet(isPresented: $showsIntelligence) { IntelligenceHubView() }
        .sheet(isPresented: $showsBrowser) { BrowserHarnessView() }
        .sheet(isPresented: $showsVoiceMode) { VoiceModeSheet() }
        .sheet(isPresented: $showsKB) { RAGCollectionsSheet() }
        .sheet(isPresented: $showsStudio) { MultimodalStudioView() }
        .sheet(isPresented: $showsWebApps) { WebAppsStudioSheet() }
        .fullScreenCover(item: $launchWebApp) { DuoWebAppRunnerView(appItem: $0) }
        .onChange(of: webApps.fullScreenRequest?.slug) { _, _ in
            if let req = webApps.fullScreenRequest {
                launchWebApp = req
                webApps.fullScreenRequest = nil
            }
        }
    }

    private var isInSplitView: Bool {
        if let fullScreenChat { return !fullScreenChat.wrappedValue }
        return width == .regular
    }

    private func createdAppBanner(_ item: DuoWebApp) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "app.badge.fill").foregroundStyle(Color.duoGreen)
            Text(L("تطبيق جاهز: \(item.title)", "App ready: \(item.title)"))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button(L("تشغيل", "Open")) {
                if isInSplitView {
                    webApps.openLink(item.launchURL, preferSplitPane: true)
                } else {
                    launchWebApp = item
                }
            }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.duoGreen, in: Capsule())
                .foregroundStyle(.black)
            Button { webApps.activeAppToOpen = nil } label: {
                Image(systemName: "xmark").font(.caption2).foregroundStyle(Color.quiet)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.panel)
        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
    }

    private var activeKBPill: some View {
        let active = app.rag.activeCollections
        let label = active.count == 1 ? active[0].name : "\(active[0].name) +\(active.count - 1)"
        return Button { showsKB = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "books.vertical.fill")
                Text("KB: \(label)")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.duoGreen)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.panel, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
    }

    private var automationBanner: some View {
        HStack(spacing: 10) {
            DuoDot(size: 12, live: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("تحكم تلقائي — اضغط إيقاف لإيقافه", "Automation Running — Tap Stop"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                Text(app.automationStatusText.isEmpty
                     ? L("يفتح تطبيقات النظام عبر الروابط الأصلية (URL Schemes) والاختصارات.", "Opens native apps via URL schemes and Shortcuts.")
                     : app.automationStatusText)
                    .font(.caption2)
                    .foregroundStyle(Color.quiet)
                    .lineLimit(1)
            }
            Spacer()
            Button(L("إيقاف", "Stop")) {
                app.settings.automationModeEnabled = false
                app.stop()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.ground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.duoRed, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.panel)
        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
    }

    private var healthPill: some View {
        Button { showsIntelligence = true } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(app.monitor.isUnderPressure ? Color.duoRed : Color.duoGreen)
                    .frame(width: 6, height: 6)
                Text("RAM \(app.monitor.availableRAMMB)MB")
                Text("•").foregroundStyle(Color.hairline)
                Text(app.monitor.thermalLabel)
                Text("•").foregroundStyle(Color.hairline)
                Text("\(app.monitor.sessionTokensBurned) tok")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(app.monitor.isUnderPressure ? Color.duoRed : Color.quiet)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.panel, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
    }

    private var header: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                headerTool("clock", L("السجل", "History")) { showsHistory = true }
                    .accessibilityLabel(L("المحادثات السابقة", "Past chats"))
                Spacer()
                VStack(spacing: 2) {
                    Wordmark(height: 15)
                    status.font(.caption2).foregroundStyle(Color.quiet).lineLimit(1)
                }
                Spacer()
                headerTool("square.and.pencil", L("جديد", "New")) { app.newChat() }
                    .accessibilityLabel(L("محادثة جديدة", "New chat"))
            }
            HStack(spacing: 6) {
                if let fullScreenChat {
                    headerTool(
                        fullScreenChat.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        fullScreenChat.wrappedValue ? L("تقسيم", "Split") : L("توسيع", "Expand")
                    ) {
                        withAnimation(.snappy) { fullScreenChat.wrappedValue.toggle() }
                    }
                }
                headerTool("globe", L("بحث", "Search"), active: app.settings.webSearchEnabled) {
                    app.settings.webSearchEnabled.toggle()
                }
                headerTool("safari", L("متصفح", "Web")) {
                    showsBrowser = true
                }
                headerTool(
                    app.settings.automationModeEnabled ? "bolt.circle.fill" : "bolt.circle",
                    L("تحكم", "Auto"),
                    active: app.settings.automationModeEnabled
                ) {
                    app.settings.automationModeEnabled.toggle()
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private func headerTool(_ symbol: String, _ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: active ? .semibold : .regular))
                Text(label)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.duoGreen : Color.ink)
            .frame(minWidth: 50, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var status: some View {
        switch app.engineState {
        case .empty: Text(L("بدون نموذج", "No model"))
        case .loading(let name): Text(L("يحمّل \(name)", "Loading \(name)"))
        case .failed: Text(L("لم يُحمّل النموذج", "Model not loaded"))
        case .ready(let name):
            if let s = app.stats, s.writeSpeed > 0 {
                Text("\(name)  \(s.writeSpeed.formatted(.number.precision(.fractionLength(1)))) tok/s").monospacedDigit()
            } else { Text(name) }
        }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(app.chat.messages) { MessageRow(message: $0) }
                if app.isWorking { live }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    @ViewBuilder private var live: some View {
        if !app.liveThinking.isEmpty { ThinkingRow(text: app.liveThinking, open: app.liveText.isEmpty) }
        if !app.liveText.isEmpty { RichText(text: app.liveText) }
        TimelineView(.periodic(from: app.workStartedAt ?? Date(), by: 0.1)) { ctx in
            let elapsed = max(0, ctx.date.timeIntervalSince(app.workStartedAt ?? ctx.date))
            HStack(spacing: 10) {
                DuoDot(size: 18, live: true)
                if let call = app.liveTool {
                    Text(ToolCatalog.title(call.name)).font(.footnote.weight(.medium)).foregroundStyle(Color.ink)
                }
                Text(Self.formatElapsed(elapsed))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.quiet)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.panel, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("يعمل", "Working"))
    }

    private static func formatElapsed(_ t: TimeInterval) -> String {
        if t < 60 { return String(format: "%.1fs", t) }
        let m = Int(t) / 60
        let s = t - Double(m * 60)
        return String(format: "%d:%04.1f", m, s)
    }
}

private struct StartView: View {
    @Environment(AppModel.self) private var app
    private let ideas = [
        L("كم باقي من البطارية والمساحة؟", "How much battery and storage is left?"),
        L("اكتب برنامج بايثون في لينكس يطبع الأعداد الأولية تحت 100 وشغّله", "Write and run a Python script in Linux printing primes under 100"),
        L("سويلي لعبة tic tac toe تفاعلية", "Build me an interactive tic tac toe game"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Wordmark(height: 40).padding(.bottom, 20)
                if app.isReady {
                    ForEach(ideas, id: \.self) { idea in
                        Button { app.send(idea) } label: {
                            Text(idea).font(.callout).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                } else if case .loading = app.engineState {
                    HStack(spacing: 10) { DuoDot(size: 18, live: true); Text(L("يجهّز النموذج", "Getting the model ready")) }.foregroundStyle(Color.quiet)
                } else if case .failed(let why) = app.engineState {
                    Text(why).foregroundStyle(Color.quiet)
                } else {
                    Text(L("حمّل نموذجًا من صفحة النماذج، وبعدها كل شي يشتغل على جوالك بدون إنترنت.",
                           "Get a model on the Models page. After that everything runs on your phone, offline.")).foregroundStyle(Color.quiet)
                }
            }
            .padding(24)
            .padding(.top, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MessageRow: View {
    var message: ChatMessage
    @Environment(AppModel.self) private var app
    @State private var previewImage: UIImage?
    @State private var copiedWhole = false

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if let img = app.messageImages[message.id] {
                    Button { previewImage = img } label: {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 140, height: 140)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.hairline))
                    }
                    .buttonStyle(.plain)
                }
                if let name = message.attachmentName { Label(name, systemImage: "doc.text").font(.caption).foregroundStyle(Color.quiet) }
                Text(message.text)
                    .textSelection(.enabled)
                    .environment(\.layoutDirection, message.text.readsRightToLeft ? .rightToLeft : .leftToRight)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 18))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 44)
            .sheet(isPresented: Binding(get: { previewImage != nil }, set: { if !$0 { previewImage = nil } })) {
                if let previewImage { ImagePreviewSheet(image: previewImage) }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 10) {
                if !message.thinking.isEmpty { ThinkingRow(text: message.thinking, open: false) }
                if let img = app.messageImages[message.id] {
                    Button { previewImage = img } label: {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.hairline))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(L("حفظ بالألبوم", "Save to Photos"), systemImage: "square.and.arrow.down") {
                            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                        }
                    }
                }
                if !message.text.isEmpty {
                    RichText(text: message.text)
                    HStack(spacing: 14) {
                        Button {
                            UIPasteboard.general.string = message.text
                            withAnimation(.snappy) { copiedWhole = true }
                            Task {
                                try? await Task.sleep(for: .seconds(1.6))
                                withAnimation(.snappy) { copiedWhole = false }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedWhole ? "checkmark" : "doc.on.doc")
                                Text(copiedWhole ? L("تم النسخ", "Copied") : L("نسخ", "Copy"))
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(copiedWhole ? Color.duoGreen : Color.quiet)
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("نسخ الرسالة كاملة", "Copy full message"))

                        Button {
                            if app.voice.isSpeaking {
                                app.voice.stopSpeaking()
                            } else {
                                app.voice.speak(message.text, voiceID: app.settings.preferredVoiceID)
                            }
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(.caption)
                                .foregroundStyle(Color.quiet)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("استماع للرد", "Play reply"))
                        if let secs = app.messageDurations[message.id], secs > 0 {
                            Text(L("استغرق \(String(format: "%.1f", secs)) ث", "\(String(format: "%.1f", secs))s"))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.quiet)
                        }
                    }
                }
                ForEach(message.calls) { call in
                    Label(callText(call), systemImage: ToolCatalog.symbol(call.name)).font(.footnote.weight(.medium)).foregroundStyle(Color.quiet).lineLimit(2)
                }
            }
        case .tool: ToolRow(message: message)
        case .system: EmptyView()
        }
    }

    private func callText(_ call: ToolCall) -> String {
        let detail = call.string("command") ?? call.string("url") ?? call.string("path") ?? call.string("name") ?? call.string("title") ?? ""
        return ToolCatalog.title(call.name) + (detail.isEmpty ? "" : "  " + detail)
    }
}

private struct ToolRow: View {
    var message: ChatMessage
    @Environment(AppModel.self) private var app
    @State private var open: Bool

    init(message: ChatMessage) {
        self.message = message
        _open = State(initialValue: message.toolFailed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: message.toolFailed ? "exclamationmark.triangle" : "checkmark")
                    Text(message.toolFailed ? L("ما نجح", "Did not work") : L("تم", "Done"))
                    if let secs = app.toolDurations[message.id], secs > 0 {
                        Text("• \(String(format: "%.1f", secs))s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.quiet)
                    }
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                }
                .font(.footnote)
                .foregroundStyle(Color.quiet)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(message.text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ThinkingRow: View {
    var text: String
    @State private var open: Bool
    init(text: String, open: Bool) { self.text = text; _open = State(initialValue: open) }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines)).font(.footnote).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text(L("التفكير", "Thinking")).font(.footnote).foregroundStyle(Color.quiet) }
    }
}

/// Text with inline Markdown, native word-by-word selection handles, clickable `duoapp://` links,
/// and code blocks with 1-tap "Run as App" on HTML blocks.
struct RichText: View {
    var text: String
    @Environment(\.duoSplitViewActive) private var isSplitView
    @State private var launchApp: DuoWebApp?

    private var parts: [(code: Bool, lang: String, text: String)] {
        text.components(separatedBy: "```").enumerated().compactMap { i, part in
            if i % 2 == 0 {
                let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : (false, "", t)
            }
            let nl = part.firstIndex(of: "\n")
            let lang = nl.map { String(part[..<$0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
            let body = nl.map { String(part[part.index(after: $0)...]) } ?? part
            return (true, lang, body.trimmingCharacters(in: .newlines))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                if part.code {
                    let isHTML = part.lang == "html" || part.text.lowercased().contains("<!doctype html") || part.text.lowercased().contains("<html")
                    VStack(alignment: .trailing, spacing: 0) {
                        ScrollView(.horizontal) {
                            Text(part.text).font(.footnote.monospaced()).textSelection(.enabled).padding(12)
                        }
                        HStack(spacing: 6) {
                            if isHTML {
                                Button {
                                    if let app = try? DuoWebAppStore.shared.saveApp(name: "chat-app-\(Int(Date().timeIntervalSince1970) % 10000)", html: part.text) {
                                        if isSplitView {
                                            DuoWebAppStore.shared.openLink(app.launchURL, preferSplitPane: true)
                                        } else {
                                            launchApp = app
                                        }
                                    }
                                } label: {
                                    Label(L("تشغيل كتطبيق", "Run as App"), systemImage: "play.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(Color.duoGreen, in: Capsule())
                                        .foregroundStyle(.black)
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                            Button { UIPasteboard.general.string = part.text } label: { Image(systemName: "doc.on.doc").font(.caption).frame(width: 44, height: 36) }
                                .foregroundStyle(Color.quiet).accessibilityLabel(L("نسخ الكود", "Copy code"))
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                    .environment(\.layoutDirection, .leftToRight)
                } else {
                    SelectableMarkdownText(text: part.text, preferSplitPane: isSplitView)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .fullScreenCover(item: $launchApp) { DuoWebAppRunnerView(appItem: $0) }
    }
}

private struct DuoSplitViewActiveKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var duoSplitViewActive: Bool {
        get { self[DuoSplitViewActiveKey.self] }
        set { self[DuoSplitViewActiveKey.self] = newValue }
    }
}

/// Non-scrolling, self-sizing `UITextView` that gives authentic iOS word-by-word drag selection handles
/// and clickable `duoapp://` + `https://` links inside assistant replies.
private struct SelectableMarkdownText: UIViewRepresentable {
    let text: String
    let preferSplitPane: Bool

    func makeCoordinator() -> Coordinator { Coordinator(preferSplitPane: preferSplitPane) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.adjustsFontForContentSizeCategory = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.delegate = context.coordinator
        tv.linkTextAttributes = [
            .foregroundColor: UIColor(Color.duoGreen),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.preferSplitPane = preferSplitPane
        let rtl = text.readsRightToLeft
        if context.coordinator.lastText == text && context.coordinator.lastRTL == rtl { return }
        context.coordinator.lastText = text
        context.coordinator.lastRTL = rtl
        uiView.attributedText = Self.buildAttributed(text, rtl: rtl)
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width - 36
        guard width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    private static func buildAttributed(_ raw: String, rtl: Bool) -> NSAttributedString {
        let cleaned = raw
            .replacingOccurrences(of: "(?m)^#{1,6}\\s+(.+)$", with: "**$1**", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^(\\s*)[*-]\\s+", with: "$1\u{2022} ", options: .regularExpression)
        let attrStr: NSMutableAttributedString
        if let md = try? AttributedString(markdown: cleaned, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            attrStr = NSMutableAttributedString(md)
        } else {
            attrStr = NSMutableAttributedString(string: cleaned)
        }
        let full = NSRange(location: 0, length: attrStr.length)
        let baseFont = UIFont.preferredFont(forTextStyle: .body)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        paragraph.alignment = rtl ? .right : .left
        attrStr.addAttribute(.paragraphStyle, value: paragraph, range: full)
        attrStr.addAttribute(.foregroundColor, value: UIColor(Color.ink), range: full)
        // Preserve bold/italic/code traits from Markdown while ensuring readable body size.
        attrStr.enumerateAttribute(.font, in: full) { val, rng, _ in
            if let f = val as? UIFont {
                let traits = f.fontDescriptor.symbolicTraits
                if let desc = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                    attrStr.addAttribute(.font, value: UIFont(descriptor: desc, size: baseFont.pointSize), range: rng)
                } else {
                    attrStr.addAttribute(.font, value: baseFont, range: rng)
                }
            } else {
                attrStr.addAttribute(.font, value: baseFont, range: rng)
            }
        }
        // Auto-link any plain `duoapp://...` and `https://...` URLs inside the prose.
        let plain = attrStr.string
        if let rx = try? NSRegularExpression(pattern: #"(?:duoapp|https?)://[^\s\)\]\>،,;]+"#) {
            for m in rx.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                if let r = Range(m.range, in: plain) {
                    let s = String(plain[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".)]`\"'"))
                    if let u = URL(string: s) {
                        attrStr.addAttribute(.link, value: u, range: m.range)
                    }
                }
            }
        }
        return attrStr
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var preferSplitPane: Bool
        var lastText = ""
        var lastRTL = false

        init(preferSplitPane: Bool) { self.preferSplitPane = preferSplitPane }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content, url.scheme?.lowercased() == "duoapp" {
                return UIAction { _ in
                    Task { @MainActor in
                        _ = DuoWebAppStore.shared.openLink(url, preferSplitPane: self.preferSplitPane)
                    }
                }
            }
            return defaultAction
        }
    }
}

private struct Composer: View {
    @Binding var showsVoiceMode: Bool
    @Binding var showsKB: Bool
    @Binding var showsStudio: Bool
    @Binding var showsWebApps: Bool
    @Environment(AppModel.self) private var app
    @State private var picksMedia = false
    @State private var showMCP = false
    @State private var previewImage: UIImage?
    @State private var selectedMedia: PhotosPickerItem?
    @State private var isReadingAttachment = false
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = app
        VStack(alignment: .leading, spacing: 8) {
            if isReadingAttachment {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text(L("جاري قراءة المرفق…", "Reading attachment…")).font(.footnote).foregroundStyle(Color.quiet)
                }
            } else if let file = app.attachment {
                HStack(spacing: 8) {
                    if let thumb = app.attachmentImage {
                        Button { previewImage = thumb } label: {
                            Image(uiImage: thumb)
                                .resizable().scaledToFill()
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.hairline))
                        }
                        .buttonStyle(.plain)
                    }
                    Label(file.name, systemImage: app.attachmentImage == nil ? "doc.text" : "photo").font(.footnote).lineLimit(1)
                    Button { app.attachment = nil; app.attachmentImage = nil } label: { Image(systemName: "xmark").font(.caption).frame(width: 32, height: 32) }
                        .accessibilityLabel(L("إزالة الملف", "Remove file"))
                }
                .foregroundStyle(Color.quiet)
            }
            HStack(alignment: .bottom, spacing: 4) {
                Menu {
                    Button {
                        picksMedia = true
                    } label: {
                        Label(L("صورة أو فيديو من الاستديو", "Photo or Video"), systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        SystemDocumentPicker.shared.present(allowsMultiple: false) { urls in
                            guard let url = urls.first else { return }
                            Task { await handlePickedFile(url) }
                        }
                    } label: {
                        Label(L("ملف من الجهاز", "File from Device"), systemImage: "folder")
                    }
                    Button {
                        showsKB = true
                    } label: {
                        Label(L("قاعدة المعرفة (RAG / KB)", "Knowledge Base (RAG / KB)"), systemImage: "books.vertical.fill")
                    }
                    Button {
                        showsStudio = true
                    } label: {
                        Label(L("استوديو الصور والفيديو", "Image & Video Studio"), systemImage: "wand.and.stars")
                    }
                    Button {
                        showsWebApps = true
                    } label: {
                        Label(L("استوديو التطبيقات والمهارات (أوفلاين)", "Apps & Skills Studio (Offline)"), systemImage: "square.grid.2x2.fill")
                    }
                    Divider()
                    Button {
                        showMCP = true
                    } label: {
                        Label("GitHub (MCP)", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Button {
                        showMCP = true
                    } label: {
                        Label("Google Drive (MCP)", systemImage: "externaldrive.badge.icloud")
                    }
                } label: {
                    Image(systemName: "paperclip").frame(width: 40, height: 44)
                }
                .accessibilityLabel(L("إرفاق", "Attach"))

                TextField(app.voice.isListening ? (app.voice.heard.isEmpty ? L("أسمعك", "Listening") : app.voice.heard) : L("اكتب لـ DuoLM", "Message DuoLM"), text: $model.draftText, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.vertical, 11)
                if focused {
                    Button {
                        focused = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 34, height: 34)
                            .background(Color.raised, in: Circle())
                            .frame(width: 38, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("إخفاء لوحة المفاتيح", "Hide keyboard"))
                }
                if app.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !app.isWorking && !app.voice.isListening {
                    Button { showsVoiceMode = true } label: {
                        Image(systemName: "waveform")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 36, height: 36)
                            .background(Color.duoRed.opacity(0.9), in: Circle())
                            .frame(width: 40, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("الوضع الصوتي", "Voice Mode"))
                }
                mainButton
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 6)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 22))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .padding(.top, 4)
        .photosPicker(isPresented: $picksMedia, selection: $selectedMedia, matching: .any(of: [.images, .videos]))
        .onChange(of: selectedMedia) { _, item in
            guard let item else { return }
            Task { await handlePickedMedia(item) }
            selectedMedia = nil
        }
        .sheet(isPresented: $showMCP) {
            MCPIntegrationsView()
        }
        .sheet(isPresented: Binding(get: { previewImage != nil }, set: { if !$0 { previewImage = nil } })) {
            if let previewImage { ImagePreviewSheet(image: previewImage) }
        }
        .onChange(of: app.voice.problem) { _, problem in if let problem { app.problem = problem; app.voice.problem = nil } }
    }

    @MainActor
    private func handlePickedFile(_ url: URL) async {
        isReadingAttachment = true
        defer { isReadingAttachment = false }
        let raw = url.lastPathComponent
        let clean = raw.count > 9 && raw[raw.index(raw.startIndex, offsetBy: 8)] == "_"
            ? String(raw.dropFirst(9)) : raw
        do {
            let text = try await Task.detached(priority: .userInitiated) {
                try DocumentReader.text(of: url)
            }.value
            app.attachText(name: clean, text: text)
        } catch {
            app.problem = error.localizedDescription
        }
    }

    @MainActor
    private func handlePickedMedia(_ item: PhotosPickerItem) async {
        isReadingAttachment = true
        defer { isReadingAttachment = false }
        let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) })
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                app.problem = L("تعذّر قراءة الوسائط المختارة.", "Could not load the selected media.")
                return
            }
            if isVideo {
                let mb = String(format: "%.1f MB", Double(data.count) / (1024 * 1024))
                app.attachText(
                    name: L("فيديو من الاستديو", "Studio Video"),
                    text: L(
                        "أرفق المستخدم فيديو من الاستديو (الحجم: \(mb)). ملاحظة: النموذج الحالي نصي فقط ولا يعرض إطارات الفيديو مباشرةً.",
                        "The user attached a video from Photos (size: \(mb)). Note: the current model is text-only and cannot inspect video frames directly."
                    )
                )
            } else {
                guard let image = UIImage(data: data), let cgImage = image.cgImage else {
                    app.problem = L("تعذّر قراءة الصورة.", "Could not decode the image.")
                    return
                }
                let sizeText = "\(Int(image.size.width))×\(Int(image.size.height))"
                let recognized = Self.recognizeText(in: cgImage)
                if recognized.isEmpty {
                    app.attachText(
                        name: L("صورة (\(sizeText))", "Image (\(sizeText))"),
                        text: L(
                            "أرفق المستخدم صورة بحجم \(sizeText) بكسل. لم يُكتشف نص مقروء داخل الصورة.",
                            "The user attached an image (\(sizeText) px). No readable text was detected in the image."
                        ),
                        image: image
                    )
                } else {
                    app.attachText(
                        name: L("صورة (\(sizeText))", "Image (\(sizeText))"),
                        text: L(
                            "النص المستخرج من الصورة (\(sizeText)):\n\n\(recognized)",
                            "Text extracted from image (\(sizeText)):\n\n\(recognized)"
                        ),
                        image: image
                    )
                }
            }
        } catch {
            app.problem = error.localizedDescription
        }
    }

    private static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ar-SA", "en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder private var mainButton: some View {
        if app.isWorking {
            round("stop.fill", L("أوقف", "Stop"), .duoRed) { app.stop() }
        } else if app.voice.isListening {
            round("mic.fill", L("أوقف الاستماع", "Stop listening"), .duoRed) { app.voice.stopListening() }
        } else if app.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            round("mic", L("تكلّم", "Speak"), .raised, .ink) { Task { await app.voice.listen { app.send($0) } } }
        } else {
            round("arrow.up", L("أرسل", "Send"), .ink, .ground) { app.send(app.draftText); focused = false }
        }
    }

    private func round(_ symbol: String, _ label: String, _ fill: Color, _ mark: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(mark).frame(width: 36, height: 36).background(fill, in: Circle()).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(app.chats.chats) { chat in
                    Button { app.open(chat); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chat.title).lineLimit(1).foregroundStyle(Color.ink)
                            Text(chat.updated.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Color.quiet)
                        }
                    }
                    .swipeActions { Button(L("حذف", "Delete"), role: .destructive) { app.delete(chat) } }
                }
            }
            .overlay { if app.chats.chats.isEmpty { Text(L("ما فيه محادثات بعد", "No chats yet")).foregroundStyle(Color.quiet) } }
            .navigationTitle(L("المحادثات", "Chats"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("تم", "Done")) { dismiss() } } }
        }
    }
}

/// Full-screen preview sheet for attached image thumbnails.
struct ImagePreviewSheet: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            }
            .navigationTitle(L("معاينة الصورة", "Image Preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("إغلاق", "Close")) { dismiss() } }
            }
        }
    }
}
