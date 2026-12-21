import Foundation

@main
struct LocalizationTests {
    static func main() throws {
        let bundle = Bundle.main
        let expected = CommandLine.arguments[1]
        precondition(bundle.preferredLocalizations.first == expected)
        precondition(bundle.bundleIdentifier == "local.soundlink.AudioBridge")
        precondition(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "SemAudioExtender")

        let english = try strings("Localizable", language: "en")
        let format = #/%%|%(?:lld|llu|@|u|d)/#
        let languages = ["en", "ru", "de", "fr", "es", "zh-Hans", "zh-Hant", "hi", "pt-BR", "pt-PT"]
        precondition(Set(bundle.localizations) == Set(languages))
        precondition(Set(AppLanguage.allCases.filter { $0 != .system }.map(\.rawValue)) == Set(languages))
        precondition(AppLanguage.fromAppPreferences(nil) == .system)
        precondition(AppLanguage.fromAppPreferences(["AppleLanguages": ["ja"]]) == .system)
        precondition(AppLanguage.fromAppPreferences(["AppleLanguages": ["ja", "fr-CA"]]) == .french)
        precondition(AppLanguage.fromAppPreferences(["AppleLanguages": ["pt_PT"]]) == .europeanPortuguese)
        for language in AppLanguage.allCases where language != .system {
            precondition(AppLanguage.fromAppPreferences(["AppleLanguages": [language.rawValue]]) == language)
        }
        for language in languages {
            let catalog = try strings("Localizable", language: language)
            precondition(catalog.keys == english.keys, "Incomplete catalog: \(language)")
            for (key, translation) in catalog {
                let placeholders = key.matches(of: format).map(\.output)
                precondition(translation.matches(of: format).map(\.output) == placeholders, key)
            }
        }

        let catalog = try strings("Localizable", language: expected)
        let info = try strings("InfoPlist", language: expected)
        let permission = "NSAudioCaptureUsageDescription"
        precondition(catalog["Аудиовыходы"] == String(localized: "Аудиовыходы"))
        precondition(catalog["Как в macOS"] == AppLanguage.system.title)
        precondition(info[permission] != nil)
        precondition(info[permission]?.hasPrefix("SemAudioExtender ") == true)
        precondition(bundle.object(forInfoDictionaryKey: permission) as? String == info[permission])
        let microphone = "NSMicrophoneUsageDescription"
        precondition(info[microphone]?.hasPrefix("SemAudioExtender ") == true)
        precondition(bundle.object(forInfoDictionaryKey: microphone) as? String == info[microphone])
        print("Localization selected: \(expected)")
    }

    private static func strings(_ name: String, language: String) throws -> [String: String] {
        let path = Bundle.main.path(forResource: name, ofType: "strings", inDirectory: nil,
                                    forLocalization: language)!
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
    }
}
