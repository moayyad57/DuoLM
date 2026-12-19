import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var token = Keychain.read("hfToken") ?? ""
    #if DEBUG
    @State private var showSupport = false
    #endif
    @State private var showMCP = false
    @State private var showIntelligence = false
    @State private var showScheduledTasks = false

    var body: some View {
        @Bindable var settings = app.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                #if DEBUG
                Panel {
                    Button {
                        showSupport = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "heart.fill")
                                .font(.title3)
                                .foregroundStyle(Color.duoRed)
                                .frame(width: 40, height: 40)
                                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("ادعمني", "Support Me"))
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                Text(L("ادعم تطوير DuoLM بـ 5 دولار أو أكثر عبر باي لينك", "Support DuoLM with $5 or more via Paylink"))
                                    .font(.footnote)
                                    .foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            Image(systemName: AppLanguage.isArabic ? "chevron.left" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quiet)
                        }
                    }
                    .buttonStyle(.plain)
                }
                #else
                Panel {
                    Link(destination: URL(string: "https://moayyad57.github.io/DuoLM/")!) {
                        HStack(spacing: 12) {
                            Image(systemName: "safari.fill")
                                .font(.title3)
                                .foregroundStyle(Color.duoGreen)
                                .frame(width: 40, height: 40)
                                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("المشروع على GitHub", "DuoLM on GitHub"))
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                Text(L("صفحة المشروع، الدليل، الأداء، والتواصل مع المطور", "Project page, guide, benchmarks, and developer contact"))
                                    .font(.footnote)
                                    .foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            Image(systemName: AppLanguage.isRTL ? "chevron.left" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quiet)
                        }
                    }
                    .buttonStyle(.plain)
                }
                #endif
                Panel {
                    Button {
                        showIntelligence = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "brain.head.profile")
                                .font(.title3)
                                .foregroundStyle(Color.ink)
                                .frame(width: 40, height: 40)
                                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("الذاكرة، RAG، هندسة الأوامر، والتدريب", "Memory, RAG, Prompts & Training"))
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                Text(L("ذاكرة دائمة • ضغط الكاش • مراقبة الحرارة/الرام • Unsloth & MTP", "Persistent memory • Cache guard • Thermal/RAM • Unsloth & MTP"))
                                    .font(.footnote)
                                    .foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            Image(systemName: AppLanguage.isRTL ? "chevron.left" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quiet)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Panel {
                    Text(L("اللغة", "Language")).font(.headline)
                    Picker(L("لغة التطبيق", "App Language"), selection: $settings.appLanguageCode) {
                        ForEach(SupportedLanguage.allCases) { lang in
                            Text(lang.nativeName).tag(lang.rawValue)
                        }
                    }
                    Text(L("يدعم التطبيق لغة النظام مع خيار التغيير الفوري بين 14 لغة وحفظ آخر اختيار تلقائياً.",
                           "Follows system language by default or switch anytime across 14 world languages (saved automatically)."))
                        .font(.footnote)
                        .foregroundStyle(Color.quiet)
                }
                Panel {
                    Button {
                        showMCP = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "link.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.duoGreen)
                                .frame(width: 40, height: 40)
                                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("الربط و MCP (GitHub / Drive)", "Integrations & MCP (GitHub / Drive)"))
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                Text(L("إعداد مفاتيح وخوادم MCP للوصول إلى GitHub وGoogle Drive", "Configure MCP servers and tokens for GitHub & Google Drive"))
                                    .font(.footnote)
                                    .foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            Image(systemName: AppLanguage.isArabic ? "chevron.left" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quiet)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Panel {
                    Text(L("الوكيل", "Agent")).font(.headline)
                    Toggle(L("يستخدم الأدوات", "Uses tools"), isOn: $settings.agentMode)
                        .tint(Color.duoGreen)
                    #if DEBUG
                    Toggle(isOn: $settings.keepTaskAliveInBackground) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("أكمل المهمة بالخلفية (حتى عند قفل الشاشة)", "Keep running task in background"))
                            Text(L("يحاول إكمال المهمة الحالية بالصوت الصامت على المعالج عند الخروج أو قفل الشاشة.",
                                   "Keeps the active task running on CPU via background audio when locked/minimized."))
                                .font(.caption).foregroundStyle(Color.quiet)
                        }
                    }
                    .tint(Color.duoGreen)
                    #endif
                    Button {
                        showScheduledTasks = true
                    } label: {
                        HStack {
                            Label(L("المهام المؤتمتة المجدولة", "Scheduled Automated Tasks"), systemImage: "calendar.badge.clock")
                                .foregroundStyle(Color.ink)
                            Spacer()
                            Image(systemName: AppLanguage.isRTL ? "chevron.left" : "chevron.right")
                                .font(.footnote).foregroundStyle(Color.quiet)
                        }
                        .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    Picker(L("سياسة الموافقة على الأوامر", "Approval Policy"), selection: Binding(
                        get: { settings.approvalMode },
                        set: { settings.approvalMode = $0 }
                    )) {
                        ForEach(ApprovalMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(L("اختر «اسأل قبل كل أمر»، أو «ذكي» (الأوامر الحساسة فقط)، أو «السماح دائماً».",
                           "Choose Ask Before Every Action, Smart (sensitive only), or Always Allow."))
                        .font(.footnote).foregroundStyle(Color.quiet)
                    if !settings.alwaysAllowedTools.isEmpty {
                        HStack {
                            Text(L("أدوات مسموح بها دائماً: \(settings.alwaysAllowedTools.count)",
                                   "Always-allowed tools: \(settings.alwaysAllowedTools.count)"))
                                .font(.caption).foregroundStyle(Color.duoGreen)
                            Spacer()
                            Button(L("إعادة ضبط", "Reset")) { settings.resetAlwaysAllowedTools() }
                                .font(.caption).foregroundStyle(Color.duoRed)
                        }
                    }
                    Text(L("معلومات عنك يعرفها دائمًا", "What it should always know about you")).font(.footnote).foregroundStyle(Color.quiet)
                    TextField(L("اسمك، شغلك، أسلوب الرد اللي تفضله", "Your name, your work, how you like answers"), text: $settings.personalNote, axis: .vertical).lineLimit(2...6)
                        .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                }
                Panel {
                    Text(L("النموذج", "Model")).font(.headline)
                    Toggle(L("يفكّر قبل الرد", "Thinks before answering"), isOn: $settings.thinking)
                        .tint(Color.duoGreen)
                    Picker(L("السياق", "Context"), selection: $settings.contextTokens) {
                        ForEach([4096, 8192, 16384, 32768, 65536], id: \.self) { Text("\($0 / 1024)K").tag($0) }
                    }
                    Text(L("السياق الأكبر يأخذ ذاكرة أكثر، ويطبّق عند تحميل النموذج.", "A larger context takes more memory. It applies when a model is loaded.")).font(.footnote).foregroundStyle(Color.quiet)
                    VStack(alignment: .leading) {
                        Text(L("الحرارة \(settings.temperature.formatted(.number.precision(.fractionLength(1))))", "Temperature \(settings.temperature.formatted(.number.precision(.fractionLength(1))))"))
                        Slider(value: $settings.temperature, in: 0...1.5, step: 0.1)
                    }
                    Toggle(L("يقرأ الردود بصوت", "Reads answers aloud"), isOn: $settings.speakReplies)
                        .tint(Color.duoGreen)
                }
                Panel {
                    Text(L("لينكس", "Linux")).font(.headline)
                    Picker(L("الذاكرة", "Memory"), selection: $settings.linuxMemoryMB) { ForEach([128, 256, 512, 768], id: \.self) { Text("\($0) MB").tag($0) } }
                }
                Panel {
                    Text("Hugging Face").font(.headline)
                    SecureField(L("رمز الوصول، للنماذج المقيّدة فقط", "Access token, only for gated models"), text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                        .onChange(of: token) { _, new in Keychain.write("hfToken", new.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Wordmark(height: 18)
                    Text(L("كل شي يشتغل على جوالك. لا حساب ولا تتبّع. الإنترنت فقط لتنزيل النماذج، ولصفحات الويب، ولينكس إذا استخدمه.",
                           "Everything runs on your phone. No account, no tracking. The internet is used only to download models, for web pages, and by Linux when it needs it."))
                        .font(.footnote).foregroundStyle(Color.quiet)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("تطوير: مؤيد خياط (Moayyad Khayyat) — جميع الحقوق محفوظة © 2026",
                               "Developed by Moayyad Khayyat — All rights reserved © 2026"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.ink)
                        HStack(spacing: 14) {
                            Link(L("صفحة المشروع والدليل", "Project Page & Guide"),
                                 destination: URL(string: "https://moayyad57.github.io/DuoLM/")!)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.duoGreen)
                            Link("GitHub",
                                 destination: URL(string: "https://github.com/moayyad57/DuoLM")!)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.duoGreen)
                            Link(L("سياسة الخصوصية", "Privacy Policy"),
                                 destination: URL(string: "https://moayyad57.github.io/DuoLM/#privacy")!)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.duoGreen)
                        }
                        Link(L("للتواصل: Contact@mkh.sa", "Contact: Contact@mkh.sa"),
                             destination: URL(string: "mailto:Contact@mkh.sa")!)
                            .font(.caption)
                            .foregroundStyle(Color.quiet)
                    }
                    .padding(.top, 2)
                    Text(licenses).font(.caption2).foregroundStyle(Color.quiet).environment(\.layoutDirection, .leftToRight)
                }
                .padding(.top, 10)
            }
            .padding(16)
        }
        .background(Color.ground)
        .scrollDismissesKeyboard(.interactively)
        #if DEBUG
        .sheet(isPresented: $showSupport) {
            SupportView()
        }
        #endif
        .sheet(isPresented: $showMCP) {
            MCPIntegrationsView()
        }
        .sheet(isPresented: $showIntelligence) {
            IntelligenceHubView()
        }
        .sheet(isPresented: $showScheduledTasks) {
            ScheduledTasksView()
        }
    }

    private let licenses = """
    llama.cpp (MIT). llama.swift (MIT). xn-ptts (MIT/Apache-2.0). phonon-40m-ar (CC BY-NC 4.0). ml-stable-diffusion (MIT). v86 (BSD-2-Clause). xterm.js (MIT). Linux kernel 6.12 (GPL-2.0). Alpine Linux, BusyBox (GPL-2.0), musl (MIT), Python 3.12 (PSF-2.0), SQLite (Public Domain), jq (MIT), bash/nano (GPL-3.0+), Flask/Jinja2/Werkzeug (BSD-3-Clause), Requests (Apache-2.0), PyYAML/pytest (MIT). SeaBIOS (LGPL-3.0). \
    Full texts and source code links: NOTICES.md in the project repository.
    """
}

/// Configuration sheet for GitHub, Google Drive, and custom MCP servers.
/// Tokens are stored securely in the device Keychain.
struct MCPIntegrationsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var githubToken = Keychain.read("githubToken") ?? ""
    @State private var gdriveToken = Keychain.read("gdriveToken") ?? ""
    @State private var customMCPToken = Keychain.read("customMCPToken") ?? ""

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Panel {
                        HStack {
                            Label("GitHub MCP", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.headline)
                            Spacer()
                            statusBadge(enabled: settings.githubMCPEnabled, hasToken: !githubToken.isEmpty)
                        }
                        Toggle(L("تفعيل ربط GitHub", "Enable GitHub MCP"), isOn: $settings.githubMCPEnabled)
                            .tint(Color.duoGreen)
                        Text(L("رابط خادم MCP", "MCP server URL"))
                            .font(.caption).foregroundStyle(Color.quiet)
                        TextField("https://api.githubcopilot.com/mcp/", text: $settings.githubMCPURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                        Text(L("رمز الوصول الشخصي (GitHub Token)", "Personal Access Token (GitHub)"))
                            .font(.caption).foregroundStyle(Color.quiet)
                        SecureField("ghp_xxxxxxxxxxxx", text: $githubToken)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            .onChange(of: githubToken) { _, new in
                                Keychain.write("githubToken", new.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                    }

                    Panel {
                        HStack {
                            Label("Google Drive MCP", systemImage: "externaldrive.badge.icloud")
                                .font(.headline)
                            Spacer()
                            statusBadge(enabled: settings.gdriveMCPEnabled, hasToken: !gdriveToken.isEmpty)
                        }
                        Toggle(L("تفعيل ربط Google Drive", "Enable Google Drive MCP"), isOn: $settings.gdriveMCPEnabled)
                            .tint(Color.duoGreen)
                        Text(L("رابط خادم Google Drive MCP", "Google Drive MCP server URL"))
                            .font(.caption).foregroundStyle(Color.quiet)
                        TextField("https://your-mcp-server.example/gdrive", text: $settings.gdriveMCPURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                        Text(L("رمز الوصول (OAuth Token)", "Access Token (OAuth)"))
                            .font(.caption).foregroundStyle(Color.quiet)
                        SecureField("ya29.xxxxxxxxxxxx", text: $gdriveToken)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            .onChange(of: gdriveToken) { _, new in
                                Keychain.write("gdriveToken", new.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                    }

                    Panel {
                        Text(L("خادم MCP مخصص (اختياري)", "Custom MCP server (optional)"))
                            .font(.headline)
                        TextField("https://your-mcp-server.example/mcp", text: $settings.customMCPURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                        SecureField(L("Bearer Token (اختياري)", "Bearer Token (optional)"), text: $customMCPToken)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(12).background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                            .onChange(of: customMCPToken) { _, new in
                                Keychain.write("customMCPToken", new.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                    }

                    Text(L(
                        "جميع الرموز تُحفظ محليًا بشكل مشفّر داخل Keychain في جهازك ولا تُرسل لأي طرف ثالث.",
                        "All tokens are stored securely in your device's local Keychain and never shared with any third party."
                    ))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
                    .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L("الربط و MCP", "Integrations & MCP"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("تم", "Done")) { dismiss() }
                }
            }
        }
    }

    private func statusBadge(enabled: Bool, hasToken: Bool) -> some View {
        let ready = enabled && hasToken
        return Text(ready ? L("جاهز", "Ready") : L("غير مضبوط", "Not set"))
            .font(.caption.weight(.medium))
            .foregroundStyle(ready ? Color.duoGreen : Color.quiet)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.raised, in: Capsule())
    }
}

struct ScheduledTaskItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var prompt: String
    var fireDate: Date
    var repeatsDaily: Bool
}

/// Manages scheduled automated prompts triggered via local iOS notifications.
struct ScheduledTasksView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tasks: [ScheduledTaskItem] = []
    @State private var title = ""
    @State private var prompt = ""
    @State private var date = Date().addingTimeInterval(3600)
    @State private var repeatsDaily = false
    @State private var statusMessage: String?

    private let storeKey = "duolm_scheduled_tasks"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Panel {
                        Text(L("جدولة مهمة مؤتمتة جديدة", "Schedule Automated Task")).font(.headline)
                        TextField(L("عنوان المهمة", "Task title"), text: $title)
                            .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                        TextField(L("أمر الوكيل المطلوب تنفيذه…", "Prompt for the agent…"), text: $prompt, axis: .vertical)
                            .lineLimit(2...4)
                            .padding(10).background(Color.raised, in: RoundedRectangle(cornerRadius: 10))
                        DatePicker(L("الوقت والتاريخ", "Date & Time"), selection: $date, in: Date()...)
                        Toggle(L("تكرار يومي", "Repeat daily"), isOn: $repeatsDaily).tint(Color.duoGreen)
                        Button {
                            schedule()
                        } label: {
                            Text(L("حفظ وجدولة المهمة", "Save & Schedule Task"))
                        }
                        .buttonStyle(StrongButton())
                        .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let statusMessage {
                            Text(statusMessage).font(.caption).foregroundStyle(Color.duoGreen)
                        }
                    }

                    Text(L(
                        "ملاحظة iOS: يمنع النظام تشغيل نماذج الذكاء الاصطناعي في الخلفية بوقت دقيق عند إغلاق التطبيق، لذلك يتم إرسال إشعار محلي بالموعد المحدد وتشغيل المهمة تلقائياً فور فتح الإشعار أو عبر تطبيق Shortcuts.",
                        "iOS note: Apple restricts waking arbitrary LLMs in the background when closed, so DuoLM schedules an exact local notification and runs the task upon opening (or via iOS Shortcuts)."
                    ))
                    .font(.caption)
                    .foregroundStyle(Color.quiet)
                    .padding(.horizontal, 4)

                    if !tasks.isEmpty {
                        Panel {
                            Text(L("المهام المجدولة", "Scheduled Tasks")).font(.headline)
                            ForEach(tasks) { item in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title.isEmpty ? L("مهمة مؤتمتة", "Automated Task") : item.title)
                                            .font(.subheadline.weight(.semibold))
                                        Text(item.prompt).font(.caption).foregroundStyle(Color.quiet).lineLimit(2)
                                        Text(item.fireDate.formatted(date: .abbreviated, time: .shortened) + (item.repeatsDaily ? " • " + L("يومياً", "Daily") : ""))
                                            .font(.caption2).foregroundStyle(Color.duoGreen)
                                    }
                                    Spacer()
                                    Button { remove(item) } label: {
                                        Image(systemName: "trash").foregroundStyle(Color.quiet)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(L("المهام المؤتمتة", "Scheduled Tasks"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("تم", "Done")) { dismiss() } }
            }
            .onAppear { load() }
        }
    }

    private func schedule() {
        let item = ScheduledTaskItem(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            fireDate: date,
            repeatsDaily: repeatsDaily
        )
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else {
                Task { @MainActor in statusMessage = L("فعّل صلاحية الإشعارات أولاً.", "Enable notifications first.") }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = item.title.isEmpty ? "DuoLM Task" : item.title
            content.body = item.prompt
            content.sound = .default
            let comps: Set<Calendar.Component> = item.repeatsDaily
                ? [.hour, .minute]
                : [.year, .month, .day, .hour, .minute]
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: Calendar.current.dateComponents(comps, from: item.fireDate),
                repeats: item.repeatsDaily
            )
            let req = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: trigger)
            UNUserNotificationCenter.current().add(req)
            Task { @MainActor in
                tasks.insert(item, at: 0)
                save()
                title = ""; prompt = ""
                statusMessage = L("تمت جدولة المهمة بنجاح!", "Task scheduled successfully!")
            }
        }
    }

    private func remove(_ item: ScheduledTaskItem) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [item.id.uuidString])
        tasks.removeAll { $0.id == item.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tasks) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let decoded = try? JSONDecoder().decode([ScheduledTaskItem].self, from: data) {
            tasks = decoded
        }
    }
}
