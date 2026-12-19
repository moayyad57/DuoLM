import SwiftUI
import UIKit

struct ServerView: View {
    @Binding var alwaysOn: Bool
    @Environment(AppModel.self) private var app
    @State private var showsKey = false
    @State private var key = Keychain.apiKey()
    @State private var copied = ""

    var body: some View {
        @Bindable var settings = app.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Panel {
                    HStack(spacing: 10) {
                        Circle().fill(app.server.isRunning ? Color.duoRed : Color.hairline).frame(width: 10, height: 10)
                        Text(app.server.isRunning ? L("السيرفر شغّال", "Server is running") : L("السيرفر متوقف", "Server is off")).font(.headline)
                        Spacer()
                        if app.server.isRunning { Text(L("\(app.server.requests) طلب", "\(app.server.requests) requests")).font(.footnote).foregroundStyle(Color.quiet).monospacedDigit() }
                    }
                    if app.server.isRunning {
                        fact(L("العنوان", "Address"), app.server.address, secret: false)
                        fact(L("المفتاح", "Key"), key, secret: true)
                        fact(L("النموذج", "Model"), app.modelName.isEmpty ? L("لا يوجد، اختر نموذجًا", "none, choose a model") : app.modelName, secret: false)
                    }
                    if let problem = app.server.problem { Text(problem).font(.footnote).foregroundStyle(Color.duoRed) }
                    if app.server.isRunning {
                        Button(L("أوقف السيرفر", "Stop server")) { app.stopServer() }.buttonStyle(StrongButton(tint: .raised, text: .ink))
                    } else {
                        Button(L("شغّل السيرفر", "Start server")) { app.startServer() }.buttonStyle(StrongButton())
                    }
                }
                Panel {
                    Toggle(isOn: $settings.serverOnNetwork) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("متاح لأجهزة الشبكة", "Reachable on the network"))
                            Text(L("أي جهاز على نفس الواي فاي ومعه المفتاح يقدر يستخدم النموذج. الاتصال غير مشفّر.", "Any device on the same Wi-Fi that has the key can use the model. The connection is not encrypted."))
                                .font(.footnote).foregroundStyle(Color.quiet)
                        }
                    }
                    .tint(Color.duoGreen)
                    .onChange(of: settings.serverOnNetwork) { restartIfRunning() }
                    HStack {
                        Text(L("المنفذ", "Port")); Spacer()
                        TextField("8080", value: $settings.serverPort, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                    }
                }
                Panel {
                    Text(L("تشغيل على مدار الساعة", "Around the clock")).font(.headline)
                    Text(L("خلّ التطبيق مفتوحًا والجوال على الشاحن. هذا الوضع يمنع قفل الشاشة ويعتمها، ويبقى النموذج على المعالج الرسومي بكامل سرعته.",
                           "Leave the app open and the phone on its charger. This mode stops the screen from locking, dims it, and keeps the model on the GPU at full speed."))
                        .font(.footnote).foregroundStyle(Color.quiet)
                    Button(L("افتح وضع التشغيل الدائم", "Open always-on mode")) { if !app.server.isRunning { app.startServer() }; alwaysOn = true }.buttonStyle(QuietButton())
                    #if DEBUG
                    Toggle(isOn: $settings.keepRunningInBackground) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("كمّل بعد الخروج من التطبيق", "Keep going after leaving the app"))
                            Text(L("ينتقل النموذج إلى المعالج المركزي ويصير أبطأ بكثير، لأن iOS يمنع المعالج الرسومي في الخلفية، وقد يوقف التطبيق إذا احتاج الذاكرة. لنسختك الشخصية فقط؛ App Store يرفضه.",
                                   "The model moves to the CPU and gets much slower, because iOS does not allow the GPU in the background, and iOS may still end the app to free memory. For your own build only; the App Store rejects it."))
                                .font(.footnote).foregroundStyle(Color.quiet)
                        }
                    }
                    .tint(Color.duoGreen)
                    .onChange(of: settings.keepRunningInBackground) { app.updateKeepAlive() }
                    #endif
                }
                Panel {
                    Text(L("مثال من جهاز آخر", "From another device")).font(.headline)
                    Text(example).font(.caption.monospaced()).textSelection(.enabled).environment(\.layoutDirection, .leftToRight).frame(maxWidth: .infinity, alignment: .leading)
                    Button(L("مفتاح جديد", "New key")) { key = Keychain.apiKey(renew: true) }.buttonStyle(QuietButton())
                }
            }
            .padding(16)
        }
        .background(Color.ground)
        .scrollDismissesKeyboard(.interactively)
    }

    private var example: String {
        """
        curl \(app.server.address)/chat/completions \\
          -H "Authorization: Bearer KEY" \\
          -d '{"messages":[{"role":"user","content":"hi"}]}'
        """
    }

    private func restartIfRunning() { if app.server.isRunning { app.startServer() } }

    private func fact(_ title: String, _ value: String, secret: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Color.quiet)
            HStack {
                Text(secret && !showsKey ? String(repeating: "•", count: 16) : value).font(.footnote.monospaced()).lineLimit(2)
                    .environment(\.layoutDirection, .leftToRight)
                Spacer()
                if secret {
                    Button { showsKey.toggle() } label: { Image(systemName: showsKey ? "eye.slash" : "eye").frame(width: 40, height: 36) }.accessibilityLabel(L("إظهار المفتاح", "Show key"))
                }
                Button { UIPasteboard.general.string = value; copied = title } label: { Image(systemName: copied == title ? "checkmark" : "doc.on.doc").frame(width: 40, height: 36) }
                    .accessibilityLabel(L("نسخ", "Copy"))
            }
        }
    }
}

/// A near-black screen that never locks. The content drifts slowly so the OLED wears evenly.
struct AlwaysOnView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var oldBrightness: CGFloat?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { time in
            let t = time.date.timeIntervalSinceReferenceDate / 30
            VStack(spacing: 26) {
                Wordmark(height: 30, color: Color(white: 0.6))
                VStack(spacing: 6) {
                    Text(app.server.isRunning ? app.server.address : L("السيرفر متوقف", "Server is off")).font(.footnote.monospaced())
                    if let started = app.server.started {
                        Text(L("شغّال منذ \(started.formatted(.relative(presentation: .numeric)))", "Started \(started.formatted(.relative(presentation: .numeric)))"))
                        Text(L("\(app.server.requests) طلب", "\(app.server.requests) requests")).monospacedDigit()
                    }
                    if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                        Text(L("الجوال ساخن، والسرعة أقل الآن", "The phone is hot, so it is slower now"))
                    }
                }
                .font(.footnote)
                .foregroundStyle(Color(white: 0.5))
            }
            .offset(x: sin(t * 0.7) * 50, y: cos(t * 0.43) * 130)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) {
            Button(L("إنهاء", "Close")) { dismiss() }.font(.footnote).foregroundStyle(Color(white: 0.5)).frame(minWidth: 88, minHeight: 44).padding(.bottom, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            oldBrightness = screen?.brightness
            screen?.brightness = 0.05
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let oldBrightness { screen?.brightness = oldBrightness }
        }
    }

    private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }
}
