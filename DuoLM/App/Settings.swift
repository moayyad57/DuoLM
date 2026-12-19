import DuoCore
import Foundation
import Observation
import Security

enum ApprovalMode: String, CaseIterable, Identifiable {
    case askBefore, smart, alwaysAllow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .askBefore: L("اسأل قبل كل أمر", "Ask Before Every Action")
        case .smart: L("ذكي (الأوامر الحساسة فقط)", "Smart (Sensitive Only)")
        case .alwaysAllow: L("السماح دائماً", "Always Allow")
        }
    }
}

/// The app's choices. Everything here is kept in UserDefaults; keys and tokens are kept in the Keychain.
@MainActor @Observable
final class Settings {
    private static let store = UserDefaults.standard

    var modelID: String { didSet { Self.store.set(modelID, forKey: "modelID") } }
    var contextTokens: Int { didSet { Self.store.set(contextTokens, forKey: "contextTokens") } }
    var temperature: Double { didSet { Self.store.set(temperature, forKey: "temperature") } }
    var thinking: Bool { didSet { Self.store.set(thinking, forKey: "thinking") } }
    var agentMode: Bool { didSet { Self.store.set(agentMode, forKey: "agentMode") } }
    var askBeforeActing: Bool { didSet { Self.store.set(askBeforeActing, forKey: "askBeforeActing") } }
    var approvalModeRaw: String { didSet { Self.store.set(approvalModeRaw, forKey: "approvalModeRaw") } }
    var alwaysAllowedTools: [String] { didSet { Self.store.set(alwaysAllowedTools, forKey: "alwaysAllowedTools") } }
    var speakReplies: Bool { didSet { Self.store.set(speakReplies, forKey: "speakReplies") } }
    var personalNote: String { didSet { Self.store.set(personalNote, forKey: "personalNote") } }
    var linuxMemoryMB: Int { didSet { Self.store.set(linuxMemoryMB, forKey: "linuxMemoryMB") } }
    var serverPort: Int { didSet { Self.store.set(serverPort, forKey: "serverPort") } }
    var serverOnNetwork: Bool { didSet { Self.store.set(serverOnNetwork, forKey: "serverOnNetwork") } }
    var keepRunningInBackground: Bool { didSet { Self.store.set(keepRunningInBackground, forKey: "keepRunningInBackground") } }
    var githubMCPEnabled: Bool { didSet { Self.store.set(githubMCPEnabled, forKey: "githubMCPEnabled") } }
    var githubMCPURL: String { didSet { Self.store.set(githubMCPURL, forKey: "githubMCPURL") } }
    var gdriveMCPEnabled: Bool { didSet { Self.store.set(gdriveMCPEnabled, forKey: "gdriveMCPEnabled") } }
    var gdriveMCPURL: String { didSet { Self.store.set(gdriveMCPURL, forKey: "gdriveMCPURL") } }
    var customMCPURL: String { didSet { Self.store.set(customMCPURL, forKey: "customMCPURL") } }
    var appLanguageCode: String { didSet { Self.store.set(appLanguageCode, forKey: AppLanguage.defaultsKey) } }
    var persistentMemoryEnabled: Bool { didSet { Self.store.set(persistentMemoryEnabled, forKey: "persistentMemoryEnabled") } }
    var systemInstructions: String { didSet { Self.store.set(systemInstructions, forKey: "systemInstructions") } }
    var ragEnabled: Bool { didSet { Self.store.set(ragEnabled, forKey: "ragEnabled") } }
    var autoCompactContext: Bool { didSet { Self.store.set(autoCompactContext, forKey: "autoCompactContext") } }
    var maxHistoryChars: Int { didSet { Self.store.set(maxHistoryChars, forKey: "maxHistoryChars") } }
    var autoStopOnOverheat: Bool { didSet { Self.store.set(autoStopOnOverheat, forKey: "autoStopOnOverheat") } }
    var minSafeRAMMB: Int { didSet { Self.store.set(minSafeRAMMB, forKey: "minSafeRAMMB") } }
    var keepTaskAliveInBackground: Bool { didSet { Self.store.set(keepTaskAliveInBackground, forKey: "keepTaskAliveInBackground") } }
    var automationModeEnabled: Bool { didSet { Self.store.set(automationModeEnabled, forKey: "automationModeEnabled") } }
    var webSearchEnabled: Bool { didSet { Self.store.set(webSearchEnabled, forKey: "webSearchEnabled") } }
    var preferredVoiceID: String { didSet { Self.store.set(preferredVoiceID, forKey: "preferredVoiceID") } }

    init() {
        let s = Self.store
        s.register(defaults: ["contextTokens": 16384, "temperature": 0.7, "agentMode": true, "askBeforeActing": true,
                              "linuxMemoryMB": 256, "serverPort": 8080,
                              "githubMCPURL": "https://api.githubcopilot.com/mcp/",
                              AppLanguage.defaultsKey: "system",
                              "persistentMemoryEnabled": true,
                              "ragEnabled": true,
                              "autoCompactContext": true,
                              "maxHistoryChars": 12000,
                              "autoStopOnOverheat": true,
                              "minSafeRAMMB": 180,
                              "keepTaskAliveInBackground": {
                                  #if DEBUG
                                  return true
                                  #else
                                  return false
                                  #endif
                              }(),
                              "automationModeEnabled": false,
                              "approvalModeRaw": ApprovalMode.smart.rawValue])
        modelID = s.string(forKey: "modelID") ?? ""
        contextTokens = s.integer(forKey: "contextTokens")
        temperature = s.double(forKey: "temperature")
        thinking = s.bool(forKey: "thinking")
        agentMode = s.bool(forKey: "agentMode")
        askBeforeActing = s.bool(forKey: "askBeforeActing")
        approvalModeRaw = s.string(forKey: "approvalModeRaw") ?? ApprovalMode.smart.rawValue
        alwaysAllowedTools = s.stringArray(forKey: "alwaysAllowedTools") ?? []
        speakReplies = s.bool(forKey: "speakReplies")
        personalNote = s.string(forKey: "personalNote") ?? ""
        linuxMemoryMB = s.integer(forKey: "linuxMemoryMB")
        serverPort = s.integer(forKey: "serverPort")
        serverOnNetwork = s.bool(forKey: "serverOnNetwork")
        keepRunningInBackground = s.bool(forKey: "keepRunningInBackground")
        githubMCPEnabled = s.bool(forKey: "githubMCPEnabled")
        githubMCPURL = s.string(forKey: "githubMCPURL") ?? "https://api.githubcopilot.com/mcp/"
        gdriveMCPEnabled = s.bool(forKey: "gdriveMCPEnabled")
        gdriveMCPURL = s.string(forKey: "gdriveMCPURL") ?? ""
        customMCPURL = s.string(forKey: "customMCPURL") ?? ""
        appLanguageCode = s.string(forKey: AppLanguage.defaultsKey) ?? "system"
        persistentMemoryEnabled = s.bool(forKey: "persistentMemoryEnabled")
        systemInstructions = s.string(forKey: "systemInstructions") ?? ""
        ragEnabled = s.bool(forKey: "ragEnabled")
        autoCompactContext = s.bool(forKey: "autoCompactContext")
        maxHistoryChars = s.integer(forKey: "maxHistoryChars")
        autoStopOnOverheat = s.bool(forKey: "autoStopOnOverheat")
        minSafeRAMMB = s.integer(forKey: "minSafeRAMMB")
        keepTaskAliveInBackground = s.bool(forKey: "keepTaskAliveInBackground")
        automationModeEnabled = s.bool(forKey: "automationModeEnabled")
        webSearchEnabled = s.bool(forKey: "webSearchEnabled")
        preferredVoiceID = s.string(forKey: "preferredVoiceID") ?? ""
    }

    var approvalMode: ApprovalMode {
        get { ApprovalMode(rawValue: approvalModeRaw) ?? .smart }
        set {
            approvalModeRaw = newValue.rawValue
            askBeforeActing = (newValue != .alwaysAllow)
        }
    }

    func allowToolAlways(_ toolName: String) {
        if !alwaysAllowedTools.contains(toolName) {
            alwaysAllowedTools.append(toolName)
        }
    }

    func resetAlwaysAllowedTools() {
        alwaysAllowedTools.removeAll()
    }

    var options: GenerationOptions { GenerationOptions(maxTokens: 4096, temperature: Float(temperature), thinking: thinking) }
}

enum Keychain {
    static func read(_ name: String) -> String? {
        var result: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "DuoLM", kSecAttrAccount: name, kSecReturnData: true]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ name: String, _ value: String?) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "DuoLM", kSecAttrAccount: name]
        SecItemDelete(query as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = query
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    /// The API key other devices must send. Made once; `renew` replaces it.
    static func apiKey(renew: Bool = false) -> String {
        if !renew, let key = read("apiKey") { return key }
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let key = "duo-" + bytes.map { String(format: "%02x", $0) }.joined()
        write("apiKey", key)
        return key
    }
}
