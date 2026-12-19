import SwiftUI
import UIKit

struct LinuxView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmsErase = false
    private let keys: [(String, String)] = [("esc", "\u{1B}"), ("tab", "\t"), ("^C", "\u{03}"), ("^D", "\u{04}"), ("^Z", "\u{1A}"), ("↑", "\u{1B}[A"), ("↓", "\u{1B}[B"), ("←", "\u{1B}[D"), ("→", "\u{1B}[C"), ("|", "|"), ("/", "/"), ("-", "-"), ("~", "~")]

    var body: some View {
        VStack(spacing: 0) {
            switch app.linux.state {
            case .off: start(L("لينكس مصغّر (Alpine 3.22) جاهز بدون نت مع Python 3.12 وFlask وJinja2 وRequests وPyYAML وpytest وSQLite 3 وjq وBash وnano.\nيشتغل تلقائياً ويعرض الأوامر لحظياً عندما ينفذ الوكيل أمراً في لينكس، ويتوقف مؤقتاً عند عدم الاستخدام.",
                               "Built-in Alpine 3.22 Linux ready offline with Python 3.12, Flask, Jinja2, Requests, PyYAML, pytest, SQLite 3, jq, Bash, and nano.\nStarts automatically and streams commands live when the agent runs Linux tools; auto-pauses when idle."))
            case .stopped(let why): start(why)
            case .starting, .ready:
                statusBar
                TerminalView(machine: app.linux)
                    .overlay(alignment: .topTrailing) { if app.linux.state == .starting { DuoDot(size: 20, live: true).padding(12) } }
                if let address = app.linux.exposedAddress {
                    Text(address).font(.footnote.monospaced()).textSelection(.enabled).foregroundStyle(.white).padding(8).frame(maxWidth: .infinity).background(Color.duoRed)
                }
                keyRow
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { app.linux.setVisible(true) }
        .onDisappear { app.linux.setVisible(false) }
        .confirmationDialog(L("يمسح كل ما ثبّتّه وكتبته في لينكس.", "This erases everything you installed and wrote in Linux."), isPresented: $confirmsErase, titleVisibility: .visible) {
            Button(L("امسح وابدأ من جديد", "Erase and start over"), role: .destructive) { app.linux.eraseAndRestart() }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(app.linux.isPaused ? Color.orange : (app.linux.state == .starting ? Color.quiet : Color.duoGreen))
                .frame(width: 8, height: 8)
            Text(app.linux.state == .starting
                 ? L("جاري الإقلاع…", "Booting…")
                 : (app.linux.isPaused
                    ? L("متوقف مؤقتاً (توفير الحرارة)", "Paused (saving heat)")
                    : (app.linux.isRunningCommand
                       ? L("ينفّذ أمراً…", "Running command…")
                       : L("جاهز • Python • Flask • SQLite • jq", "Ready • Python • Flask • SQLite • jq"))))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.ink)
            Spacer()
            if app.linux.state == .ready {
                Button {
                    if app.linux.isPaused { app.linux.resume() } else { app.linux.pause() }
                } label: {
                    Label(app.linux.isPaused ? L("استئناف", "Resume") : L("إيقاف مؤقت", "Pause"),
                          systemImage: app.linux.isPaused ? "play.fill" : "pause.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.raised, in: Capsule())
                        .foregroundStyle(Color.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.panel)
        .environment(\.layoutDirection, AppLanguage.isRTL ? .rightToLeft : .leftToRight)
    }

    private func start(_ text: String) -> some View {
        VStack(spacing: 22) {
            Text(text).multilineTextAlignment(.center).foregroundStyle(Color.quiet)
                .environment(\.layoutDirection, AppLanguage.isArabic ? .rightToLeft : .leftToRight)
            Button(L("شغّل لينكس", "Start Linux")) { app.linux.start(memoryMB: app.settings.linuxMemoryMB) }.buttonStyle(StrongButton()).frame(maxWidth: 280)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var keyRow: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(keys, id: \.0) { name, code in
                        Button(name) { app.linux.type(code) }
                            .font(.footnote.monospaced()).foregroundStyle(Color.ink)
                            .frame(minWidth: 40, minHeight: 40).background(Color.raised, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                .padding(.horizontal, 8)
            }
            Menu {
                Button(L("احفظ التغييرات", "Save changes"), systemImage: "internaldrive") { Task { await app.linux.save() } }
                Button(L("أدخل ملفًا إلى ‎/root", "Bring a file into /root"), systemImage: "square.and.arrow.down") {
                    SystemDocumentPicker.shared.present(allowsMultiple: false) { urls in
                        guard let url = urls.first else { return }
                        Task.detached(priority: .userInitiated) {
                            let scoped = url.startAccessingSecurityScopedResource()
                            let data = try? Data(contentsOf: url)
                            if scoped { url.stopAccessingSecurityScopedResource() }
                            let raw = url.lastPathComponent
                            let clean = raw.count > 9 && raw[raw.index(raw.startIndex, offsetBy: 8)] == "_"
                                ? String(raw.dropFirst(9)) : raw
                            guard let data, data.count < 64 << 20 else {
                                await MainActor.run { app.problem = L("حد الملف 64 MB.", "The limit is 64 MB per file.") }
                                return
                            }
                            let r = await app.linux.put(data, at: "/root/" + clean)
                            if r.failed { await MainActor.run { app.problem = r.text } }
                        }
                    }
                }
                Button(L("أوقف لينكس", "Stop Linux"), systemImage: "power") { Task { await app.linux.save(); app.linux.stop() } }
                Button(L("امسح وابدأ من جديد", "Erase and start over"), systemImage: "trash", role: .destructive) { confirmsErase = true }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(Color.ink) }
                .accessibilityLabel(L("خيارات لينكس", "Linux options"))
        }
        .padding(.vertical, 6)
    }
}

/// Shows the machine's screen. The machine keeps its own view, so folding the phone moves the same terminal instead of restarting it.
private struct TerminalView: UIViewRepresentable {
    var machine: LinuxMachine

    func makeCoordinator() -> LinuxMachine { machine }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { machine.show(in: view) }
    static func dismantleUIView(_ view: UIView, coordinator: LinuxMachine) { if !view.subviews.isEmpty { coordinator.park() } }
}
