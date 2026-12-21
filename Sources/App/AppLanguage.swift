import Foundation

enum AppLanguage: String, CaseIterable {
    case system
    case english = "en"
    case russian = "ru"
    case german = "de"
    case french = "fr"
    case spanish = "es"
    case hindi = "hi"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case brazilianPortuguese = "pt-BR"
    case europeanPortuguese = "pt-PT"

    private static let preferenceKey = "AppleLanguages"

    static var saved: Self {
        guard let id = Bundle.main.bundleIdentifier else { return .system }
        let preferences = UserDefaults.standard.persistentDomain(forName: id)
        return fromAppPreferences(preferences)
    }

    static func fromAppPreferences(_ preferences: [String: Any]?) -> Self {
        guard let codes = preferences?[preferenceKey] as? [String] else { return .system }
        let supported = allCases.filter { $0 != .system }.map(\.rawValue)
        for code in codes {
            let normalized = code.replacingOccurrences(of: "_", with: "-")
            let base = normalized.split(separator: "-").first?.lowercased()
            guard supported.contains(where: { $0.split(separator: "-").first?.lowercased() == base }),
                  let match = Bundle.preferredLocalizations(from: supported, forPreferences: [normalized]).first,
                  let language = Self(rawValue: match) else { continue }
            return language
        }
        return .system
    }

    func save() {
        let defaults = UserDefaults.standard
        if self == .system {
            defaults.removeObject(forKey: Self.preferenceKey)
        } else {
            defaults.set([rawValue], forKey: Self.preferenceKey)
        }
    }

    var title: String {
        switch self {
        case .system: String(localized: "Как в macOS")
        case .english: "English"
        case .russian: "Русский"
        case .german: "Deutsch"
        case .french: "Français"
        case .spanish: "Español"
        case .hindi: "हिन्दी"
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .brazilianPortuguese: "Português (Brasil)"
        case .europeanPortuguese: "Português (Portugal)"
        }
    }
}
