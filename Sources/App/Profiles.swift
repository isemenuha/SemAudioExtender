import Foundation

enum ListeningMode: String, Codable, CaseIterable, Identifiable {
    case extensionMode, bass
    var id: Self { self }

    var title: String {
        switch self {
        case .extensionMode: String(localized: "Расширение звука")
        case .bass: String(localized: "Усилитель баса")
        }
    }
}

struct Profile: Codable, Equatable {
    static let defaultCutoff = 200.0
    static let defaultBassBoost = 1.0
    static let cutoffRange = Double(BridgeMinimumCutoffHz)...Double(BridgeMaximumCutoffHz)
    static let delayRange = -Double(BridgeMaxDelayMS)...Double(BridgeMaxDelayMS)

    var mode: ListeningMode = .bass
    var master = 85.0
    var primary = 85.0
    var external = 40.0
    var primaryMuted = false
    var externalMuted = false
    var cutoff = Self.defaultCutoff
    var mono = false
    var subsonic = true
    var delay = 0.0
    private(set) var bassTuningVersion: Int? = 1
    private(set) var savedBassBoost: Double? = nil
    private(set) var savedFollowSystemVolume: Bool? = nil

    var followSystemVolume: Bool {
        get { savedFollowSystemVolume ?? true }
        set { savedFollowSystemVolume = newValue }
    }

    var bassBoost: Double {
        get { savedBassBoost ?? Self.defaultBassBoost }
        set { savedBassBoost = bound(newValue, to: 0...6, fallback: Self.defaultBassBoost).rounded() }
    }

    mutating func normalize() {
        if bassTuningVersion == nil {
            if cutoff == 100 { cutoff = 180 }
            bassTuningVersion = 1
        }
        master = bound(master, to: 0...100, fallback: 85)
        primary = bound(primary, to: 0...100, fallback: 85)
        external = bound(external, to: 0...100, fallback: 40)
        cutoff = (bound(cutoff, to: Self.cutoffRange, fallback: Self.defaultCutoff) / 5).rounded() * 5
        delay = bound(delay, to: Self.delayRange, fallback: 0).rounded()
        if let savedBassBoost { bassBoost = savedBassBoost }
    }

    private func bound(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

struct ProfileStore: Codable {
    var primaryUID = ""
    var externalUID = ""
    var entries: [Entry] = []
    private(set) var activePresetID: UUID? = nil
    private(set) var savedPresets: [Preset]? = nil

    var presets: [Preset] { savedPresets ?? [] }
    var activePreset: Preset? { presets.first { $0.id == activePresetID } }

    struct Entry: Codable, Equatable {
        let primaryUID: String
        let externalUID: String
        let format: String
        var profile: Profile
    }

    struct Preset: Codable, Identifiable {
        let id: UUID
        let name: String
        let primaryName: String
        let externalName: String
        var entry: Entry
    }

    func entry(primary: String, external: String) -> Entry? {
        entries.first { $0.primaryUID == primary && $0.externalUID == external }
    }

    mutating func save(_ profile: Profile, format: String) {
        save(Entry(primaryUID: primaryUID, externalUID: externalUID, format: format, profile: profile))
    }

    mutating func selectPair(primary: String, external: String) {
        primaryUID = primary
        externalUID = external
        activePresetID = nil
    }

    func isPresetNameAvailable(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !presets.contains {
            $0.entry.primaryUID == primaryUID && $0.entry.externalUID == externalUID &&
                $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    @discardableResult
    mutating func savePreset(named name: String, primaryName: String, externalName: String,
                             profile: Profile, format: String) -> UUID? {
        guard !primaryUID.isEmpty, !externalUID.isEmpty, primaryUID != externalUID,
              isPresetNameAvailable(name) else { return nil }
        let entry = Entry(primaryUID: primaryUID, externalUID: externalUID, format: format, profile: profile)
        let id = UUID()
        savedPresets = presets + [Preset(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                        primaryName: primaryName, externalName: externalName, entry: entry)]
        activePresetID = id
        save(entry)
        return id
    }

    mutating func activatePreset(_ id: UUID) -> Bool {
        guard let preset = presets.first(where: { $0.id == id }) else { return false }
        primaryUID = preset.entry.primaryUID
        externalUID = preset.entry.externalUID
        activePresetID = id
        save(preset.entry)
        return true
    }

    mutating func updateActivePreset(profile: Profile, format: String) {
        guard let index = savedPresets?.firstIndex(where: { $0.id == activePresetID }),
              savedPresets?[index].entry.primaryUID == primaryUID,
              savedPresets?[index].entry.externalUID == externalUID else { return }
        let entry = Entry(primaryUID: primaryUID, externalUID: externalUID, format: format, profile: profile)
        savedPresets?[index].entry = entry
        save(entry)
    }

    private mutating func save(_ entry: Entry) {
        entries.removeAll { $0.primaryUID == entry.primaryUID && $0.externalUID == entry.externalUID }
        entries.append(entry)
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "AudioBridge.profiles"),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    func persist() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "AudioBridge.profiles")
        }
    }
}
