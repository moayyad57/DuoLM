import Observation
import SwiftUI
import UIKit
import Vision
import WebKit

/// In-app Agentic Browser Harness controller for Vision & Agent control.
/// Supports navigation, DOM element tagging (`data-duolm-ref`), screenshot capture,
/// on-device OCR extraction, and scripted click/type/scroll actions.
@MainActor @Observable
final class BrowserHarnessController {
    var urlText = "http://127.0.0.1:8090"
    var currentTitle = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false

    var lastSnapshotImage: UIImage?
    var lastOCRText = ""
    var lastDOMSummary = ""
    var actionLog: [String] = []

    @ObservationIgnored weak var webView: WKWebView?

    func navigate(_ raw: String? = nil) {
        var target = (raw ?? urlText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        if !target.contains("://") {
            if target.hasPrefix("127.0.0.1") || target.hasPrefix("localhost") {
                target = "http://" + target
            } else {
                target = "https://" + target
            }
        }
        guard let url = URL(string: target) else { return }
        urlText = target
        webView?.load(URLRequest(url: url))
        log("NAVIGATE → \(target)")
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    func captureSnapshotAndOCR() async {
        guard let webView else { return }
        do {
            let config = WKSnapshotConfiguration()
            let image = try await webView.takeSnapshot(configuration: config)
            lastSnapshotImage = image
            if let cg = image.cgImage {
                let text = Self.recognizeText(in: cg)
                lastOCRText = text
            }
            log("SCREENSHOT captured (\(Int(image.size.width))×\(Int(image.size.height))) • OCR chars: \(lastOCRText.count)")
        } catch {
            log("SCREENSHOT error: \(error.localizedDescription)")
        }
    }

    func extractDOMSnapshot() async {
        guard let webView else { return }
        let js = """
        (function() {
          const items = [];
          let i = 1;
          document.querySelectorAll('a, button, input, textarea, select, [role="button"]').forEach(el => {
            const rect = el.getBoundingClientRect();
            if (rect.width < 2 || rect.height < 2) return;
            const ref = 'e' + i++;
            el.setAttribute('data-duolm-ref', ref);
            const tag = el.tagName.toLowerCase();
            const label = (el.innerText || el.value || el.placeholder || el.getAttribute('aria-label') || el.getAttribute('href') || '').trim().slice(0, 60);
            if (i <= 40) items.push(`[${ref}] <${tag}> ${label}`);
          });
          const bodyText = (document.body ? document.body.innerText : '').replace(/\\s+/g, ' ').trim().slice(0, 1200);
          return JSON.stringify({ title: document.title, count: i - 1, items, bodyText });
        })();
        """
        do {
            let raw = try await webView.evaluateJavaScript(js) as? String ?? ""
            guard let data = raw.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                lastDOMSummary = raw
                return
            }
            let title = obj["title"] as? String ?? ""
            let items = obj["items"] as? [String] ?? []
            let bodyText = obj["bodyText"] as? String ?? ""
            let count = obj["count"] as? Int ?? items.count
            currentTitle = title
            lastDOMSummary = "Title: \(title)\nInteractive elements (\(count)):\n"
                + items.joined(separator: "\n")
                + (bodyText.isEmpty ? "" : "\n\nVisible text:\n\(bodyText)")
            log("DOM snapshot • \(count) interactive elements")
        } catch {
            log("DOM error: \(error.localizedDescription)")
        }
    }

    func clickElement(ref: String) async {
        guard let webView else { return }
        let safe = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.isEmpty else { return }
        let js = """
        (function() {
          const el = document.querySelector('[data-duolm-ref="\(safe)"]');
          if (!el) return 'NOT_FOUND';
          el.scrollIntoView({block:'center'});
          el.click();
          return 'CLICKED';
        })();
        """
        let result = (try? await webView.evaluateJavaScript(js) as? String) ?? "ERROR"
        log("CLICK [\(safe)] → \(result)")
    }

    func typeIntoElement(ref: String, text: String) async {
        guard let webView else { return }
        let safeRef = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (function() {
          const el = document.querySelector('[data-duolm-ref="\(safeRef)"]');
          if (!el) return 'NOT_FOUND';
          el.focus();
          el.value = '\(escaped)';
          el.dispatchEvent(new Event('input', {bubbles:true}));
          el.dispatchEvent(new Event('change', {bubbles:true}));
          return 'TYPED';
        })();
        """
        let result = (try? await webView.evaluateJavaScript(js) as? String) ?? "ERROR"
        log("TYPE [\(safeRef)] '\(text)' → \(result)")
    }

    func scroll(down: Bool) async {
        guard let webView else { return }
        let delta = down ? 420 : -420
        _ = try? await webView.evaluateJavaScript("window.scrollBy({top: \(delta), behavior: 'smooth'});")
        log("SCROLL \(down ? "DOWN" : "UP")")
    }

    func combinedContextForAgent() -> String {
        var parts: [String] = ["URL: \(urlText)"]
        if !lastDOMSummary.isEmpty { parts.append(lastDOMSummary) }
        if !lastOCRText.isEmpty { parts.append("OCR Text:\n\(lastOCRText)") }
        return parts.joined(separator: "\n\n")
    }

    private func log(_ entry: String) {
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        actionLog.insert("[\(stamp)] \(entry)", at: 0)
        if actionLog.count > 30 { actionLog.removeLast() }
    }

    private static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ar-SA", "en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct BrowserHarnessView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var harness = BrowserHarnessController()
    @State private var showInspector = false
    @State private var targetRef = "e1"
    @State private var inputText = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                addressBar
                quickBar
                HarnessWebView(controller: harness)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if harness.isLoading { ProgressView().progressViewStyle(.linear).tint(Color.duoGreen) }
                    }
                if showInspector {
                    inspectorPanel
                }
                agentToolbar
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(L("متصفح الوكيل (Browser Harness)", "Agent Browser Harness"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("إغلاق", "Close")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(showInspector ? L("إخفاء", "Hide") : L("فحص", "Inspect")) {
                        withAnimation(.snappy) { showInspector.toggle() }
                    }
                }
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 6) {
            Button { harness.goBack() } label: { Image(systemName: "chevron.backward").frame(width: 32, height: 34) }
                .disabled(!harness.canGoBack)
            Button { harness.goForward() } label: { Image(systemName: "chevron.forward").frame(width: 32, height: 34) }
                .disabled(!harness.canGoForward)
            TextField("http://127.0.0.1:8090", text: $harness.urlText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .environment(\.layoutDirection, .leftToRight)
                .onSubmit { harness.navigate() }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
            Button { harness.reload() } label: { Image(systemName: "arrow.clockwise").frame(width: 32, height: 34) }
        }
        .font(.footnote)
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.panel)
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                quickPill("Linux :8090") { harness.navigate("http://127.0.0.1:8090") }
                quickPill("API :8080") { harness.navigate("http://127.0.0.1:8080/v1/models") }
                quickPill("Example") { harness.navigate("https://example.com") }
                quickPill(L("تحديث", "Reload")) { harness.reload() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color.ground)
    }

    private func quickPill(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.panel, in: Capsule())
            .buttonStyle(.plain)
    }

    private var agentToolbar: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    await harness.captureSnapshotAndOCR()
                    await harness.extractDOMSnapshot()
                    showInspector = true
                }
            } label: {
                Label(L("لقطة + DOM", "Snap + DOM"), systemImage: "camera.viewfinder")
            }
            .buttonStyle(QuietButton())

            Button {
                Task {
                    if harness.lastDOMSummary.isEmpty { await harness.extractDOMSnapshot() }
                    app.attachText(name: L("لقطة متصفح", "Browser Snapshot"), text: harness.combinedContextForAgent())
                    dismiss()
                }
            } label: {
                Label(L("أرسل للمحادثة", "Send to Chat"), systemImage: "paperplane.fill")
            }
            .buttonStyle(QuietButton())

            Spacer()
            Button { Task { await harness.scroll(down: false) } } label: { Image(systemName: "arrow.up").frame(width: 34, height: 34) }
            Button { Task { await harness.scroll(down: true) } } label: { Image(systemName: "arrow.down").frame(width: 34, height: 34) }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.panel)
    }

    private var inspectorPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("e1", text: $targetRef)
                        .frame(width: 56)
                        .padding(8)
                        .background(Color.raised, in: RoundedRectangle(cornerRadius: 8))
                        .font(.caption.monospaced())
                        .environment(\.layoutDirection, .leftToRight)
                    Button(L("نقر", "Click")) { Task { await harness.clickElement(ref: targetRef) } }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Color.ink, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(Color.ground)
                    TextField(L("نص للكتابة…", "Text to type…"), text: $inputText)
                        .padding(8)
                        .background(Color.raised, in: RoundedRectangle(cornerRadius: 8))
                        .font(.caption)
                    Button(L("إدخال", "Type")) { Task { await harness.typeIntoElement(ref: targetRef, text: inputText) } }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Color.duoGreen, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(Color.ground)
                }

                if let img = harness.lastSnapshotImage {
                    HStack(spacing: 10) {
                        Image(uiImage: img)
                            .resizable().scaledToFit()
                            .frame(height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.hairline))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("آخر لقطة للرؤية (Vision)", "Latest Vision Snapshot")).font(.caption.weight(.semibold))
                            Text(L("\(harness.lastOCRText.count) حرف OCR مستخرج", "\(harness.lastOCRText.count) OCR chars extracted"))
                                .font(.caption2).foregroundStyle(Color.quiet)
                        }
                    }
                }

                if !harness.lastDOMSummary.isEmpty {
                    Text(harness.lastDOMSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.quiet)
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !harness.actionLog.isEmpty {
                    Divider()
                    ForEach(harness.actionLog.prefix(6), id: \.self) { line in
                        Text(line).font(.caption2.monospaced()).foregroundStyle(Color.quiet)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
            }
            .padding(12)
        }
        .frame(maxHeight: 230)
        .background(Color.panel)
        .overlay(alignment: .top) { Color.hairline.frame(height: 1) }
    }
}

private struct HarnessWebView: UIViewRepresentable {
    var controller: BrowserHarnessController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.navigationDelegate = context.coordinator
        controller.webView = webView
        if let url = URL(string: controller.urlText) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let controller: BrowserHarnessController
        init(controller: BrowserHarnessController) { self.controller = controller }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                controller.isLoading = true
                controller.canGoBack = webView.canGoBack
                controller.canGoForward = webView.canGoForward
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                controller.isLoading = false
                controller.canGoBack = webView.canGoBack
                controller.canGoForward = webView.canGoForward
                if let url = webView.url?.absoluteString { controller.urlText = url }
                controller.currentTitle = webView.title ?? ""
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in controller.isLoading = false }
        }
    }
}
