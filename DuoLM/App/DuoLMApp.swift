import SwiftUI
import UIKit

@main
struct DuoLMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            LanguageRootContainer()
                .environment(AppModel.shared)
                .tint(Color.ink)
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "duoapp" {
                        _ = DuoWebAppStore.shared.openLink(url, preferSplitPane: false)
                    } else {
                        AppModel.shared.tools.shortcuts.handle(url)
                    }
                }
        }
    }
}

private struct LanguageRootContainer: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        RootView()
            .environment(\.layoutDirection, AppLanguage.isRTL ? .rightToLeft : .leftToRight)
            .id(app.settings.appLanguageCode)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // These arrive before iOS takes the GPU away, so the engine can finish its current step.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.enteredBackground() }
        }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.enteredForeground() }
        }
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        AppModel.shared.library.backgroundEventsDone = completionHandler
    }
}
