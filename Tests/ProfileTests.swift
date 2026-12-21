import Foundation

@main
struct ProfileTests {
    static func main() throws {
        var store = ProfileStore(primaryUID: "built-in", externalUID: "bluetooth")
        var profile = Profile()
        precondition(profile.mode == .bass)
        precondition(profile.cutoff == 200)
        precondition(profile.bassBoost == 1)
        precondition(profile.followSystemVolume)
        profile.delay = 168
        profile.cutoff = 92
        profile.primaryMuted = true
        profile.bassBoost = 4
        profile.followSystemVolume = false
        profile.normalize()
        precondition(profile.cutoff == 90)
        store.save(profile, format: "44100:2|48000:1")

        store.externalUID = "usb"
        store.save(Profile(mode: .extensionMode), format: "44100:2|44100:2")
        let bytes = try JSONEncoder().encode(store)
        let restored = try JSONDecoder().decode(ProfileStore.self, from: bytes)
        precondition(restored.externalUID == "usb")
        precondition(restored.entry(primary: "built-in", external: "bluetooth")?.profile == profile)
        precondition(restored.entry(primary: "built-in", external: "bluetooth")?.profile.followSystemVolume == false)
        precondition(restored.entry(primary: "built-in", external: "usb")?.profile.mode == .extensionMode)
        precondition(restored.presets.isEmpty && restored.activePreset == nil)
        try checkPresets(store: restored, music: profile)

        profile.master = .infinity
        profile.external = -2
        profile.delay = -1700
        profile.normalize()
        precondition(profile.master == 85 && profile.external == 0 && profile.delay == -1000)
        let current = try JSONEncoder().encode(Profile())
        var old = try JSONSerialization.jsonObject(with: current) as! [String: Any]
        old.removeValue(forKey: "bassTuningVersion")
        old["cutoff"] = 100
        old["delay"] = 200
        old["estimated"] = true
        var upgraded = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: old))
        upgraded.normalize()
        precondition(upgraded.cutoff == 180)
        precondition(upgraded.delay == 200)
        precondition(upgraded.bassBoost == 1)
        upgraded.cutoff = 100
        upgraded.normalize()
        precondition(upgraded.cutoff == 100)
        upgraded.cutoff = 700
        upgraded.normalize()
        precondition(upgraded.cutoff == 700)
        upgraded.cutoff = 1200
        upgraded.normalize()
        precondition(upgraded.cutoff == 1000)
        precondition(upgraded.followSystemVolume)
        let volume = OutputVolume(device: 42, scalar: 0.5, gain: 0.15, muted: false)
        precondition(volume.correction(for: 42) == 1)
        precondition(volume.correction(for: 88) == 0.15)
        precondition(abs(volume.secondaryCalibrationGain(for: 88) - 0.6) < 0.0001)
        precondition(volume.secondaryCalibrationGain(for: 42) == 1)
        let louder = OutputVolume(device: 42, scalar: 0.7, gain: 0.5, muted: false)
        precondition(louder.secondaryCalibrationGain(for: 88) == 1)
        let muted = OutputVolume(device: 42, scalar: 0.5, gain: 0.15, muted: true)
        precondition(muted.correction(for: 42) == 0 && muted.correction(for: 88) == 0)
        precondition(muted.secondaryCalibrationGain(for: 88) == 0)
        let zero = OutputVolume(device: 42, scalar: 0, gain: 0, muted: false)
        precondition(zero.correction(for: 42) == 0 && zero.correction(for: 88) == 0)
        precondition(zero.secondaryCalibrationGain(for: 88) == 0)
        print("Profile serialization and per-device settings passed.")
    }

    static func checkPresets(store original: ProfileStore, music: Profile) throws {
        var store = original
        store.selectPair(primary: "built-in", external: "bluetooth")
        let musicID = store.savePreset(named: " Музыка ", primaryName: "MacBook", externalName: "Bluetooth",
                                      profile: music, format: "44100:2|48000:1")
        precondition(musicID != nil && store.activePreset?.name == "Музыка")
        precondition(!store.isPresetNameAvailable("музыка"))

        var movie = music
        movie.delay = 190
        movie.mode = .extensionMode
        let movieID = store.savePreset(named: "Кино", primaryName: "MacBook", externalName: "Bluetooth",
                                      profile: movie, format: "44100:2|48000:1")
        precondition(movieID != nil && movieID != musicID)
        store.save(Profile(), format: "44100:2|48000:1")
        precondition(store.activePreset?.entry.profile == movie)

        store.selectPair(primary: "built-in", external: "usb")
        precondition(store.activePreset == nil && store.isPresetNameAvailable("Музыка"))
        precondition(store.activatePreset(musicID!))
        precondition(store.externalUID == "bluetooth")
        precondition(store.entry(primary: "built-in", external: "bluetooth")?.profile == music)
        precondition(store.entry(primary: "built-in", external: "usb")?.profile.mode == .extensionMode)

        var updatedMusic = music
        updatedMusic.delay = 171
        store.updateActivePreset(profile: updatedMusic, format: "44100:2|48000:1")
        let bytes = try JSONEncoder().encode(store)
        var restored = try JSONDecoder().decode(ProfileStore.self, from: bytes)
        precondition(restored.activePreset?.id == musicID)
        precondition(restored.activePreset?.entry.profile == updatedMusic)
        precondition(restored.activatePreset(movieID!))
        precondition(restored.entry(primary: "built-in", external: "bluetooth")?.profile == movie)
        precondition(!restored.activatePreset(UUID()) && restored.activePreset?.id == movieID)
    }
}
