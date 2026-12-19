import AppIntents
import DuoCore

/// These appear in the Shortcuts app and can be spoken to Siri.
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask DuoLM"
    static let description = IntentDescription("Asks the model on this phone and returns its answer.")
    static let openAppWhenRun = true // the GPU is only available while the app is open

    @Parameter(title: "Question") var question: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await AppModel.shared.ask(question))
    }
}

struct LinuxIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Linux Command"
    static let description = IntentDescription("Runs a command in DuoLM's built-in Linux and returns what it printed.")
    static let openAppWhenRun = true

    @Parameter(title: "Command") var command: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await AppModel.shared.linux.run(command).text)
    }
}

struct ServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start DuoLM Server"
    static let description = IntentDescription("Opens DuoLM and starts its local API server.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        AppModel.shared.startServer()
        return .result(value: AppModel.shared.server.address)
    }
}

struct DuoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskIntent(), phrases: ["Ask \(.applicationName)", "اسأل \(.applicationName)"], shortTitle: "Ask", systemImageName: "text.bubble")
        AppShortcut(intent: ServerIntent(), phrases: ["Start \(.applicationName) server", "شغّل سيرفر \(.applicationName)"], shortTitle: "Server", systemImageName: "server.rack")
    }
}
