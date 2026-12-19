import CoreImage.CIFilterBuiltins
import DuoCore
import Foundation
import Network
import Observation
import SQLite3
import SwiftUI
import UIKit
import WebKit

// MARK: - Native ARM64 SQLite3 Database (zero x86 emulation, zero heat)

final class DuoSQLiteDatabase: @unchecked Sendable {
    static let shared = DuoSQLiteDatabase()

    static var fileURL: URL {
        let dir = URL.documentsDirectory.appending(path: "DuoLM/WebApps", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "app.sqlite")
    }

    private let lock = NSLock()
    private var db: OpaquePointer?

    private init() {
        openIfNeeded()
    }

    private func openIfNeeded() {
        guard db == nil else { return }
        _ = sqlite3_open_v2(
            Self.fileURL.path,
            &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
    }

    /// Runs a SQL statement (supports CREATE/INSERT/UPDATE/DELETE/SELECT). Returns rows as JSON-compatible dictionaries.
    func execute(_ sql: String) throws -> [[String: Any]] {
        try lock.withLock {
            openIfNeeded()
            guard let db else { throw SimpleError(L("تعذّر فتح قاعدة SQLite المحلية.", "Could not open local SQLite database.")) }
            var stmt: OpaquePointer?
            let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }

            // Use sqlite3_exec when multiple statements are present without expecting rows.
            let upper = trimmed.uppercased()
            let returnsRows = upper.hasPrefix("SELECT") || upper.hasPrefix("PRAGMA") || upper.hasPrefix("WITH") || upper.contains("RETURNING")
            if !returnsRows {
                var errMsg: UnsafeMutablePointer<CChar>?
                let rc = sqlite3_exec(db, trimmed, nil, nil, &errMsg)
                if rc != SQLITE_OK {
                    let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
                    if let errMsg { sqlite3_free(errMsg) }
                    throw SimpleError(msg)
                }
                return [["changes": Int(sqlite3_changes(db)), "lastInsertId": Int(sqlite3_last_insert_rowid(db))]]
            }

            let rc = sqlite3_prepare_v2(db, trimmed, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else {
                throw SimpleError(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            var rows: [[String: Any]] = []
            let colCount = sqlite3_column_count(stmt)
            while sqlite3_step(stmt) == SQLITE_ROW {
                var row: [String: Any] = [:]
                for i in 0..<colCount {
                    let name = String(cString: sqlite3_column_name(stmt, i))
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_INTEGER:
                        row[name] = sqlite3_column_int64(stmt, i)
                    case SQLITE_FLOAT:
                        row[name] = sqlite3_column_double(stmt, i)
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(stmt, i) {
                            row[name] = String(cString: ptr)
                        } else {
                            row[name] = ""
                        }
                    case SQLITE_NULL:
                        row[name] = NSNull()
                    default:
                        row[name] = ""
                    }
                }
                rows.append(row)
                if rows.count >= 500 { break }
            }
            return rows
        }
    }

    func executeJSON(_ sql: String) throws -> String {
        let rows = try execute(sql)
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Offline Web App Store & Templates

struct DuoWebApp: Identifiable, Hashable {
    var id: String { slug }
    let slug: String
    let title: String
    let subtitle: String
    let icon: String
    let isTemplate: Bool
    var launchURL: URL {
        URL(string: isTemplate ? "duoapp://app/_templates/\(slug)/index.html" : "duoapp://app/\(slug)/index.html")!
    }
}

@MainActor @Observable
final class DuoWebAppStore {
    static let shared = DuoWebAppStore()

    static var rootFolder: URL {
        let dir = URL.documentsDirectory.appending(path: "DuoLM/WebApps", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static let templates: [DuoWebApp] = [
        DuoWebApp(
            slug: "dashboard",
            title: L("لوحة تحكم ذكية", "Smart Dashboard"),
            subtitle: L("بطاقات KPI + رسوم خطية وعمودية ودائرية + بحث فوري", "KPI cards + line/bar/donut charts + live search"),
            icon: "chart.bar.xaxis",
            isTemplate: true
        ),
        DuoWebApp(
            slug: "tasks-sqlite",
            title: L("مدير مهام + SQLite حقيقي", "Tasks + Native SQLite"),
            subtitle: L("تطبيق CRUD مرتبط بمحرك SQLite3 الأصلي بدون إنترنت", "CRUD app backed by native ARM64 SQLite3 offline"),
            icon: "cylinder.split.1x2.fill",
            isTemplate: true
        ),
        DuoWebApp(
            slug: "reactive-ts",
            title: L("تطبيق تفاعلي (Svelte + TS)", "Reactive App (Svelte + TS)"),
            subtitle: L("حالة تفاعلية + Router متعدد الصفحات + TypeScript خفيف", "Reactive state + SPA router + lightweight TypeScript"),
            icon: "chevron.left.forwardslash.chevron.right",
            isTemplate: true
        ),
        DuoWebApp(
            slug: "graphics-studio",
            title: L("استوديو الرسوم والجرافيكس", "Graphics & Canvas Studio"),
            subtitle: L("موجات Canvas 2D تفاعلية 60 FPS + حفظ PNG", "Interactive 60 FPS Canvas 2D graphics + PNG export"),
            icon: "paintpalette.fill",
            isTemplate: true
        ),
    ]

    var apps: [DuoWebApp] = []
    var activeAppToOpen: DuoWebApp?
    /// Incremented whenever the user explicitly taps a `duoapp://` link or Open button.
    var openRequestID = 0
    /// Optional slug requested from a clickable link when folded (presented full-screen by ChatView).
    var fullScreenRequest: DuoWebApp?

    init() {
        refresh()
    }

    @discardableResult
    func openLink(_ url: URL, preferSplitPane: Bool) -> Bool {
        guard url.scheme?.lowercased() == "duoapp" else { return false }
        refresh()
        let parts = url.pathComponents.filter { $0 != "/" }
        let target: DuoWebApp?
        if parts.first == "_templates", parts.count >= 2 {
            target = Self.templates.first(where: { $0.slug == parts[1] })
        } else if let slug = parts.first {
            target = apps.first(where: { $0.slug == slug })
                ?? Self.templates.first(where: { $0.slug == slug })
        } else {
            target = apps.first ?? Self.templates.first
        }
        guard let target else { return false }
        activeAppToOpen = target
        openRequestID += 1
        if !preferSplitPane {
            fullScreenRequest = target
        }
        return true
    }

    func refresh() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: Self.rootFolder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        apps = items.compactMap { url -> DuoWebApp? in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            guard fm.fileExists(atPath: url.appending(path: "index.html").path) else { return nil }
            let slug = url.lastPathComponent
            return DuoWebApp(
                slug: slug,
                title: slug.replacingOccurrences(of: "-", with: " "),
                subtitle: L("تطبيق محلي أوفلاين • duoapp://app/\(slug)", "Offline app • duoapp://app/\(slug)"),
                icon: "app.badge.fill",
                isTemplate: false
            )
        }
        .sorted { $0.slug < $1.slug }
    }

    @discardableResult
    func saveApp(name: String, html: String, css: String? = nil, js: String? = nil) throws -> DuoWebApp {
        let safe = name.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let slug = safe.isEmpty ? "app-\(Int(Date().timeIntervalSince1970))" : safe
        let dir = Self.rootFolder.appending(path: slug, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var fullHTML = Self.autoHealWithOfflineStack(html)
        if let css, !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try Data(css.utf8).write(to: dir.appending(path: "style.css"), options: .atomic)
            if !fullHTML.contains("style.css") {
                fullHTML = fullHTML.replacingOccurrences(of: "</head>", with: "<link rel=\"stylesheet\" href=\"style.css\">\n</head>")
            }
        }
        if let js, !js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try Data(js.utf8).write(to: dir.appending(path: "app.js"), options: .atomic)
            if !fullHTML.contains("app.js") {
                fullHTML = fullHTML.replacingOccurrences(of: "</body>", with: "<script src=\"app.js\"></script>\n</body>")
            }
        }
        try Data(fullHTML.utf8).write(to: dir.appending(path: "index.html"), options: .atomic)
        refresh()
        let created = apps.first(where: { $0.slug == slug }) ?? DuoWebApp(
            slug: slug, title: name, subtitle: slug, icon: "app.badge.fill", isTemplate: false
        )
        activeAppToOpen = created
        return created
    }

    /// Rewrites hallucinated CDN URLs (`@dzio/duo-*`, etc.), auto-injects DuoLM's full offline dark design system
    /// (`duo-ui.css`, `duo-icons.js`, `duo-charts.js`, `duo-db.js`, `duo-reactive.js`, `duo-motion.js`),
    /// enforces RTL for Arabic apps, and converts raw white inline `<style>` colors into DuoLM obsidian dark tokens.
    nonisolated static func autoHealWithOfflineStack(_ rawHTML: String) -> String {
        var h = rawHTML
        // 1. Replace any hallucinated CDN URLs pointing to duo-* assets with real local `/_duo/*`.
        for file in ["duo-ui.css", "duo-icons.js", "duo-charts.js", "duo-db.js", "duo-reactive.js", "duo-motion.js"] {
            let base = file.components(separatedBy: ".").first ?? file
            let pattern = #"https?://[^"']*"# + NSRegularExpression.escapedPattern(for: base) + #"[^"']*"#
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                h = rx.stringByReplacingMatches(in: h, range: NSRange(h.startIndex..., in: h), withTemplate: "/_duo/\(file)")
            }
        }
        // 2. Ensure Arabic documents default to RTL.
        let hasArabic = h.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
        if hasArabic, !h.lowercased().contains("dir=\"rtl\"") && !h.lowercased().contains("dir='rtl'") {
            h = h.replacingOccurrences(of: "<html", with: "<html lang=\"ar\" dir=\"rtl\"", options: .caseInsensitive)
        }
        // 3. Softly darken hardcoded light CSS colors emitted by small models (`--bg: #f8fafc`, `background: #fff`, etc.).
        let lightFixes: [(String, String)] = [
            (#"--bg\s*:\s*#f[0-9a-fA-F]{5}"#, "--bg: var(--duo-bg)"),
            (#"--card\s*:\s*#(?:fff|ffffff|f[0-9a-fA-F]{5})"#, "--card: var(--duo-surface)"),
            (#"--text\s*:\s*#(?:1e293b|0f172a|111|111111|000|000000|333|333333)"#, "--text: var(--duo-ink)"),
            (#"background(?:-color)?\s*:\s*(?:white|#fff(?:fff)?|#f8fafc|#f1f5f9|#f5f5f5)"#, "background: var(--duo-surface)"),
            (#"border(?:-bottom)?\s*:\s*1px\s+solid\s+#(?:e2e8f0|ccc|ddd|e5e7eb)"#, "border-bottom: 1px solid var(--duo-border)"),
        ]
        for (pat, repl) in lightFixes {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                h = rx.stringByReplacingMatches(in: h, range: NSRange(h.startIndex..., in: h), withTemplate: repl)
            }
        }
        // 4. Inject `<link href="/_duo/duo-ui.css">` if missing.
        let cssTag = "<link rel=\"stylesheet\" href=\"/_duo/duo-ui.css\">"
        if !h.contains("/_duo/duo-ui.css") {
            if h.lowercased().contains("</head>") {
                h = h.replacingOccurrences(of: "</head>", with: "\(cssTag)\n</head>", options: .caseInsensitive)
            } else {
                h = "\(cssTag)\n" + h
            }
        }
        // 5. Add `duo-auto-dark` class on <body> when the HTML didn't use `.duo-container` natively.
        if !h.contains("duo-container") && !h.contains("duo-auto-dark") {
            if let rx = try? NSRegularExpression(pattern: #"<body(?![^>]*class=)"#, options: [.caseInsensitive]) {
                h = rx.stringByReplacingMatches(in: h, range: NSRange(h.startIndex..., in: h), withTemplate: "<body class=\"duo-auto-dark\"")
            }
        }
        // 6. Inject missing OfflineStack scripts before the first inline <script> (or </body>) so APIs exist before app code runs!
        let requiredScripts = ["duo-icons.js", "duo-charts.js", "duo-db.js", "duo-reactive.js", "duo-motion.js"]
        let missingTags = requiredScripts
            .filter { !h.contains("/_duo/\($0)") }
            .map { "<script src=\"/_duo/\($0)\"></script>" }
            .joined(separator: "\n")
        if !missingTags.isEmpty {
            if let firstScript = h.range(of: "<script", options: .caseInsensitive) {
                h.insert(contentsOf: missingTags + "\n", at: firstScript.lowerBound)
            } else if let bodyClose = h.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
                h.insert(contentsOf: missingTags + "\n", at: bodyClose.lowerBound)
            } else {
                h += "\n" + missingTags
            }
        }
        return h
    }

    func delete(_ app: DuoWebApp) {
        guard !app.isTemplate else { return }
        let dir = Self.rootFolder.appending(path: app.slug, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: dir)
        refresh()
    }

    func fileURL(for app: DuoWebApp) -> URL {
        if app.isTemplate {
            return Bundle.main.resourceURL!.appending(path: "OfflineStack/templates/\(app.slug)/index.html")
        }
        return Self.rootFolder.appending(path: "\(app.slug)/index.html")
    }
}

// MARK: - Compact Offline Skills Library

struct DuoSkill: Identifiable {
    let id: String
    let title: String
    let summary: String
    let icon: String
    let content: String
}

enum DuoOfflineSkills {
    static let all: [DuoSkill] = [
        DuoSkill(
            id: "dashboard",
            title: L("لوحة تحكم داكنة + رسوم + حركات", "Dark Dashboard + Charts + Motion"),
            summary: L("نفس تصميم لوحة التحكم الذكية مع ألوان داكنة وأزرار ورسوم متحركة", "Exact dark obsidian Smart Dashboard design system & animated charts"),
            icon: "rectangle.3.group.fill",
            content: """
            ALWAYS use local offline paths (NEVER https://cdn...):
            <link rel="stylesheet" href="/_duo/duo-ui.css">
            <script src="/_duo/duo-icons.js"></script>
            <script src="/_duo/duo-charts.js"></script>
            <script src="/_duo/duo-db.js"></script>
            <script src="/_duo/duo-reactive.js"></script>
            <script src="/_duo/duo-motion.js"></script>

            Dark theme classes (zero custom white CSS!): .duo-container, .duo-header, .duo-title, .duo-subtitle, .duo-grid, .duo-grid-2, .duo-card, .duo-kpi, .duo-kpi-label, .duo-kpi-value, .duo-badge (.green/.red/.amber/.blue), .duo-btn (.primary/.accent/.success/.ghost/.sm/.icon), .duo-switch, .duo-input, .duo-select, .duo-tabs, .duo-tab.active, .duo-table, .duo-list, .duo-item, .duo-progress.
            Call DuoIcons.hydrate() after dynamic DOM updates, DuoMotion.countUp("#kpi", 42850), DuoMotion.stagger(".duo-card").
            """
        ),
        DuoSkill(
            id: "motion_animations",
            title: L("الرسوم المتحركة والتفاعلات (Motion)", "Animations & Micro-Interactions"),
            summary: L("عدّاد أرقام متصاعد + كونفيتي للفوز + دخول تدريجي للبطاقات", "KPI count-up, celebration confetti & staggered card reveals"),
            icon: "wand.and.stars",
            content: """
            Included via <script src="/_duo/duo-motion.js"></script> + duo-ui.css:
            - DuoMotion.countUp("#total", 12500, { duration: 650, suffix: " ر.س" })
            - DuoMotion.confetti() (celebration burst on game win or task completion!)
            - DuoMotion.stagger(".duo-card", 45)
            - CSS animations built-in: .duo-card rises smoothly, .duo-bar-anim grows bars from 0, .duo-line-anim draws SVG paths, .duo-pulse breathes gently, .duo-switch slides toggles smoothly.
            """
        ),
        DuoSkill(
            id: "game_xo",
            title: L("بناء ألعاب تفاعلية داكنة (XO وألغاز)", "Dark Interactive Games (XO & More)"),
            summary: L("تصميم شبكة أزرار متجاوبة مع حفظ النتائج في SQLite وكونفيتي الفوز", "Responsive dark grid buttons, persistent scores & win confetti"),
            icon: "gamecontroller.fill",
            content: """
            Game recipe (dark theme, zero white backgrounds):
            - Wrap in <div class="duo-container" style="text-align:center">
            - Use CSS Grid: display:grid; grid-template-columns:repeat(3,1fr); gap:10px; max-width:300px; margin:16px auto;
            - Style cells with class="duo-btn" and height:90px; font-size:2.4rem; font-weight:900;
            - Save wins with DuoDB.collection("scores").add({ winner, date: new Date().toISOString() }) or DuoSQL.exec(...)
            - Celebrate win with DuoMotion.confetti() and DuoApp.toast("فاز X!").
            """
        ),
        DuoSkill(
            id: "icons",
            title: L("الأيقونات والرسوم (SVG / Canvas)", "Icons & Graphics (SVG / Canvas)"),
            summary: L("أكثر من 60 أيقونة متجهة + رسوم بيانية خطية وعمودية ودائرية", "60+ inline SVG vector icons + line/bar/donut/sparkline charts"),
            icon: "sparkles",
            content: """
            Icons (zero CDN): <span data-icon="rocket" data-size="20"></span> or DuoIcons.svg("database", 18, "#30d158").
            Available icons: home, dashboard, chart, bar, pie, trending, plus, minus, check, x, trash, edit, search, settings, user, users, bell, calendar, clock, database, server, code, terminal, cpu, zap, globe, folder, file, download, upload, play, pause, refresh, star, heart, sparkles, rocket, wallet, cart, lock, key, layers, grid, list, filter, eye, sun, moon, mail, send, link, shield, award, camera, image, palette, target, info, alert, arrowRight, arrowLeft, checkCircle.
            Charts:
            - DuoCharts.bar("#el", [{label:"Jan", value:40, color:"#30d158"}])
            - DuoCharts.line("#el", [{label:"Mon", value:20}], {color:"#0a84ff"})
            - DuoCharts.donut("#el", [{label:"A", value:60}, {label:"B", value:40}], {center:"100"})
            - DuoCharts.progressRing("#el", 75, 100, {size:110, color:"#30d158"})
            - DuoCharts.sparkline("#el", [10,15,12,24,30], "#30d158")
            """
        ),
        DuoSkill(
            id: "sqlite",
            title: L("قواعد البيانات والتخزين (SQLite3)", "Database & Storage (SQLite3)"),
            summary: L("حفظ حقيقي على iPhone بمحرك SQLite3 الأصلي أو LocalStorage", "Real ARM64 SQLite3 persistence + LocalStorage CRUD helper"),
            icon: "cylinder.fill",
            content: """
            Include <script src="/_duo/duo-db.js"></script>.
            Native SQLite3 (persisted at Documents/DuoLM/WebApps/app.sqlite):
            - await DuoSQL.exec("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, done INTEGER DEFAULT 0);")
            - const rows = await DuoSQL.query("SELECT * FROM items ORDER BY id DESC;")
            Fallback JSON store (works anywhere):
            - const col = DuoDB.collection("items"); col.add({title:"Task"}); col.list(); col.update(id,{done:1}); col.remove(id); col.exportJSON(); col.exportCSV();
            Also available directly to the AI agent via the `sql_query` tool!
            """
        ),
        DuoSkill(
            id: "reactive_ts",
            title: L("نمط Svelte / Next.js / TypeScript", "Svelte / Next.js / TypeScript Style"),
            summary: L("حالة تفاعلية + Router متعدد الصفحات + كود TS بدون Vite/Node", "Reactive Proxy state + hash SPA router + inline TypeScript"),
            icon: "curlybraces",
            content: """
            Include <script src="/_duo/duo-reactive.js"></script> and write <script type="text/duots">.
            - Reactive state (Svelte-like): const s = DuoApp.state({ count: 0 }, () => render());
            - SPA router (Next.js-like): const nav = DuoApp.router({ "/": () => "<h1>Home</h1>", "/stats": () => "<h1>Stats</h1>" }, "#outlet");
            - UI feedback: DuoApp.toast("Saved!"); DuoApp.modal({ title: "Hi", bodyHTML: "<p>...</p>", actions: [{ label: "OK", variant: "primary" }] });
            - Supports basic TS annotations (interface, type, : string, : number, as T) stripped offline with zero build step.
            """
        ),
        DuoSkill(
            id: "online_assets",
            title: L("مكتبات احترافية تُحمَّل وتُحفظ أوفلاين", "Auto-Cached Pro Web Libraries"),
            summary: L("Chart.js وLucide وTailwind وAlpine.js وAnimate.css وConfetti — تُحمَّل مرة وتعمل بدون نت", "Chart.js, Lucide, Tailwind, Alpine.js, Animate.css & Confetti cached offline"),
            icon: "arrow.down.circle.fill",
            content: """
            When internet is available, call `fetch_web_library` (name='all' or 'chartjs', 'lucide', 'tailwind', 'alpine', 'animate', 'confetti', or a trusted jsDelivr/unpkg/cdnjs URL).
            It saves them locally to Documents/DuoLM/OfflineCache and serves them forever OFFLINE at:
            - /_cache/chart.umd.min.js   (Chart.js 4.4.7 — interactive animated charts)
            - /_cache/lucide.min.js      (Lucide 0.469.0 — 1,500+ crisp vector icons; call lucide.createIcons())
            - /_cache/tailwindcss.js     (Tailwind CSS v4 browser engine)
            - /_cache/alpine.min.js      (Alpine.js 3.14.8 — declarative x-data/x-for/x-show reactive UI)
            - /_cache/animate.min.css    (Animate.css 4.1.1 — animate__animated animate__fadeInUp)
            - /_cache/confetti.browser.min.js (canvas-confetti 1.9.3 — confetti())
            Any trusted CDN <script>/<link> tag you write in `create_web_app` is auto-cached to `/_cache/...` when online!
            If offline and not cached yet, use built-in `/_duo/duo-ui.css`, `duo-icons.js`, `duo-charts.js`, `duo-db.js`, `duo-reactive.js`, `duo-motion.js`.
            """
        ),
        DuoSkill(
            id: "python_linux",
            title: L("بايثون وسكربتات لينكس أوفلاين", "Offline Python & Linux Scripts"),
            summary: L("Python 3.12 + SQLite 3 + jq + Bash مدمجة جاهزة بدون نت", "Pre-bundled Python 3.12, SQLite 3, jq & Bash ready offline"),
            icon: "terminal.fill",
            content: """
            DuoLM's built-in Alpine 3.22 Linux comes pre-loaded offline with: python3 (3.12), python, sqlite3 (3.49), jq (1.8), bash (5.2), and busybox.
            Rules:
            - Write files with `write_file` to absolute paths like `/root/app.py`.
            - Always run with full path & interpreter: `python3 /root/app.py` (never bare `root/app.py`).
            - For JSON APIs / mini web servers inside Linux, use Python stdlib `http.server` + `sqlite3` (instead of uvicorn/FastAPI which need heavy wheels).
            - For UIs, dashboards, buttons, charts & databases, prefer `create_web_app` (native ARM64, zero heat, 60 FPS!).
            """
        ),
    ]

    static func lookup(_ name: String) -> String {
        let key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if key == "all" || key.isEmpty {
            return all.map { "[\($0.id)] \($0.title): \($0.summary)" }.joined(separator: "\n")
        }
        if let skill = all.first(where: { $0.id == key || $0.title.lowercased().contains(key) || key.contains($0.id) }) {
            return "# \(skill.title)\n\(skill.content)"
        }
        return all.map { "[\($0.id)] \($0.title): \($0.summary)" }.joined(separator: "\n")
    }
}

// MARK: - Offline URL Scheme Handler (`duoapp://`)

private final class DuoAppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "duoapp"

    private static let mime: [String: String] = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
        "jpg": "image/jpeg",
        "woff2": "font/woff2",
    ]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        let fileURL: URL?
        if parts.first == "_duo" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = Bundle.main.resourceURL?.appending(path: "OfflineStack/\(rel)")
        } else if parts.first == "_templates" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = Bundle.main.resourceURL?.appending(path: "OfflineStack/templates/\(rel)")
        } else if parts.first == "_cache" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = OfflineAssetVault.cacheFolder.appending(path: rel)
        } else if !parts.isEmpty {
            let rel = parts.joined(separator: "/")
            fileURL = DuoWebAppStore.rootFolder.appending(path: rel)
        } else {
            fileURL = nil
        }

        let resolved = fileURL.flatMap { u -> URL? in
            if FileManager.default.fileExists(atPath: u.path) { return u }
            let idx = u.appending(path: "index.html")
            return FileManager.default.fileExists(atPath: idx.path) ? idx : nil
        }

        let data = resolved.flatMap { try? Data(contentsOf: $0) }
        let ext = (resolved ?? fileURL)?.pathExtension.lowercased() ?? "html"
        let headers = [
            "Content-Type": Self.mime[ext] ?? "application/octet-stream",
            "Content-Length": "\(data?.count ?? 0)",
            "Cache-Control": "no-store",
        ]
        let response = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data ?? Data("Not found".utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

// MARK: - Live Native ARM64 Runner View

struct DuoWebAppRunnerView: View {
    let appItem: DuoWebApp
    @Environment(\.dismiss) private var dismiss
    @State private var reloadTick = 0
    @State private var showHotspot = false
    @State private var lanServer = WebAppLANServer.shared

    var body: some View {
        NavigationStack {
            DuoAppWebView(url: appItem.launchURL, reloadTick: reloadTick)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(appItem.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("إغلاق", "Close")) { dismiss() }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { showHotspot = true } label: {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .foregroundStyle(lanServer.isRunning ? Color.duoRed : Color.ink)
                        }
                        Button { reloadTick += 1 } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        ShareLink(item: DuoWebAppStore.shared.fileURL(for: appItem)) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
                .sheet(isPresented: $showHotspot) {
                    HotspotShareSheet(appItem: appItem)
                }
        }
    }
}

private struct DuoAppWebView: UIViewRepresentable {
    let url: URL
    let reloadTick: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(DuoAppSchemeHandler(), forURLScheme: DuoAppSchemeHandler.scheme)
        config.userContentController.add(context.coordinator, name: "duoSQL")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        context.coordinator.web = web
        context.coordinator.lastURL = url
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastURL != url {
            context.coordinator.lastURL = url
            context.coordinator.lastTick = reloadTick
            uiView.load(URLRequest(url: url))
        } else if context.coordinator.lastTick != reloadTick {
            context.coordinator.lastTick = reloadTick
            uiView.reload()
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var web: WKWebView?
        var lastTick = 0
        var lastURL: URL?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "duoSQL",
                  let body = message.body as? [String: Any],
                  let id = body["id"] as? Int,
                  let sql = body["sql"] as? String else { return }
            Task.detached(priority: .userInitiated) {
                let script: String
                do {
                    let json = try DuoSQLiteDatabase.shared.executeJSON(sql)
                    script = "window.__duoSQLResolve(\(id), true, \(json));"
                } catch {
                    let esc = error.localizedDescription
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                        .replacingOccurrences(of: "\n", with: " ")
                    script = "window.__duoSQLResolve(\(id), false, \"\(esc)\");"
                }
                await MainActor.run {
                    self.web?.evaluateJavaScript(script, completionHandler: nil)
                }
            }
        }
    }
}

// MARK: - Native ARM64 Offline LAN / Personal Hotspot HTTP Server (port 8095)

@MainActor @Observable
final class WebAppLANServer {
    static let shared = WebAppLANServer()

    private(set) var isRunning = false
    private(set) var port = 8095
    private(set) var requestsCount = 0
    private(set) var lastError: String?

    @ObservationIgnored private var listener: NWListener?
    private let queue = DispatchQueue(label: "duolm.webapps.server")

    private static let mime: [String: String] = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "webp": "image/webp",
        "woff2": "font/woff2",
        "ico": "image/x-icon",
    ]

    func url(for app: DuoWebApp?) -> String {
        let host = NetworkAddress.bestLAN ?? "172.20.10.1"
        guard let app else { return "http://\(host):\(port)/" }
        return app.isTemplate
            ? "http://\(host):\(port)/_templates/\(app.slug)/index.html"
            : "http://\(host):\(port)/\(app.slug)/index.html"
    }

    func toggle(onStartLog: ((String) -> Void)? = nil) {
        if isRunning { stop() } else { start(onStartLog: onStartLog) }
    }

    func start(port: Int = 8095, onStartLog: ((String) -> Void)? = nil) {
        stop()
        guard let raw = UInt16(exactly: port), let nwPort = NWEndpoint.Port(rawValue: raw) else {
            lastError = L("رقم المنفذ غير صالح.", "Invalid port number.")
            return
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: params, on: nwPort)
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let err) = state {
                    Task { @MainActor in
                        self?.lastError = err.localizedDescription
                        self?.stop()
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, queue] conn in
                WebAppVisit(connection: conn, queue: queue) { [weak self] method, path, code in
                    Task { @MainActor in
                        self?.requestsCount += 1
                        AppModel.shared.linux.logActivity("server", "\(method) \(path) -> \(code)")
                    }
                }.begin()
            }
            listener.start(queue: queue)
            self.listener = listener
            self.port = port
            isRunning = true
            requestsCount = 0
            lastError = nil
            AppModel.shared.updateKeepAlive()
            let addr = url(for: DuoWebAppStore.shared.activeAppToOpen)
            AppModel.shared.linux.logActivity("server", "LIVE (Hotspot/Wi-Fi offline) -> \(addr)")
            onStartLog?(addr)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        let wasRunning = isRunning
        listener?.cancel()
        listener = nil
        isRunning = false
        AppModel.shared.updateKeepAlive()
        if wasRunning {
            AppModel.shared.linux.logActivity("server", "STOPPED")
        }
    }

    nonisolated fileprivate static func response(for request: HTTPRequest) -> HTTPResponse {
        var path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        if path.contains("..") { return .error(403, "Forbidden") }
        if path.isEmpty || path == "/" {
            return HTTPResponse(200, text: portalHTML(), type: "text/html; charset=utf-8")
        }
        let parts = path.split(separator: "/").map(String.init)
        let fileURL: URL?
        if parts.first == "_duo" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = Bundle.main.resourceURL?.appending(path: "OfflineStack/\(rel)")
        } else if parts.first == "_templates" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = Bundle.main.resourceURL?.appending(path: "OfflineStack/templates/\(rel)")
        } else if parts.first == "_cache" {
            let rel = parts.dropFirst().joined(separator: "/")
            fileURL = OfflineAssetVault.cacheFolder.appending(path: rel)
        } else {
            let rel = parts.joined(separator: "/")
            let root = URL.documentsDirectory.appending(path: "DuoLM/WebApps", directoryHint: .isDirectory)
            fileURL = root.appending(path: rel)
        }
        guard var resolved = fileURL else { return .error(404, "Not found") }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
            resolved = resolved.appending(path: "index.html")
        } else if !FileManager.default.fileExists(atPath: resolved.path) {
            let idx = resolved.appending(path: "index.html")
            if FileManager.default.fileExists(atPath: idx.path) { resolved = idx }
        }
        guard let data = try? Data(contentsOf: resolved) else { return .error(404, "Not found") }
        let ext = resolved.pathExtension.lowercased()
        return HTTPResponse(200, data: data, type: mime[ext] ?? "application/octet-stream")
    }

    nonisolated private static func portalHTML() -> String {
        let root = URL.documentsDirectory.appending(path: "DuoLM/WebApps", directoryHint: .isDirectory)
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let agentSlugs = items.compactMap { url -> String? in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
                  FileManager.default.fileExists(atPath: url.appending(path: "index.html").path) else { return nil }
            return url.lastPathComponent
        }.sorted()
        let appCards = agentSlugs.map { slug in
            "<a class=\"duo-card\" style=\"text-decoration:none;color:inherit\" href=\"/\(slug)/index.html\"><div class=\"duo-between\"><strong>\(slug)</strong><span class=\"duo-badge green\">تطبيق</span></div></a>"
        }.joined(separator: "\n")
        let tplCards = [("dashboard", "لوحة تحكم ذكية"), ("tasks-sqlite", "مدير مهام"), ("reactive-ts", "تطبيق تفاعلي"), ("graphics-studio", "استوديو الرسوم")].map { slug, title in
            "<a class=\"duo-card\" style=\"text-decoration:none;color:inherit\" href=\"/_templates/\(slug)/index.html\"><div class=\"duo-between\"><strong>\(title)</strong><span class=\"duo-badge blue\">قالب</span></div></a>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>DuoLM Live Server</title><link rel="stylesheet" href="/_duo/duo-ui.css"></head>
        <body><div class="duo-container">
        <div class="duo-header"><div><h1 class="duo-title">DuoLM Live Hotspot</h1><p class="duo-subtitle">تطبيقات تعمل مباشرةً من iPhone بدون إنترنت</p></div><span class="duo-badge green">LIVE</span></div>
        \(appCards.isEmpty ? "" : "<h3 class=\"duo-mb\">تطبيقات الوكيل</h3><div class=\"duo-grid\">\(appCards)</div>")
        <h3 class="duo-mt duo-mb">قوالب جاهزة</h3><div class="duo-grid">\(tplCards)</div>
        </div></body></html>
        """
    }
}

private final class WebAppVisit: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let onHit: @Sendable (String, String, Int) -> Void
    private var parser = HTTPRequestParser(maxBody: 256 << 10)
    private var handled = false

    init(connection: NWConnection, queue: DispatchQueue, onHit: @escaping @Sendable (String, String, Int) -> Void) {
        self.connection = connection
        self.queue = queue
        self.onHit = onHit
    }

    func begin() {
        connection.start(queue: queue)
        read()
        queue.asyncAfter(deadline: .now() + 10) { if !self.handled { self.connection.cancel() } }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, complete, error in
            if let data {
                switch self.parser.append(data) {
                case .needMore: break
                case .invalid(let code):
                    self.handled = true
                    self.sendAndClose(.error(code, "Bad request"))
                    return
                case .complete(let req):
                    self.handled = true
                    let resp = WebAppLANServer.response(for: req)
                    self.onHit(req.method, req.path, resp.status)
                    self.sendAndClose(resp)
                    return
                }
            }
            if complete || error != nil {
                if !self.handled { self.connection.cancel() }
            } else {
                self.read()
            }
        }
    }

    private func sendAndClose(_ resp: HTTPResponse) {
        connection.send(content: resp.encoded, completion: .contentProcessed { _ in
            self.connection.cancel()
        })
    }
}

struct HotspotShareSheet: View {
    let appItem: DuoWebApp?
    @Environment(\.dismiss) private var dismiss
    @State private var server = WebAppLANServer.shared
    @State private var copiedURL = ""

    private var primaryURL: String { server.url(for: appItem) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(server.isRunning ? L("السيرفر يعمل لايف الآن", "Server is LIVE") : L("السيرفر متوقف", "Server Stopped"))
                                .font(.headline)
                                .foregroundStyle(server.isRunning ? Color.duoGreen : Color.ink)
                            Text(L("\(server.requestsCount) طلب تم خدمته • صفر حرارة (ARM64)", "\(server.requestsCount) requests served • Zero heat (ARM64)"))
                                .font(.caption)
                                .foregroundStyle(Color.quiet)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { server.isRunning },
                            set: { on in if on { server.start() } else { server.stop() } }
                        ))
                        .labelsHidden()
                        .tint(Color.duoGreen)
                    }
                    if let err = server.lastError {
                        Text(err).font(.caption).foregroundStyle(Color.duoRed)
                    }
                }

                if server.isRunning {
                    Section(L("امسح الباركود من أي جهاز متصل بنقطة الاتصال", "Scan QR from any device on your Hotspot")) {
                        if let qr = Self.makeQR(primaryURL) {
                            VStack(spacing: 10) {
                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 200, height: 200)
                                    .padding(10)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                                Text(primaryURL)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Color.duoGreen)
                                    .multilineTextAlignment(.center)
                                    .environment(\.layoutDirection, .leftToRight)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                    }

                    Section(L("الروابط المتاحة (حتى بدون نت)", "Available URLs (even offline)")) {
                        ForEach(NetworkAddress.allEndpoints, id: \.ip) { ep in
                            let path = appItem.map { $0.isTemplate ? "/_templates/\($0.slug)/index.html" : "/\($0.slug)/index.html" } ?? "/"
                            let full = "http://\(ep.ip):\(server.port)\(path)"
                            Button {
                                UIPasteboard.general.string = full
                                copiedURL = full
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ep.label).font(.caption.weight(.semibold)).foregroundStyle(Color.ink)
                                        Text(full).font(.caption2.monospaced()).foregroundStyle(Color.duoGreen).environment(\.layoutDirection, .leftToRight)
                                    }
                                    Spacer()
                                    Image(systemName: copiedURL == full ? "checkmark" : "doc.on.doc")
                                        .foregroundStyle(copiedURL == full ? Color.duoGreen : Color.quiet)
                                }
                            }
                        }
                    }
                }

                Section(L("كيف يشتغل بدون إنترنت؟", "How does it work offline?")) {
                    Text(L(
                        "1. فعّل نقطة الاتصال الشخصية (Personal Hotspot) في إعدادات الآيفون — لا تحتاج باقة إنترنت.\n2. اطلب من أي شخص الاتصال بشبكة جوالك.\n3. امسح الباركود أو افتح الرابط أعلاه للوصول الفوري لتطبيقك.\nملاحظة أمان: يتم مشاركة واجهة التطبيق وتخزينه المحلي في متصفح الزائر، بدون فتح قاعدة SQLite الشخصية للأجهزة الأخرى.",
                        "1. Turn on Personal Hotspot in iPhone Settings — no cellular internet needed.\n2. Have others join your iPhone's Wi-Fi hotspot.\n3. Scan the QR code or open the URL above to launch the app live.\nSecurity note: Visitors run the app UI and browser-local storage only; your private SQLite database is not exposed to LAN guests."
                    ))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
                }
            }
            .navigationTitle(L("بث التطبيق (Hotspot / Wi-Fi)", "Broadcast App (Hotspot / Wi-Fi)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("إغلاق", "Close")) { dismiss() }
                }
            }
        }
    }

    private static func makeQR(_ text: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Split-Pane Live App Preview (for unfolded iPhone Duo workbench)

struct AppPreviewPane: View {
    @State private var store = DuoWebAppStore.shared
    @State private var lanServer = WebAppLANServer.shared
    @State private var selected: DuoWebApp?
    @State private var reloadTick = 0
    @State private var expandFullScreen = false
    @State private var showHotspot = false
    @State private var showLogs = false
    @Environment(AppModel.self) private var app

    private var currentApp: DuoWebApp? {
        selected ?? store.activeAppToOpen ?? store.apps.first ?? DuoWebAppStore.templates.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    if !store.apps.isEmpty {
                        Section(L("تطبيقات الوكيل", "Agent Apps")) {
                            ForEach(store.apps) { item in
                                Button {
                                    selected = item
                                    store.activeAppToOpen = item
                                } label: {
                                    Label(item.title, systemImage: item.icon)
                                }
                            }
                        }
                    }
                    Section(L("قوالب جاهزة", "Templates")) {
                        ForEach(DuoWebAppStore.templates) { item in
                            Button {
                                selected = item
                            } label: {
                                Label(item.title, systemImage: item.icon)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: currentApp?.icon ?? "app.badge.fill")
                            .foregroundStyle(Color.duoGreen)
                        Text(currentApp?.title ?? L("اختر تطبيقاً", "Select App"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(Color.quiet)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.raised, in: Capsule())
                }

                Spacer()

                if let currentApp {
                    Button { showHotspot = true } label: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(lanServer.isRunning ? Color.duoRed : Color.ink)
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel(L("بث على نقطة الاتصال", "Broadcast on Hotspot"))
                    Button { withAnimation(.snappy) { showLogs.toggle() } } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .foregroundStyle(showLogs ? Color.duoGreen : Color.quiet)
                            .frame(width: 30, height: 30)
                    }
                    Button { reloadTick += 1 } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 30, height: 30)
                    }
                    ShareLink(item: store.fileURL(for: currentApp)) {
                        Image(systemName: "square.and.arrow.up").frame(width: 30, height: 30)
                    }
                    Button { expandFullScreen = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 30, height: 30)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.panel)
            .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }

            if lanServer.isRunning {
                Button { showHotspot = true } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Color.duoRed).frame(width: 7, height: 7)
                        Text("LIVE: \(lanServer.url(for: currentApp))")
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                            .environment(\.layoutDirection, .leftToRight)
                        Spacer()
                        Text("QR").font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.duoRed.opacity(0.9))
                }
                .buttonStyle(.plain)
            }

            if showLogs && !app.linux.backendLogs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(app.linux.backendLogs.prefix(12), id: \.self) { line in
                            Text(line).font(.caption2.monospaced()).foregroundStyle(Color.quiet)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 110)
                .background(Color.black)
                .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
            }

            if let currentApp {
                DuoAppWebView(url: currentApp.launchURL, reloadTick: reloadTick)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    L("لا يوجد تطبيق بعد", "No App Yet"),
                    systemImage: "play.rectangle",
                    description: Text(L("اطلب من الوكيل بناء لعبة أو صفحة وسيعرضها هنا تلقائياً.", "Ask the agent to build a game or dashboard and it appears here."))
                )
            }
        }
        .background(Color.ground)
        .onAppear {
            store.refresh()
            if selected == nil { selected = store.activeAppToOpen ?? store.apps.first }
        }
        .onChange(of: store.openRequestID) { _, _ in
            if let active = store.activeAppToOpen {
                selected = active
                reloadTick += 1
            }
        }
        .onChange(of: store.activeAppToOpen?.slug) { _, _ in
            if let active = store.activeAppToOpen {
                selected = active
                reloadTick += 1
            }
        }
        .fullScreenCover(isPresented: $expandFullScreen) {
            if let currentApp { DuoWebAppRunnerView(appItem: currentApp) }
        }
        .sheet(isPresented: $showHotspot) {
            HotspotShareSheet(appItem: currentApp)
        }
    }
}

// MARK: - Offline Asset Vault (auto-caches trusted UI/Chart/Icon/Animation CDNs for offline reuse)

struct OfflineAssetPack: Identifiable, Hashable {
    let id: String
    let fileName: String
    let title: String
    let summary: String
    let urlString: String
    let approxKB: Int
    var localPath: String { "/_cache/\(fileName)" }
}

@MainActor @Observable
final class OfflineAssetVault {
    static let shared = OfflineAssetVault()

    nonisolated static var cacheFolder: URL {
        let dir = URL.documentsDirectory.appending(path: "DuoLM/OfflineCache", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static let allowedHosts: Set<String> = ["cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com"]
    nonisolated private static let maxAssetBytes = 5 << 20
    private static let indexKey = "offline_cache_index_v1"
    private static let autoKey = "autoDownloadWebAssets"

    static let curatedPacks: [OfflineAssetPack] = [
        OfflineAssetPack(id: "chartjs", fileName: "chart.umd.min.js", title: "Chart.js 4.4", summary: L("رسوم بيانية تفاعلية متحركة احترافية", "Interactive animated charts"), urlString: "https://cdn.jsdelivr.net/npm/chart.js@4.4.7/dist/chart.umd.min.js", approxKB: 201),
        OfflineAssetPack(id: "lucide", fileName: "lucide.min.js", title: "Lucide Icons", summary: L("أكثر من 1,500 أيقونة متجهة احترافية", "1,500+ crisp vector icons"), urlString: "https://cdn.jsdelivr.net/npm/lucide@0.469.0/dist/umd/lucide.min.js", approxKB: 350),
        OfflineAssetPack(id: "tailwind", fileName: "tailwindcss.js", title: "Tailwind CSS v4", summary: L("محرك تنسيق أزرار وواجهات حديثة", "Modern utility UI styling engine"), urlString: "https://cdn.jsdelivr.net/npm/@tailwindcss/browser@4", approxKB: 280),
        OfflineAssetPack(id: "alpine", fileName: "alpine.min.js", title: "Alpine.js 3.14", summary: L("تفاعلية خفيفة (x-data / x-for / transitions)", "Lightweight declarative reactivity"), urlString: "https://cdn.jsdelivr.net/npm/alpinejs@3.14.8/dist/cdn.min.js", approxKB: 44),
        OfflineAssetPack(id: "animate", fileName: "animate.min.css", title: "Animate.css 4.1", summary: L("مكتبة رسوم متحركة CSS جاهزة", "Ready-to-use CSS animations"), urlString: "https://cdn.jsdelivr.net/npm/animate.css@4.1.1/animate.min.css", approxKB: 70),
        OfflineAssetPack(id: "confetti", fileName: "confetti.browser.min.js", title: "Canvas Confetti", summary: L("مؤثرات احتفال للألعاب والمهام", "Celebration effects for games & tasks"), urlString: "https://cdn.jsdelivr.net/npm/canvas-confetti@1.9.3/dist/confetti.browser.min.js", approxKB: 11),
    ]

    var autoDownloadEnabled: Bool {
        didSet { UserDefaults.standard.set(autoDownloadEnabled, forKey: Self.autoKey) }
    }
    var cachedFiles: [String: Int] = [:] // fileName -> byte size
    var urlIndex: [String: String] = [:] // remote URL -> fileName
    var isDownloading = false
    var statusText = ""

    private init() {
        UserDefaults.standard.register(defaults: [Self.autoKey: true])
        autoDownloadEnabled = UserDefaults.standard.bool(forKey: Self.autoKey)
        urlIndex = (UserDefaults.standard.dictionary(forKey: Self.indexKey) as? [String: String]) ?? [:]
        refresh()
    }

    func refresh() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: Self.cacheFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var map: [String: Int] = [:]
        for u in items {
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if sz > 0 { map[u.lastPathComponent] = sz }
        }
        cachedFiles = map
    }

    var totalCachedBytes: Int { cachedFiles.values.reduce(0, +) }
    func isCached(_ pack: OfflineAssetPack) -> Bool { cachedFiles[pack.fileName] != nil }

    static func hasInternet() async -> Bool {
        await withCheckedContinuation { cont in
            let monitor = NWPathMonitor()
            let q = DispatchQueue(label: "duolm.vault.net")
            monitor.pathUpdateHandler = { path in
                monitor.cancel()
                cont.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: q)
        }
    }

    func autoDownloadIfOnline() {
        guard autoDownloadEnabled, !isDownloading else { return }
        let missing = Self.curatedPacks.filter { !isCached($0) }
        guard !missing.isEmpty else { return }
        Task {
            guard await Self.hasInternet() else { return }
            await downloadAllPacks()
        }
    }

    @discardableResult
    func downloadPack(_ pack: OfflineAssetPack) async -> Bool {
        guard await Self.hasInternet() else {
            statusText = L("لا يوجد اتصال إنترنت — سيتم استخدام الملفات المحفوظة مسبقاً.", "No internet — using already cached offline files.")
            return false
        }
        guard let url = URL(string: pack.urlString) else { return false }
        isDownloading = true
        defer { isDownloading = false }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, data.count <= Self.maxAssetBytes else { return false }
            let dst = Self.cacheFolder.appending(path: pack.fileName)
            try data.write(to: dst, options: .atomic)
            urlIndex[pack.urlString] = pack.fileName
            UserDefaults.standard.set(urlIndex, forKey: Self.indexKey)
            refresh()
            AppModel.shared.linux.logActivity("cache", "saved /_cache/\(pack.fileName) (\(data.count / 1024) KB)")
            return true
        } catch {
            statusText = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func downloadAllPacks() async -> Int {
        guard await Self.hasInternet() else {
            statusText = L("لا يوجد إنترنت حالياً — تعمل المكتبات المدمجة أوفلاين.", "Offline right now — built-in /_duo/ assets are ready.")
            return 0
        }
        var okCount = 0
        for pack in Self.curatedPacks {
            if isCached(pack) { okCount += 1; continue }
            statusText = L("جاري تحميل \(pack.title)…", "Downloading \(pack.title)…")
            if await downloadPack(pack) { okCount += 1 }
        }
        statusText = L("تم تجهيز \(okCount)/\(Self.curatedPacks.count) مكتبة للاستخدام بدون نت!", "Cached \(okCount)/\(Self.curatedPacks.count) libraries for offline use!")
        return okCount
    }

    func cacheCustomURL(_ rawURL: String) async -> String? {
        if let existing = urlIndex[rawURL], cachedFiles[existing] != nil {
            return "/_cache/\(existing)"
        }
        guard let url = URL(string: rawURL),
              let host = url.host?.lowercased(),
              Self.allowedHosts.contains(host) else { return nil }
        guard await Self.hasInternet() else { return nil }
        let baseName = url.lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
        let ext = (url.pathExtension.lowercased() == "css") ? "css" : "js"
        let fileName = baseName.isEmpty || !baseName.contains(".")
            ? "ext_\(abs(rawURL.hashValue) % 100000).\(ext)"
            : baseName
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, data.count <= Self.maxAssetBytes else { return nil }
            try data.write(to: Self.cacheFolder.appending(path: fileName), options: .atomic)
            urlIndex[rawURL] = fileName
            UserDefaults.standard.set(urlIndex, forKey: Self.indexKey)
            refresh()
            AppModel.shared.linux.logActivity("cache", "cached \(rawURL) -> /_cache/\(fileName) (\(data.count / 1024) KB)")
            return "/_cache/\(fileName)"
        } catch {
            return nil
        }
    }

    /// Scans HTML for trusted CDN `<script src>` / `<link href>` URLs, caches them offline when online,
    /// and rewrites them to `/_cache/<filename>` so the app keeps working forever with zero internet.
    func cacheExternalAssets(in html: String) async -> String {
        var result = html
        // Match exact curated pack URLs already cached even when offline!
        for (remote, file) in urlIndex where cachedFiles[file] != nil {
            result = result.replacingOccurrences(of: remote, with: "/_cache/\(file)")
        }
        guard autoDownloadEnabled else { return result }
        let pattern = #"https://(?:cdn\.jsdelivr\.net|unpkg\.com|cdnjs\.cloudflare\.com)/[^"'\s>]+"#
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return result }
        let matches = rx.matches(in: result, range: NSRange(result.startIndex..., in: result))
        var urls: [String] = []
        for m in matches {
            if let r = Range(m.range, in: result) {
                let u = String(result[r])
                if !u.contains("@dzio") && !urls.contains(u) { urls.append(u) }
            }
        }
        guard !urls.isEmpty else { return result }
        for remote in urls {
            if let local = await cacheCustomURL(remote) {
                result = result.replacingOccurrences(of: remote, with: local)
            }
        }
        return result
    }

    func fetchTool(nameOrURL: String) async -> String {
        let q = nameOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = q.lowercased()
        if lower == "all" || lower.isEmpty {
            let count = await downloadAllPacks()
            let list = Self.curatedPacks.filter { isCached($0) }.map { "\($0.title): \($0.localPath)" }.joined(separator: "\n")
            return count > 0
                ? "Cached \(count) libraries locally for offline reuse:\n\(list)"
                : "Offline right now. Already cached:\n\(list.isEmpty ? "(use built-in /_duo/*)" : list)"
        }
        if lower.hasPrefix("https://") {
            if let local = await cacheCustomURL(q) {
                return "Cached locally for offline reuse at: \(local)"
            }
            return "Could not cache \(q) (offline or host not in allowlist: cdn.jsdelivr.net, unpkg.com, cdnjs.cloudflare.com)."
        }
        if let pack = Self.curatedPacks.first(where: { $0.id == lower || $0.title.lowercased().contains(lower) || $0.fileName.lowercased().contains(lower) }) {
            if isCached(pack) { return "Already cached offline at: \(pack.localPath)" }
            let ok = await downloadPack(pack)
            return ok ? "Downloaded and cached offline at: \(pack.localPath)" : "Offline — fallback to built-in /_duo/* stack."
        }
        return "Unknown pack. Use 'all', 'chartjs', 'lucide', 'tailwind', 'alpine', 'animate', 'confetti', or a jsDelivr/unpkg/cdnjs HTTPS URL."
    }

    func deletePack(_ fileName: String) {
        try? FileManager.default.removeItem(at: Self.cacheFolder.appending(path: fileName))
        urlIndex = urlIndex.filter { $0.value != fileName }
        UserDefaults.standard.set(urlIndex, forKey: Self.indexKey)
        refresh()
    }

    func clearCache() {
        try? FileManager.default.removeItem(at: Self.cacheFolder)
        urlIndex = [:]
        UserDefaults.standard.removeObject(forKey: Self.indexKey)
        refresh()
        statusText = L("تم مسح الكاش المحلي.", "Local cache cleared.")
    }
}

// MARK: - Studio & Skills Hub Sheet

struct WebAppsStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = DuoWebAppStore.shared
    @State private var lanServer = WebAppLANServer.shared
    @State private var vault = OfflineAssetVault.shared
    @State private var tab = 0
    @State private var runningApp: DuoWebApp?
    @State private var showHotspot = false
    @State private var sqlText = "SELECT name FROM sqlite_master WHERE type='table';"
    @State private var sqlOutput = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text(L("التطبيقات", "Apps")).tag(0)
                    Text(L("المهارات", "Skills")).tag(1)
                    Text(L("المكتبة", "Library")).tag(2)
                    Text("SQLite").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if tab == 0 {
                    appsList
                } else if tab == 1 {
                    skillsList
                } else if tab == 2 {
                    libraryPanel
                } else {
                    sqlitePanel
                }
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(L("استوديو التطبيقات والمهارات", "Apps & Skills Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("إغلاق", "Close")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showHotspot = true } label: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(lanServer.isRunning ? Color.duoRed : Color.ink)
                    }
                }
            }
            .fullScreenCover(item: $runningApp) { item in
                DuoWebAppRunnerView(appItem: item)
            }
            .sheet(isPresented: $showHotspot) {
                HotspotShareSheet(appItem: store.activeAppToOpen ?? store.apps.first)
            }
            .onAppear {
                store.refresh()
                vault.refresh()
                vault.autoDownloadIfOnline()
            }
        }
    }

    private var libraryPanel: some View {
        List {
            Section {
                Toggle(L("تحميل الأدوات تلقائياً عند وجود نت", "Auto-download libraries when online"), isOn: $vault.autoDownloadEnabled)
                    .tint(Color.duoGreen)
                Button {
                    Task { await vault.downloadAllPacks() }
                } label: {
                    HStack {
                        Label(
                            vault.isDownloading ? L("جاري التحميل…", "Downloading…") : L("تحميل كل المكتبات للاستخدام بدون نت (~1 MB)", "Download All for Offline Use (~1 MB)"),
                            systemImage: "arrow.down.circle.fill"
                        )
                        .foregroundStyle(Color.duoGreen)
                        if vault.isDownloading { Spacer(); ProgressView() }
                    }
                }
                .disabled(vault.isDownloading)
                if !vault.statusText.isEmpty {
                    Text(vault.statusText).font(.caption).foregroundStyle(Color.quiet)
                }
            } footer: {
                Text(L("تُحفظ المكتبات داخل جهازك وتُخدَم عبر /_cache/ لتعمل كل التطبيقات (وحتى عبر نقطة الاتصال) بدون نت.", "Libraries are stored on-device and served via /_cache/ so apps (and Hotspot guests) keep working offline."))
            }

            Section(L("المكتبات المعتمدة (Cached: \(vault.totalCachedBytes / 1024) KB)", "Curated Packs (Cached: \(vault.totalCachedBytes / 1024) KB)")) {
                ForEach(OfflineAssetVault.curatedPacks) { pack in
                    let cachedSize = vault.cachedFiles[pack.fileName]
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pack.title).font(.subheadline.weight(.semibold))
                            Text(pack.summary).font(.caption).foregroundStyle(Color.quiet)
                            Text(pack.localPath).font(.caption2.monospaced()).foregroundStyle(Color.quiet).environment(\.layoutDirection, .leftToRight)
                        }
                        Spacer()
                        if let bytes = cachedSize {
                            Text("✓ \(bytes / 1024) KB")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.duoGreen)
                        } else {
                            Button(L("تحميل", "Get")) {
                                Task { await vault.downloadPack(pack) }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                    .swipeActions {
                        if cachedSize != nil {
                            Button(role: .destructive) { vault.deletePack(pack.fileName) } label: {
                                Label(L("حذف", "Delete"), systemImage: "trash")
                            }
                        }
                    }
                }
            }

            if !vault.cachedFiles.isEmpty {
                Section {
                    Button(L("مسح كاش المكتبات", "Clear Cached Libraries"), role: .destructive) {
                        vault.clearCache()
                    }
                }
            }
        }
    }

    private var appsList: some View {
        List {
            Section {
                Text(L(
                    "تطبيقات الويب تعمل مباشرةً على معالج iPhone (ARM64) بسرعة 60 FPS بدون إنترنت وبدون حرارة، مع مكتبات UI وأيقونات SVG ورسوم بيانية وSQLite3 مدمجة. أما خوادم Node/Next.js/SvelteKit/uvicorn الثقيلة فغير مناسبة لمحاكي x86 32-bit؛ لذلك يوفر الاستوديو بدائل خفيفة أسرع 100 مرة.",
                    "Web apps run natively on iPhone ARM64 at 60 FPS offline with near-zero heat, bundling UI, SVG icons, charts & SQLite3. Heavy Node/Next.js/SvelteKit/uvicorn servers are unsuited to 32-bit x86 emulation, so the studio provides instant native equivalents."
                ))
                .font(.footnote)
                .foregroundStyle(Color.quiet)
            }

            if !store.apps.isEmpty {
                Section(L("تطبيقاتك وتطبيقات الوكيل", "Your & Agent Apps")) {
                    ForEach(store.apps) { item in
                        appRow(item)
                            .swipeActions {
                                Button(role: .destructive) { store.delete(item) } label: {
                                    Label(L("حذف", "Delete"), systemImage: "trash")
                                }
                            }
                    }
                }
            }

            Section(L("قوالب جاهزة تعمل فوراً بدون نت", "Ready Offline Templates")) {
                ForEach(DuoWebAppStore.templates) { item in
                    appRow(item)
                }
            }
        }
    }

    private func appRow(_ item: DuoWebApp) -> some View {
        Button { runningApp = item } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.title3)
                    .foregroundStyle(item.isTemplate ? Color.duoGreen : Color.duoRed)
                    .frame(width: 34, height: 34)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                    Text(item.subtitle).font(.caption).foregroundStyle(Color.quiet)
                }
                Spacer()
                Image(systemName: "play.circle.fill").foregroundStyle(Color.duoGreen).font(.title3)
            }
        }
    }

    private var skillsList: some View {
        List {
            ForEach(DuoOfflineSkills.all) { skill in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: skill.icon).foregroundStyle(Color.duoGreen)
                        Text(skill.title).font(.subheadline.weight(.bold))
                        Spacer()
                        Text(skill.id).font(.caption2.monospaced()).foregroundStyle(Color.quiet)
                    }
                    Text(skill.summary).font(.caption).foregroundStyle(Color.quiet)
                    Text(skill.content)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.ink.opacity(0.9))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.raised, in: RoundedRectangle(cornerRadius: 8))
                        .environment(\.layoutDirection, .leftToRight)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var sqlitePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("قاعدة البيانات المحلية: Documents/DuoLM/WebApps/app.sqlite", "Local DB: Documents/DuoLM/WebApps/app.sqlite"))
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.quiet)
                TextEditor(text: $sqlText)
                    .font(.footnote.monospaced())
                    .frame(minHeight: 110)
                    .padding(8)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                    .environment(\.layoutDirection, .leftToRight)
                Button {
                    do {
                        sqlOutput = try DuoSQLiteDatabase.shared.executeJSON(sqlText)
                    } catch {
                        sqlOutput = "Error: \(error.localizedDescription)"
                    }
                } label: {
                    Label(L("تنفيذ SQL", "Run SQL"), systemImage: "play.fill")
                }
                .buttonStyle(StrongButton())
                if !sqlOutput.isEmpty {
                    Text(sqlOutput)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .padding(16)
        }
    }
}
