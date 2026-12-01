import Foundation

enum NativeLocalization {
    static let preferenceKey = "nous-cut.interface-language"
    static let languages: [(id: String, name: String)] = [
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("es", "Español"),
        ("pt-BR", "Português (Brasil)")
    ]

    static var language: String {
        resolve(
            override: UserDefaults.standard.string(forKey: preferenceKey),
            preferred: Locale.preferredLanguages
        )
    }

    static func resolve(override: String?, preferred: [String]) -> String {
        let supported = languages.map(\.id)
        if let override, supported.contains(override) { return override }
        return preferred.lazy.compactMap(supportedLanguage).first ?? "en"
    }

    private static func supportedLanguage(for preference: String) -> String? {
        let parts = preference.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
        switch parts.first {
        case "zh":
            if parts.contains("hans") { return "zh-Hans" }
            if parts.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) }) { return "zh-Hant" }
            return "zh-Hans"
        case "en": return "en"
        case "ja": return "ja"
        case "ko": return "ko"
        case "es": return "es"
        case "pt": return "pt-BR"
        default: return nil
        }
    }

    static var speechLocale: Locale {
        let selected = language
        let preferred = Locale.preferredLanguages.lazy.filter {
            supportedLanguage(for: $0) == selected
        }.map(Locale.init(identifier:)).first(where: { $0.region != nil })
        let fallback = [
            "zh-Hans": "zh-CN", "zh-Hant": "zh-TW", "en": "en-US", "ja": "ja-JP",
            "ko": "ko-KR", "es": "es-ES", "pt-BR": "pt-BR"
        ]
        if selected != "pt-BR", let preferred { return preferred }
        return Locale(identifier: fallback[selected] ?? "en-US")
    }

    private static let bundles: [String: Bundle] = Dictionary(uniqueKeysWithValues: languages.compactMap { language in
        guard let url = Bundle.main.url(forResource: language.id, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return nil }
        return (language.id, bundle)
    })

    static func translate(_ key: String) -> String {
        let selected = language
        guard selected != "zh-Hans" else { return key }
        let fallback = bundles["en"]?.localizedString(forKey: key, value: key, table: "NousCut") ?? key
        return bundles[selected]?.localizedString(forKey: key, value: fallback, table: "NousCut") ?? fallback
    }
}

func L(_ key: String) -> String { NativeLocalization.translate(key) }

func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), locale: Locale(identifier: NativeLocalization.language), arguments: arguments)
}
