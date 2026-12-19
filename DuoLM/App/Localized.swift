import Foundation

/// Supported app languages: up to 14 diverse world languages + "system" (follow device language).
enum SupportedLanguage: String, CaseIterable, Identifiable {
    case system
    case ar, en, zh, es, fr, hi, pt, ru, ja, de, ko, tr, id, ur

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .system: "System / لغة النظام"
        case .ar: "العربية (Arabic)"
        case .en: "English"
        case .zh: "中文 (Chinese)"
        case .es: "Español (Spanish)"
        case .fr: "Français (French)"
        case .hi: "हिन्दी (Hindi)"
        case .pt: "Português (Portuguese)"
        case .ru: "Русский (Russian)"
        case .ja: "日本語 (Japanese)"
        case .de: "Deutsch (German)"
        case .ko: "한국어 (Korean)"
        case .tr: "Türkçe (Turkish)"
        case .id: "Bahasa Indonesia"
        case .ur: "اردو (Urdu)"
        }
    }

    var isRTL: Bool { self == .ar || self == .ur }

    /// English name passed to the LLM system prompt so replies match the chosen language.
    var promptName: String {
        switch self {
        case .system: "the user's language"
        case .ar: "Arabic"
        case .en: "English"
        case .zh: "Chinese"
        case .es: "Spanish"
        case .fr: "French"
        case .hi: "Hindi"
        case .pt: "Portuguese"
        case .ru: "Russian"
        case .ja: "Japanese"
        case .de: "German"
        case .ko: "Korean"
        case .tr: "Turkish"
        case .id: "Indonesian"
        case .ur: "Urdu"
        }
    }
}

enum AppLanguage {
    static let defaultsKey = "appLanguageCode"

    static var selectedOption: SupportedLanguage {
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? "system"
        return SupportedLanguage(rawValue: raw) ?? .system
    }

    /// Effective 2-letter language code resolved from user preference or iOS system language.
    static var effectiveLanguage: SupportedLanguage {
        let selected = selectedOption
        if selected != .system { return selected }
        let sys = (Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "ar")
            .prefix(2).lowercased()
        return SupportedLanguage(rawValue: sys) ?? .en
    }

    static var isArabic: Bool { effectiveLanguage == .ar }
    static var isRTL: Bool { effectiveLanguage.isRTL }
}

/// Primary bilingual helper used throughout DuoLM views.
/// When a non-Arabic language is chosen, falls back to English or localized core keys.
func L(_ arabic: String, _ english: String) -> String {
    if AppLanguage.isArabic { return arabic }
    return CoreTranslations.lookup(english: english, for: AppLanguage.effectiveLanguage) ?? english
}

/// Focused dictionary for primary navigation & key labels across all 14 languages.
private enum CoreTranslations {
    static func lookup(english: String, for lang: SupportedLanguage) -> String? {
        guard lang != .en, lang != .ar else { return nil }
        return table[english]?[lang]
    }

    private static let table: [String: [SupportedLanguage: String]] = [
        "Chat": [.zh: "对话", .es: "Chat", .fr: "Discussion", .hi: "चैट", .pt: "Chat", .ru: "Чат", .ja: "チャット", .de: "Chat", .ko: "채팅", .tr: "Sohbet", .id: "Obrolan", .ur: "چیٹ"],
        "Linux": [.zh: "Linux", .es: "Linux", .fr: "Linux", .hi: "लिनक्स", .pt: "Linux", .ru: "Linux", .ja: "Linux", .de: "Linux", .ko: "Linux", .tr: "Linux", .id: "Linux", .ur: "لینکس"],
        "Models": [.zh: "模型", .es: "Modelos", .fr: "Modèles", .hi: "मॉडल", .pt: "Modelos", .ru: "Модели", .ja: "モデル", .de: "Modelle", .ko: "모델", .tr: "Modeller", .id: "Model", .ur: "ماڈلز"],
        "Server": [.zh: "服务器", .es: "Servidor", .fr: "Serveur", .hi: "सर्वर", .pt: "Servidor", .ru: "Сервер", .ja: "サーバー", .de: "Server", .ko: "서버", .tr: "Sunucu", .id: "Server", .ur: "سرور"],
        "Settings": [.zh: "设置", .es: "Ajustes", .fr: "Réglages", .hi: "सेटिंग्स", .pt: "Ajustes", .ru: "Настройки", .ja: "設定", .de: "Einstellungen", .ko: "설정", .tr: "Ayarlar", .id: "Pengaturan", .ur: "سیٹنگز"],
        "Support Me": [.zh: "支持开发者", .es: "Apoyarme", .fr: "Me soutenir", .hi: "समर्थन करें", .pt: "Apoie-me", .ru: "Поддержать", .ja: "支援する", .de: "Unterstützen", .ko: "후원하기", .tr: "Destek Ol", .id: "Dukung Saya", .ur: "سپورٹ کریں"],
        "Message DuoLM": [.zh: "给 DuoLM 发消息", .es: "Escribe a DuoLM", .fr: "Écrire à DuoLM", .hi: "DuoLM को संदेश लिखें", .pt: "Mensagem para DuoLM", .ru: "Сообщение для DuoLM", .ja: "DuoLMにメッセージ", .de: "Nachricht an DuoLM", .ko: "DuoLM에 메시지", .tr: "DuoLM'e yaz", .id: "Pesan ke DuoLM", .ur: "DuoLM کو پیغام لکھیں"],
        "Close": [.zh: "关闭", .es: "Cerrar", .fr: "Fermer", .hi: "बंद करें", .pt: "Fechar", .ru: "Закрыть", .ja: "閉じる", .de: "Schließen", .ko: "닫기", .tr: "Kapat", .id: "Tutup", .ur: "بند کریں"],
        "Done": [.zh: "完成", .es: "Listo", .fr: "Terminé", .hi: "पूर्ण", .pt: "Concluído", .ru: "Готово", .ja: "完了", .de: "Fertig", .ko: "완료", .tr: "Bitti", .id: "Selesai", .ur: "مکمل"],
        "Cancel": [.zh: "取消", .es: "Cancelar", .fr: "Annuler", .hi: "रद्द करें", .pt: "Cancelar", .ru: "Отмена", .ja: "キャンセル", .de: "Abbrechen", .ko: "취소", .tr: "İptal", .id: "Batal", .ur: "منسوخ"],
        "Language": [.zh: "语言", .es: "Idioma", .fr: "Langue", .hi: "भाषा", .pt: "Idioma", .ru: "Язык", .ja: "言語", .de: "Sprache", .ko: "언어", .tr: "Dil", .id: "Bahasa", .ur: "زبان"],
        "Agent": [.zh: "智能体", .es: "Agente", .fr: "Agent", .hi: "एजेंट", .pt: "Agente", .ru: "Агент", .ja: "エージェント", .de: "Agent", .ko: "에이전트", .tr: "Ajan", .id: "Agen", .ur: "ایجنٹ"],
        "Model": [.zh: "模型", .es: "Modelo", .fr: "Modèle", .hi: "मॉडल", .pt: "Modelo", .ru: "Модель", .ja: "モデル", .de: "Modell", .ko: "모델", .tr: "Model", .id: "Model", .ur: "ماڈل"]
    ]
}
