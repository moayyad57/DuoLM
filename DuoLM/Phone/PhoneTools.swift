import AVFoundation
import DuoCore
import EventKit
import Foundation
import UIKit
import UserNotifications

/// What the agent may do. An iPhone app cannot tap through other apps, so reaching them goes through the doors iOS has:
/// Shortcuts (which can do nearly anything the person has set up), calendar, reminders, links and notifications.
enum ToolCatalog {
    static let all: [ToolSpec] = [
        ToolSpec("linux", "Run a shell script in the built-in Alpine 3.22 Linux (root; PRE-INSTALLED OFFLINE: python3 3.12, python, Flask, Jinja2, Requests, PyYAML, pytest, sqlite3 3.49, jq 1.8, bash 5.2, nano). Always run Python with full path: `python3 /root/file.py`.",
                 [.init("command", "string", "The script"), .init("seconds", "integer", "Time limit, up to 600. Default 120", required: false)], risk: .sandbox),
        ToolSpec("write_file", "Write a text file inside the built-in Linux.",
                 [.init("path", "string", "Absolute path, for example /root/app.py"), .init("text", "string", "The whole content")], risk: .sandbox),
        ToolSpec("create_web_app", "Create an instant, zero-heat, 100% offline DARK web app/dashboard/game running natively on iPhone ARM64. ALWAYS use local /_duo/duo-ui.css, /_duo/duo-icons.js, /_duo/duo-charts.js, /_duo/duo-db.js, /_duo/duo-reactive.js, /_duo/duo-motion.js (NEVER https://cdn... or white inline backgrounds!).",
                 [.init("name", "string", "Short app slug, e.g. sales-dashboard"), .init("html", "string", "Complete HTML document"), .init("css", "string", "Optional extra CSS", required: false), .init("js", "string", "Optional extra JS", required: false)], risk: .sandbox),
        ToolSpec("sql_query", "Run a SQL query (CREATE TABLE, INSERT, SELECT, UPDATE, DELETE) on the native ARM64 offline SQLite3 database (Documents/DuoLM/WebApps/app.sqlite). Zero x86 emulation, instant & cool.",
                 [.init("sql", "string", "SQL statement")], risk: .sandbox),
        ToolSpec("fetch_web_library", "When internet is available, download & cache a pro UI/chart/icon/animation library locally to /_cache/ so generated apps look best and keep working OFFLINE forever. Pass 'all', 'chartjs', 'lucide', 'tailwind', 'alpine', 'animate', 'confetti', or a trusted jsDelivr/unpkg/cdnjs URL.",
                 [.init("name", "string", "Pack name or trusted HTTPS CDN URL")], risk: .reads),
        ToolSpec("get_skill", "Read DuoLM's offline dark UI/animation/game/DB/online_assets skill guide & exact APIs before building. Pass 'all', 'dashboard', 'game_xo', 'motion_animations', 'online_assets', 'icons', 'sqlite', 'reactive_ts', or 'python_linux'.",
                 [.init("name", "string", "Skill id or 'all'")], risk: .reads),
        ToolSpec("web_page", "Open a public web page and return its text.", [.init("url", "string", "Full https address")], risk: .reads),
        ToolSpec("device_status", "Date, time, battery, storage, temperature state and network address of this phone.", risk: .reads),
        ToolSpec("calendar_events", "List the person's calendar events.", [.init("days", "integer", "How many days ahead, 1 to 60")], risk: .reads),
        ToolSpec("clipboard_read", "Read the text on the clipboard.", risk: .reads),
        ToolSpec("clipboard_write", "Put text on the clipboard.", [.init("text", "string", "The text")], risk: .acts),
        ToolSpec("add_event", "Add an event to the calendar.",
                 [.init("title", "string", "Title"), .init("start", "string", "Local start time as YYYY-MM-DDTHH:MM"),
                  .init("minutes", "integer", "Length. Default 60", required: false), .init("notes", "string", "Notes", required: false)], risk: .acts),
        ToolSpec("add_reminder", "Add a reminder to the Reminders app.",
                 [.init("title", "string", "Title"), .init("due", "string", "Local time as YYYY-MM-DDTHH:MM", required: false)], risk: .acts),
        ToolSpec("notify", "Show a notification on this phone, now or later.",
                 [.init("text", "string", "The message"), .init("minutes", "number", "Minutes from now. Default 0", required: false)], risk: .acts),
        ToolSpec("run_shortcut", "Run one of the person's shortcuts by its exact name and return its result. The way to control other apps and system settings.",
                 [.init("name", "string", "The shortcut's exact name"), .init("input", "string", "Text to give it", required: false)], risk: .acts),
        ToolSpec("open_link", "Open a web link or an app link (such as maps:// or tel:) on the phone.", [.init("url", "string", "The link")], risk: .acts),
        ToolSpec("flashlight", "Turn the flashlight on or off.", [.init("on", "boolean", "true or false")], risk: .acts),
        ToolSpec("brightness", "Set the screen brightness.", [.init("percent", "integer", "0 to 100")], risk: .acts),
    ]

    /// Tools that bring the person's private information into the conversation.
    static let privateReads: Set<String> = ["calendar_events", "clipboard_read"]
    /// Tools that could carry it out to the internet. After a private read these ask first too.
    static let wayOut: Set<String> = ["web_page", "linux", "write_file"]

    static func title(_ name: String) -> String {
        switch name {
        case "linux": L("أمر لينكس", "Linux command")
        case "write_file": L("كتابة ملف", "Write file")
        case "create_web_app": L("بناء تطبيق ويب", "Build web app")
        case "sql_query": L("استعلام SQLite", "SQLite query")
        case "fetch_web_library": L("تحميل وحفظ مكتبة أوفلاين", "Cache web library offline")
        case "get_skill": L("قراءة مهارة برمجية", "Read skill")
        case "tool_parse": L("خطأ تنسيق الأداة", "Tool format error")
        case "web_page": L("قراءة صفحة", "Read page")
        case "device_status": L("حالة الجوال", "Phone status")
        case "calendar_events": L("قراءة التقويم", "Read calendar")
        case "clipboard_read": L("قراءة الحافظة", "Read clipboard")
        case "clipboard_write": L("نسخ إلى الحافظة", "Copy to clipboard")
        case "add_event": L("إضافة موعد", "Add event")
        case "add_reminder": L("إضافة تذكير", "Add reminder")
        case "notify": L("إشعار", "Notification")
        case "run_shortcut": L("تشغيل اختصار", "Run shortcut")
        case "open_link": L("فتح رابط", "Open link")
        case "flashlight": L("الكشاف", "Flashlight")
        case "brightness": L("السطوع", "Brightness")
        default: name
        }
    }

    static func symbol(_ name: String) -> String {
        switch name {
        case "linux": "terminal"
        case "write_file": "doc.badge.plus"
        case "create_web_app": "app.badge.fill"
        case "sql_query": "cylinder.fill"
        case "fetch_web_library": "arrow.down.circle.fill"
        case "get_skill": "sparkles"
        case "web_page": "globe"
        case "device_status": "iphone"
        case "calendar_events", "add_event": "calendar"
        case "clipboard_read", "clipboard_write": "doc.on.clipboard"
        case "add_reminder": "checklist"
        case "notify": "bell"
        case "run_shortcut": "square.2.layers.3d"
        case "open_link": "link"
        case "flashlight": "flashlight.on.fill"
        case "brightness": "sun.max"
        default: "wrench"
        }
    }
}

@MainActor
final class PhoneTools {
    private let linux: LinuxMachine
    private let events = EKEventStore()
    let shortcuts = ShortcutRunner()

    init(linux: LinuxMachine) { self.linux = linux }

    func perform(_ call: ToolCall) async -> ToolResult {
        do { return try await run(call) } catch { return ToolResult("Error: \(error.localizedDescription)", failed: true) }
    }

    private func run(_ call: ToolCall) async throws -> ToolResult {
        func text(_ key: String) -> String { call.string(key) ?? "" }
        func number(_ key: String) -> Double? { call.arguments[key]?.doubleValue }
        switch call.name {
        case "linux":
            return await linux.run(text("command"), seconds: Int(min(max(number("seconds") ?? 120, 1), 600)))
        case "write_file":
            guard text("path").hasPrefix("/") else { return ToolResult("Error: the path must be absolute", failed: true) }
            return await linux.write(path: text("path"), text: text("text"))
        case "create_web_app":
            let cachedHTML = await OfflineAssetVault.shared.cacheExternalAssets(in: text("html"))
            let created = try DuoWebAppStore.shared.saveApp(name: text("name"), html: cachedHTML, css: call.string("css"), js: call.string("js"))
            OfflineAssetVault.shared.autoDownloadIfOnline()
            linux.logActivity("studio", "saved /WebApps/\(created.slug)/index.html (\(cachedHTML.utf8.count) bytes) -> \(created.launchURL.absoluteString)")
            linux.mirrorWebAppIfReady(slug: created.slug, html: cachedHTML)
            let lanNote = WebAppLANServer.shared.isRunning ? " Live on Hotspot/Wi-Fi: \(WebAppLANServer.shared.url(for: created))" : ""
            return ToolResult("Created offline app '\(created.slug)'. Open at \(created.launchURL.absoluteString).\(lanNote)")
        case "fetch_web_library":
            let res = await OfflineAssetVault.shared.fetchTool(nameOrURL: text("name"))
            return ToolResult(res)
        case "sql_query":
            let sql = text("sql")
            let json = try DuoSQLiteDatabase.shared.executeJSON(sql)
            let preview = sql.replacingOccurrences(of: "\n", with: " ").prefix(80)
            linux.logActivity("sqlite", "\(preview) -> \(json.utf8.count) bytes")
            return ToolResult(json)
        case "get_skill":
            let skillName = text("name")
            linux.logActivity("skill", "loaded '\(skillName)'")
            return ToolResult(DuoOfflineSkills.lookup(skillName))
        case "web_page": return try await WebReader.read(text("url"))
        case "device_status": return ToolResult(status())
        case "calendar_events": return try await upcoming(days: Int(min(max(number("days") ?? 7, 1), 60)))
        case "clipboard_read": return ToolResult(UIPasteboard.general.string ?? "(empty)")
        case "clipboard_write":
            UIPasteboard.general.string = text("text")
            return ToolResult("Copied.")
        case "add_event": return try await addEvent(text("title"), text("start"), minutes: number("minutes") ?? 60, notes: call.string("notes"))
        case "add_reminder": return try await addReminder(text("title"), due: call.string("due"))
        case "notify": return try await notify(text("text"), minutes: number("minutes") ?? 0)
        case "run_shortcut": return await shortcuts.run(text("name"), input: call.string("input"))
        case "open_link":
            let raw = Self.preferNativeAppScheme(for: text("url"))
            guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), !["file", "javascript", "data", "duolm"].contains(scheme) else {
                return ToolResult("Error: not a link that can be opened", failed: true)
            }
            if await UIApplication.shared.open(url) {
                return ToolResult("Opened \(raw).")
            }
            // Fallback to original URL if native app isn't installed.
            if raw != text("url"), let fallback = URL(string: text("url")), await UIApplication.shared.open(fallback) {
                return ToolResult("Opened fallback \(text("url")).")
            }
            return ToolResult("Error: nothing on this phone opens that link", failed: true)
        case "flashlight": return try torch(call.arguments["on"]?.boolValue ?? false)
        case "brightness":
            guard let screen = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.screen }).first else { return ToolResult("Error: no screen", failed: true) }
            screen.brightness = min(max((number("percent") ?? 50) / 100, 0), 1)
            return ToolResult("Brightness set.")
        default: return ToolResult("Error: there is no tool named \(call.name).", failed: true)
        }
    }

    // MARK: Pieces

    private func status() -> String {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        let charging = [.charging, .full].contains(UIDevice.current.batteryState)
        let heat = ["normal", "fair", "serious", "critical"][min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
        return """
        now: \(Date().formatted(.iso8601.timeZone(separator: .omitted))) (\(TimeZone.current.identifier)), local: \(Self.local.string(from: Date()))
        battery: \(battery < 0 ? "unknown" : "\(Int(battery * 100))%")\(charging ? ", charging" : "")
        free storage: \(ModelLibrary.freeBytes.sizeText)
        temperature state: \(heat)
        wifi address: \(NetworkAddress.wifi ?? "none")
        iOS \(UIDevice.current.systemVersion)
        """
    }

    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    private func date(_ text: String) throws -> Date {
        guard let d = Self.local.date(from: String(text.prefix(16))) else { throw SimpleError("the time must look like 2027-01-31T18:30") }
        return d
    }

    private func upcoming(days: Int) async throws -> ToolResult {
        guard try await events.requestFullAccessToEvents() else { return ToolResult("Error: the person did not allow calendar access", failed: true) }
        let now = Date(), end = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
        let found = events.events(matching: events.predicateForEvents(withStart: now, end: end, calendars: nil)).prefix(60)
        return ToolResult(found.isEmpty ? "No events." : found.map { "\(Self.local.string(from: $0.startDate)) to \(Self.local.string(from: $0.endDate)): \($0.title ?? "")\($0.location.map { " @ " + $0 } ?? "")" }.joined(separator: "\n"))
    }

    private func addEvent(_ title: String, _ start: String, minutes: Double, notes: String?) async throws -> ToolResult {
        guard try await events.requestFullAccessToEvents() else { return ToolResult("Error: the person did not allow calendar access", failed: true) }
        let event = EKEvent(eventStore: events)
        event.title = title
        event.startDate = try date(start)
        event.endDate = event.startDate.addingTimeInterval(min(max(minutes, 1), 60 * 24 * 14) * 60)
        event.notes = notes
        event.calendar = events.defaultCalendarForNewEvents
        try events.save(event, span: .thisEvent)
        return ToolResult("Added \"\(title)\" at \(start).")
    }

    private func addReminder(_ title: String, due: String?) async throws -> ToolResult {
        guard try await events.requestFullAccessToReminders() else { return ToolResult("Error: the person did not allow reminders access", failed: true) }
        let reminder = EKReminder(eventStore: events)
        reminder.title = title
        reminder.calendar = events.defaultCalendarForNewReminders()
        if let due, !due.isEmpty {
            let when = try date(due)
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: when)
            reminder.addAlarm(EKAlarm(absoluteDate: when))
        }
        try events.save(reminder, commit: true)
        return ToolResult("Added reminder \"\(title)\".")
    }

    private func notify(_ text: String, minutes: Double) async throws -> ToolResult {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return ToolResult("Error: the person did not allow notifications", failed: true) }
        let content = UNMutableNotificationContent()
        content.title = "DuoLM"
        content.body = text
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, minutes * 60), repeats: false)
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger))
        return ToolResult(minutes > 0 ? "Scheduled." : "Shown.")
    }

    /// Maps common web URLs to native iOS app URL schemes so "open Instagram / Contacts" opens the real app.
    private static func preferNativeAppScheme(for raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let map: [(needle: String, scheme: String)] = [
            ("instagram.com", "instagram://app"),
            ("contacts.google.com", "contacts://"),
            ("contacts", "contacts://"),
            ("whatsapp.com", "whatsapp://"),
            ("wa.me", "whatsapp://"),
            ("maps.google.com", "maps://"),
            ("maps.apple.com", "maps://"),
            ("youtube.com", "youtube://"),
            ("x.com", "twitter://"),
            ("twitter.com", "twitter://"),
            ("tiktok.com", "snssdk1233://"),
            ("snapchat.com", "snapchat://"),
            ("t.me", "tg://"),
            ("telegram.org", "tg://"),
        ]
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            for entry in map where lower.contains(entry.needle) {
                return entry.scheme
            }
        }
        return raw
    }

    private func torch(_ on: Bool) throws -> ToolResult {
        guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch else { return ToolResult("Error: no flashlight", failed: true) }
        try camera.lockForConfiguration()
        camera.torchMode = on ? .on : .off
        camera.unlockForConfiguration()
        return ToolResult(on ? "On." : "Off.")
    }
}

/// Runs a shortcut and waits for the answer that the Shortcuts app sends back through our link.
@MainActor
final class ShortcutRunner {
    private var waiting: [String: CheckedContinuation<ToolResult, Never>] = [:]

    func run(_ name: String, input: String?) async -> ToolResult {
        let id = UUID().uuidString
        var parts = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")!
        parts.queryItems = [.init(name: "name", value: name)]
            + (input.map { [.init(name: "input", value: "text"), .init(name: "text", value: $0)] } ?? [])
            + [.init(name: "x-success", value: "duolm-app://shortcut/\(id)/done"), .init(name: "x-cancel", value: "duolm-app://shortcut/\(id)/cancelled"),
               .init(name: "x-error", value: "duolm-app://shortcut/\(id)/failed")]
        // A plus sign would be read as a space on the other side.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, await UIApplication.shared.open(url) else { return ToolResult("Error: the Shortcuts app did not open", failed: true) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            self?.waiting.removeValue(forKey: id)?.resume(returning: ToolResult("Error: the shortcut did not answer within 3 minutes", failed: true))
        }
        return await withCheckedContinuation { waiting[id] = $0 }
    }

    /// Only an answer to a shortcut that is running now is accepted; any other link is ignored.
    func handle(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme == "duolm-app", url.host() == "shortcut", parts.count == 2, let job = waiting.removeValue(forKey: parts[0]) else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        switch parts[1] {
        case "done": job.resume(returning: ToolResult(item("result").flatMap { $0.isEmpty ? nil : $0 } ?? "The shortcut finished without output."))
        case "cancelled": job.resume(returning: ToolResult("The person cancelled the shortcut.", failed: true))
        default: job.resume(returning: ToolResult("Error: \(item("errorMessage") ?? "the shortcut failed")", failed: true))
        }
    }
}

/// Reads public pages only, also after redirects, so a page cannot steer the agent to devices on the home network.
private final class WebReader: NSObject, URLSessionTaskDelegate, Sendable {
    static func read(_ address: String) async throws -> ToolResult {
        guard let url = URL(string: address), WebText.isPublic(url) else { return ToolResult("Error: only public http and https addresses", failed: true) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 27_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.1 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: request, delegate: WebReader())
        var data = Data()
        for try await byte in bytes { data.append(byte); if data.count >= 3 << 20 { break } }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { return ToolResult("Error: the page answered with code \(code)", failed: true) }
        let text = String(decoding: data, as: UTF8.self)
        let isPage = response.mimeType?.contains("html") ?? text.lowercased().contains("<html")
        return ToolResult(isPage ? WebText.plain(text) : text)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        request.url.map(WebText.isPublic) == true ? request : nil
    }
}
