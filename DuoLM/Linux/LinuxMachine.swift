import DuoCore
import Foundation
import Observation
import UIKit
import WebKit

/// The mini Linux: Alpine on an emulated PC (v86) inside a web view. WebKit may compile code at run time and the app itself may not,
/// which is why it lives there. It cannot see the phone's files or other apps; what crosses over goes through this class.
@MainActor @Observable
final class LinuxMachine: NSObject {
    enum State: Equatable { case off, starting, ready, stopped(String) }
    private(set) var state = State.off
    private(set) var lastSave: Date?
    private(set) var isPaused = false
    private(set) var isRunningCommand = false
    var backendLogs: [String] = []
    var exposedAddress: String? { network.exposedPort.map { "http://\(NetworkAddress.bestLAN ?? "172.20.10.1"):\($0)" } }

    @ObservationIgnored private var web: WKWebView?
    @ObservationIgnored private var jobs: [String: CheckedContinuation<ToolResult, Never>] = [:]
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var incoming: [String: Data] = [:]
    @ObservationIgnored private var memoryMB = 256
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var idlePauseTask: Task<Void, Never>?
    private let network = WispNetwork()

    nonisolated static let stateFile = URL.applicationSupportDirectory.appending(path: "linux-state.tar.gz")
    nonisolated static let shareFolder = URL.documentsDirectory.appending(path: "Linux", directoryHint: .isDirectory)

    func start(memoryMB: Int) {
        guard state != .starting, state != .ready else { return }
        self.memoryMB = memoryMB
        state = .starting
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(LinuxFiles(), forURLScheme: LinuxFiles.scheme)
        config.userContentController.add(WeakHandler(self), name: "duo")
        config.preferences.inactiveSchedulingPolicy = .none
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 420), configuration: config)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web?.removeFromSuperview()
        web = view
        park()
        network.send = { [weak self] frame, done in self?.deliver(frame, done) }
        view.load(URLRequest(url: URL(string: "\(LinuxFiles.scheme)://app/linux.html")!))
    }

    func stop(_ reason: String = "") {
        web?.removeFromSuperview()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web = nil
        network.closeAll()
        state = reason.isEmpty ? .off : .stopped(reason)
        isPaused = false
        isRunningCommand = false
        idlePauseTask?.cancel()
        for job in jobs.values { job.resume(returning: ToolResult(L("لينكس توقف.", "Linux stopped."), failed: true)) }
        jobs = [:]
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible {
            idlePauseTask?.cancel()
            if state == .ready && isPaused { resume() }
        } else {
            scheduleIdlePause()
        }
    }

    func pause() {
        guard state == .ready, !isPaused, jobs.isEmpty else { return }
        call("await Duo.pause()")
    }

    func resume() {
        idlePauseTask?.cancel()
        guard state == .ready, isPaused else { return }
        call("await Duo.resume()")
    }

    private func scheduleIdlePause() {
        idlePauseTask?.cancel()
        guard state == .ready, !isVisible, jobs.isEmpty, network.exposedPort == nil else { return }
        idlePauseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.pause()
        }
    }

    func eraseAndRestart() {
        stop()
        try? FileManager.default.removeItem(at: Self.stateFile)
        start(memoryMB: memoryMB)
    }

    // MARK: Showing it

    func show(in container: UIView) {
        isVisible = true
        idlePauseTask?.cancel()
        if state == .ready && isPaused { resume() }
        guard let web, web.superview !== container else { return }
        web.frame = container.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.alpha = 1
        container.addSubview(web)
    }

    /// A web view outside every window is put to sleep, so while no terminal is on screen it waits in a corner of the window, unseen.
    func park() {
        isVisible = false
        scheduleIdlePause()
        guard let web, let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return }
        web.autoresizingMask = []
        web.alpha = 0.01
        web.isUserInteractionEnabled = true
        window.insertSubview(web, at: 0)
        call("Duo.blur()")
    }

    func type(_ text: String) { call("Duo.type(text)", ["text": text]) }
    func fontSize(_ size: Int) { call("Duo.fontSize(size)", ["size": size]) }

    /// Records a backend step (WebApp Studio, SQLite3, LAN Hotspot server) and echoes it live in the Linux terminal when booted.
    func logActivity(_ tag: String, _ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        let entry = "[\(tag)] \(message)"
        backendLogs.insert("[\(stamp)] \(entry)", at: 0)
        if backendLogs.count > 40 { backendLogs.removeLast() }
        if state == .ready {
            let ansiTag: String
            switch tag {
            case "studio": ansiTag = "\u{1B}[32m[studio]\u{1B}[0m"
            case "sqlite": ansiTag = "\u{1B}[34m[sqlite]\u{1B}[0m"
            case "server": ansiTag = "\u{1B}[35m[server]\u{1B}[0m"
            default: ansiTag = "\u{1B}[36m[\(tag)]\u{1B}[0m"
            }
            call("Duo.log(text)", ["text": "\(ansiTag) \(message)"])
        }
    }

    /// Replays backend log entries silently into `/root/webapps/<slug>/index.html` only if Linux is already running and warm.
    func mirrorWebAppIfReady(slug: String, html: String) {
        guard state == .ready, !isPaused else { return }
        Task {
            _ = await write(path: "/root/webapps/\(slug)/index.html", text: html)
        }
    }

    private func call(_ script: String, _ arguments: [String: Any] = [:], done: (() -> Void)? = nil) {
        guard let web else { done?(); return }
        web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { _ in done?() }
    }

    // MARK: Commands

    private func untilReady() async -> Bool {
        if state == .off { start(memoryMB: memoryMB) }
        if state == .starting { await withCheckedContinuation { waiting.append($0) } }
        return state == .ready
    }

    /// Fixes common LLM command slips (e.g. `root/app.py` -> `python3 /root/app.py`)
    /// so offline Python scripts succeed cleanly on the first try.
    private static func normalizeCommand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return raw }
        if trimmed.hasPrefix("root/") {
            let fixed = "/" + trimmed
            if fixed.split(separator: " ").first?.hasSuffix(".py") == true {
                return "python3 " + fixed
            }
            return fixed
        }
        if let first = trimmed.split(separator: " ").first,
           first.hasPrefix("/root/"), first.hasSuffix(".py") {
            return "python3 " + trimmed
        }
        return raw
    }

    /// Runs a shell script and returns what it printed. Starts Linux first if needed.
    func run(_ script: String, seconds: Int = 120) async -> ToolResult {
        let clean = Self.normalizeCommand(script)
        let lower = clean.lowercased()
        if lower.hasPrefix("uvicorn ") || lower.hasPrefix("next ") || lower.hasPrefix("npx create-next-app") || lower.hasPrefix("npm create svelte") {
            return ToolResult(L(
                "تنبيه الكفاءة: خوادم Node.js/Next.js/SvelteKit/uvicorn ثقيلة على محاكي x86 32-bit وتسبب حرارة عالية ولا تعمل بدون نت. استخدم أداة `create_web_app` (مع `duo-ui.css` و`duo-icons.js` و`duo-charts.js` و`duo-reactive.js` و`DuoTS` و`DuoSQL` SQLite) لتشغيل تطبيق ويب أو داشبورد فوراً بدون نت وبدون حرارة، أو استخدم `python3 -m http.server` داخل لينكس.",
                "Efficiency note: Node.js/Next.js/SvelteKit/uvicorn are too heavy for 32-bit x86 emulation and overheat the device offline. Use `create_web_app` (with `duo-ui.css`, `duo-icons.js`, `duo-charts.js`, `duo-reactive.js`, `DuoTS`, and native `DuoSQL` SQLite) for instant zero-heat offline apps/dashboards, or `python3 -m http.server` inside Linux."
            ), failed: true)
        }
        guard await untilReady() else { return ToolResult(L("لينكس ما اشتغل.", "Linux did not start."), failed: true) }
        idlePauseTask?.cancel()
        if isPaused { resume() }
        let id = UUID().uuidString.lowercased()
        isRunningCommand = true
        Task { [weak self] in // a safety net, in case the machine itself hangs
            try? await Task.sleep(for: .seconds(seconds + 20))
            if let job = self?.jobs.removeValue(forKey: id) {
                self?.isRunningCommand = !(self?.jobs.isEmpty ?? true)
                job.resume(returning: ToolResult("Timed out.", failed: true))
                self?.scheduleIdlePause()
            }
        }
        return await withCheckedContinuation { c in
            jobs[id] = c
            call("Duo.run(id, script, limit)", ["id": id, "script": Data(clean.utf8).base64EncodedString(), "limit": seconds])
        }
    }

    func write(path: String, text: String) async -> ToolResult {
        await put(Data(text.utf8), at: path)
    }

    func put(_ data: Data, at path: String) async -> ToolResult {
        guard await untilReady() else { return ToolResult(L("لينكس ما اشتغل.", "Linux did not start."), failed: true) }
        let name = "put-" + UUID().uuidString.lowercased()
        await withCheckedContinuation { c in
            call("await Duo.put(name, data)", ["name": name, "data": data.base64EncodedString()]) { c.resume() }
        }
        let target = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return await run("mkdir -p \"$(dirname -- \(target))\" && mv /mnt/phone/\(name) \(target) && echo written: \(target)", seconds: 60)
    }

    func save() async { if state == .ready { _ = await run("duo-save", seconds: 90) } }

    private func deliver(_ frame: Data, _ done: @escaping @Sendable () -> Void) {
        call("Duo.wisp(frame)", ["frame": frame.base64EncodedString()]) { done() }
    }

    // MARK: Messages from the page

    fileprivate func received(_ body: [String: Any]) {
        switch body["t"] as? String {
        case "page": call("Duo.start(memory)", ["memory": memoryMB])
        case "ready":
            state = .ready
            isPaused = false
            waiting.forEach { $0.resume() }
            waiting = []
            scheduleIdlePause()
        case "paused":
            isPaused = (body["on"] as? Bool) ?? false
        case "wisp":
            if let text = body["data"] as? String, let data = Data(base64Encoded: text), let frame = WispFrame(data) { network.receive(frame) }
        case "job":
            guard let id = body["id"] as? String, let job = jobs.removeValue(forKey: id) else { return }
            isRunningCommand = !jobs.isEmpty
            let code = (body["rc"] as? NSNumber)?.intValue ?? -1
            let output = (body["out"] as? String).flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
            job.resume(returning: ToolResult(code == 0 ? (output.isEmpty ? "(no output)" : output) : "exit code \(code)\n\(output)", failed: code != 0))
            scheduleIdlePause()
        case "file": receivedFile(body)
        default: break
        }
    }

    private func receivedFile(_ body: [String: Any]) {
        guard let kind = body["kind"] as? String, let name = body["name"] as? String, let text = body["data"] as? String, let data = Data(base64Encoded: text),
              let part = (body["part"] as? NSNumber)?.intValue, let parts = (body["parts"] as? NSNumber)?.intValue else { return }
        if part == 0 { incoming[kind] = Data() }
        incoming[kind]?.append(data)
        guard part == parts - 1, let whole = incoming.removeValue(forKey: kind) else { return }
        if kind == "state" {
            try? whole.write(to: Self.stateFile, options: .atomic)
            lastSave = Date()
        } else {
            try? FileManager.default.createDirectory(at: Self.shareFolder, withIntermediateDirectories: true)
            let safe = name.replacingOccurrences(of: "share-", with: "").replacingOccurrences(of: "/", with: "_")
            try? whole.write(to: Self.shareFolder.appending(path: safe.hasPrefix(".") ? "_" + safe : safe), options: .atomic)
        }
    }
}

extension LinuxMachine: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        stop(L("أوقفه iOS، غالبًا بسبب الذاكرة.", "iOS stopped it, most likely to free memory."))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.scheme == LinuxFiles.scheme ? .allow : .cancel
    }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var machine: LinuxMachine?
    init(_ machine: LinuxMachine) { self.machine = machine }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { machine?.received(body) }
    }
}

/// Serves the page's own files from the app, and the saved changes from private storage. Nothing else.
private final class LinuxFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "duolm"
    private static let types = ["html": "text/html", "js": "text/javascript", "css": "text/css", "wasm": "application/wasm"]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let name = url.lastPathComponent
        let file = name == "state.tar.gz" ? LinuxMachine.stateFile
            : Bundle.main.resourceURL!.appending(path: "Linux").appending(path: name)
        let data = try? Data(contentsOf: file, options: .mappedIfSafe)
        let headers = ["Content-Type": Self.types[url.pathExtension] ?? "application/octet-stream", "Content-Length": "\(data?.count ?? 0)"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
