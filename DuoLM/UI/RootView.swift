import SwiftUI

enum Place: String, CaseIterable, Identifiable {
    case chat, linux, app, models, server, settings
    var id: Self { self }
    var title: String {
        switch self {
        case .chat: L("المحادثة", "Chat")
        case .linux: L("لينكس", "Linux")
        case .app: L("التطبيق", "App")
        case .models: L("النماذج", "Models")
        case .server: L("السيرفر", "Server")
        case .settings: L("الإعدادات", "Settings")
        }
    }
    var symbol: String {
        switch self {
        case .chat: "text.bubble"
        case .linux: "terminal"
        case .app: "play.rectangle.fill"
        case .models: "shippingbox"
        case .server: "antenna.radiowaves.left.and.right"
        case .settings: "slider.horizontal.3"
        }
    }
}

/// Folded: one place at a time. Open: the chat beside the workbench, with the split sitting on the fold when the phone is half open.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width
    @State private var place = Place.chat
    @State private var bench = Place.linux
    @State private var alwaysOn = false
    @State private var fullScreenChat = false
    @State private var webApps = DuoWebAppStore.shared

    var body: some View {
        Group {
            if width == .regular {
                if fullScreenChat {
                    ChatView(fullScreenChat: $fullScreenChat)
                } else {
                    ArrangementView {
                        ChatView(fullScreenChat: $fullScreenChat)
                            .splitArrangementLayoutRatio(0.5)
                    } secondary: {
                        Workbench(place: $bench, alwaysOn: $alwaysOn)
                    }
                    .arrangementViewStyle(.split.axes([.horizontal, .vertical]))
                }
            } else {
                TabView(selection: $place) {
                    ForEach(Place.allCases) { item in
                        Tab(item.title, systemImage: item.symbol, value: item) { PlaceView(place: item, alwaysOn: $alwaysOn) }
                    }
                }
            }
        }
        .background(Color.ground.ignoresSafeArea())
        .sheet(item: Binding(get: { app.approval }, set: { if $0 == nil { app.approval?.answer(false) } })) { ApprovalView(approval: $0) }
        .fullScreenCover(isPresented: $alwaysOn) { AlwaysOnView() }
        .alert(L("تنبيه", "Notice"), isPresented: Binding(get: { app.problem != nil }, set: { if !$0 { app.problem = nil } })) {
            Button(L("حسنًا", "OK")) { app.problem = nil }
        } message: { Text(app.problem ?? "") }
        .onAppear { if app.settings.modelID.isEmpty { bench = .models; if width != .regular { place = .models } } }
        .onChange(of: app.liveTool?.name) { _, name in
            guard width == .regular, let name else { return }
            if name == "linux" || name == "write_file" {
                bench = .linux
            } else if name == "create_web_app" {
                bench = .app
            }
        }
        .onChange(of: webApps.openRequestID) { _, _ in
            if width == .regular { bench = .app }
        }
        .onChange(of: webApps.activeAppToOpen?.slug) { _, slug in
            if width == .regular, slug != nil { bench = .app }
        }
    }
}

struct PlaceView: View {
    var place: Place
    @Binding var alwaysOn: Bool
    var body: some View {
        switch place {
        case .chat: ChatView()
        case .linux: LinuxView()
        case .app: AppPreviewPane()
        case .models: ModelsView()
        case .server: ServerView(alwaysOn: $alwaysOn)
        case .settings: SettingsView()
        }
    }
}

/// The second half of the open phone.
private struct Workbench: View {
    @Binding var place: Place
    @Binding var alwaysOn: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Place.allCases.filter { $0 != .chat }) { item in
                    Button { place = item } label: {
                        Image(systemName: item.symbol)
                            .font(.body.weight(place == item ? .semibold : .regular))
                            .foregroundStyle(place == item ? Color.ink : Color.quiet)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(place == item ? Color.raised : .clear, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(alignment: .topTrailing) {
                                if item == .server, app.server.isRunning { Circle().fill(Color.duoRed).frame(width: 7, height: 7).padding(8) }
                                else if item == .linux, app.linux.isRunningCommand { Circle().fill(Color.duoRed).frame(width: 7, height: 7).padding(8) }
                                else if item == .app, WebAppLANServer.shared.isRunning { Circle().fill(Color.duoRed).frame(width: 7, height: 7).padding(8) }
                                else if item == .app, DuoWebAppStore.shared.activeAppToOpen != nil { Circle().fill(Color.duoGreen).frame(width: 7, height: 7).padding(8) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(place == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            PlaceView(place: place, alwaysOn: $alwaysOn)
        }
        .background(Color.ground)
        .overlay(alignment: .leading) { Color.hairline.frame(width: 1).ignoresSafeArea() }
    }
}

struct ApprovalView: View {
    @Environment(AppModel.self) private var app
    var approval: Approval
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(ToolCatalog.title(approval.call.name), systemImage: ToolCatalog.symbol(approval.call.name)).font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(approval.call.arguments.keys.sorted(), id: \.self) { key in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(key).font(.caption).foregroundStyle(Color.quiet)
                            Text(approval.call.arguments[key]?.stringValue ?? approval.call.arguments[key]?.text ?? "").font(.callout.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(L("نفّذ هذه المرة", "Allow Once")) { approval.answer(true) }.buttonStyle(StrongButton())
            Button(L("اسمح دائماً لهذه الأداة", "Always Allow This Tool")) {
                app.settings.allowToolAlways(approval.call.name)
                approval.answer(true)
            }
            .buttonStyle(StrongButton(tint: .duoGreen, text: .ground))
            Button(L("لا تنفّذ", "Don't")) { approval.answer(false) }.buttonStyle(StrongButton(tint: .raised, text: .ink))
        }
        .padding(22)
        .background(Color.ground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }
}
