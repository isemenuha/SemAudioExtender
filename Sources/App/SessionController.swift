import AppKit
import AVFoundation
import Combine
import CoreAudio
import Foundation
import ServiceManagement

@MainActor
final class SessionController: NSObject, ObservableObject, NSApplicationDelegate {
    enum Phase: Equatable {
        case idle, preparing, running, waiting, failed
        var menuBarIcon: MenuBarIcon {
            switch self {
            case .idle: .idle
            case .running: .active
            case .preparing, .waiting, .failed: .attention
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var enabled = false
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var primaryUID = ""
    @Published private(set) var externalUID = ""
    @Published private(set) var profile = Profile()
    @Published private(set) var message = String(localized: "Выберите дополнительную колонку.")
    @Published private(set) var diagnostics: [BridgeStats] = []
    @Published private(set) var captureRate = 0.0
    @Published private(set) var testing = false
    @Published private(set) var hasInput = false
    @Published private(set) var reviewCalibration = false
    @Published private(set) var unstable = false
    @Published private(set) var loginEnabled = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var loginNotice: String?
    @Published private(set) var systemVolume: OutputVolume?
    @Published private(set) var language = SessionController.languageAtLaunch
    @Published private(set) var restartingForLanguage = false
    @Published private(set) var languageNotice: String?
    @Published private(set) var calibrating = false
    @Published private(set) var calibrationNotice: String?

    private static let languageAtLaunch = AppLanguage.saved
    @Published private var store = ProfileStore.load()
    private var session: AudioSession?
    private var startup: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var toneTimeout: Task<Void, Never>?
    private var calibrationTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var activeRoute: Route?
    private var sleeping = false
    private var previousInput: UInt64 = 0
    private var previousStats: [BridgeStats] = []
    private var stagnantTicks = 0
    private var recentXruns = 0
    private var volumeDevice: AudioDeviceID?
    private var volumeProperties: [AudioObjectPropertyAddress] = []
    private var volumeListener: AudioObjectPropertyListenerBlock?

    private struct Route: Equatable {
        let primary: String
        let external: String
        let systemDefault: AudioDeviceID?
    }

    var primary: OutputDevice? { devices.first { $0.uid == primaryUID } }
    var external: OutputDevice? { devices.first { $0.uid == externalUID } }
    var pairAvailable: Bool { primary != nil && external != nil && primaryUID != externalUID }
    var headerStatus: String {
        if phase == .running && !unstable && !hasInput {
            return String(localized: "Запустите музыку")
        }
        return message
    }
    var languageChangePending: Bool { language != Self.languageAtLaunch }
    var presets: [ProfileStore.Preset] { store.presets }
    var activePreset: ProfileStore.Preset? { store.activePreset }
    var presetHasChanges: Bool {
        guard let activePreset, let primary, let external else { return false }
        return activePreset.entry.profile != profile || activePreset.entry.format != formatKey(primary, external)
    }

    let updates = UpdateController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        updates.schedule()
        primaryUID = store.primaryUID
        externalUID = store.externalUID
        refreshDevices()
        loadProfile()
        updateIdleMessage()
        updateLoginStatus()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.sleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.wake() }
        })
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.cancel()
        stopRoute()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        if value { reconcile() }
        else {
            stopRoute()
            updateIdleMessage()
        }
    }

    func selectPrimary(_ uid: String) {
        guard uid != primaryUID, uid != externalUID else { return }
        primaryUID = uid
        selectionChanged()
    }

    func selectExternal(_ uid: String) {
        guard uid != externalUID, uid != primaryUID else { return }
        externalUID = uid
        selectionChanged()
    }

    func update<Value>(_ key: WritableKeyPath<Profile, Value>, _ value: Value) {
        var next = profile
        next[keyPath: key] = value
        if key == \Profile.delay { reviewCalibration = false }
        apply(next)
    }

    func resetDelay() {
        update(\.delay, 0)
    }

    func resetBassCutoff() {
        update(\.cutoff, Profile.defaultCutoff)
    }

    func canSavePreset(named name: String) -> Bool {
        pairAvailable && store.isPresetNameAvailable(name)
    }

    func savePreset(named name: String) -> Bool {
        guard let primary, let external,
              store.savePreset(named: name, primaryName: primary.name, externalName: external.name,
                               profile: profile, format: formatKey(primary, external)) != nil else { return false }
        store.persist()
        return true
    }

    func updateActivePreset() {
        guard let primary, let external, presetHasChanges else { return }
        store.updateActivePreset(profile: profile, format: formatKey(primary, external))
        store.persist()
    }

    func activatePreset(_ id: UUID) {
        guard store.activatePreset(id) else { return }
        let changesDevices = primaryUID != store.primaryUID || externalUID != store.externalUID
        stopTest()
        if changesDevices { stopRoute() }
        primaryUID = store.primaryUID
        externalUID = store.externalUID
        store.persist()
        loadProfile()
        if changesDevices {
            reconcile()
        } else {
            refreshSystemVolume()
            session?.configure(profile, systemVolume: systemVolume)
        }
    }

    func toggleTest() {
        guard !calibrating else { return }
        if testing { stopTest(); return }
        guard phase == .running, let session else { return }
        testing = true
        session.testSound(true)
        toneTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.stopTest()
        }
    }

    func toggleAutoCalibration() {
        if calibrating {
            stopAutoCalibration()
            return
        }
        guard phase == .running, let session else { return }
        stopTest()
        calibrating = true
        calibrationNotice = String(localized: "Готовим микрофон…")
        calibrationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.measureOffset(on: session)
                try Task.checkCancellation()
                self.stopAutoCalibration()
                switch result.status {
                case BridgeCalibrationMeasured:
                    self.update(\.delay, result.offsetMS.rounded())
                    self.calibrationNotice = String(localized: "Автосинхронизация: \(Int(result.offsetMS.rounded())) мс.")
                case BridgeCalibrationUnstable:
                    self.calibrationNotice = String(localized: "Замеры разошлись. Попробуйте снова в тихой комнате.")
                case BridgeCalibrationOutOfRange:
                    self.calibrationNotice = String(localized: "Задержка выходит за пределы ±\(Int(BridgeMaxDelayMS)) мс.")
                default:
                    self.calibrationNotice = String(localized: "Сигнал не распознан. Прибавьте громкость на колонке и попробуйте снова.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.stopAutoCalibration()
                self.calibrationNotice = error.localizedDescription
            }
        }
    }

    private func measureOffset(on session: AudioSession) async throws -> BridgeCalibrationResult {
        guard systemVolume?.correction(for: nil) != 0 else {
            throw AudioFailure(action: "Включите звук на обоих выходах.")
        }
        guard let microphone = HAL.builtInMicrophone else {
            throw AudioFailure(action: "Встроенный микрофон недоступен.")
        }
        let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
        let allowed = authorization == .notDetermined
            ? await AVCaptureDevice.requestAccess(for: .audio)
            : authorization == .authorized
        try Task.checkCancellation()
        guard allowed else {
            throw AudioFailure(action: "Разрешите микрофон в настройках конфиденциальности macOS.")
        }
        calibrationNotice = String(localized: "Скоро прозвучат тестовые сигналы.")
        try await Task.sleep(for: .seconds(2))
        try Task.checkCancellation()
        try session.openCalibrationMicrophone(microphone)
        for _ in 0..<24 {
            if try session.microphoneReady() { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard try session.microphoneReady() else { throw AudioFailure(action: "Микрофон недоступен") }
        calibrationNotice = String(localized: "Измеряем задержку. Оставьте Mac и колонку на месте.")
        let startingStats = session.stats
        session.playCalibration()
        try await Task.sleep(for: .seconds(BridgeCalibrationListenTime()))
        let interrupted = zip(session.stats, startingStats).contains {
            $0.underruns > $1.underruns || $0.overruns > $1.overruns
        }
        guard !interrupted else {
            throw AudioFailure(action: "Звуковой поток прервался во время замера. Повторите настройку.")
        }
        let recording = try session.collectCalibrationSamples()
        session.stopCalibration()
        return await Task.detached(priority: .userInitiated) {
            recording.samples.withUnsafeBufferPointer {
                BridgeCalibrationEstimate($0.baseAddress, UInt32($0.count), recording.rate)
            }
        }.value
    }

    private func stopAutoCalibration() {
        guard calibrating else { return }
        calibrationTask?.cancel()
        calibrationTask = nil
        calibrating = false
        calibrationNotice = nil
        session?.stopCalibration()
    }

    func setLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginNotice = nil
        } catch {
            loginNotice = error.localizedDescription
        }
        updateLoginStatus()
    }

    func updateLoginStatus() {
        let status = SMAppService.mainApp.status
        let needsApproval = status == .requiresApproval
        let isRegistered = status == .enabled || needsApproval
        if loginEnabled != isRegistered { loginEnabled = isRegistered }
        if loginNeedsApproval != needsApproval { loginNeedsApproval = needsApproval }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func selectLanguage(_ value: AppLanguage) {
        guard value != language, !restartingForLanguage else { return }
        value.save()
        language = value
        languageNotice = nil
    }

    func restartForLanguage() {
        guard languageChangePending, !restartingForLanguage else { return }
        restartingForLanguage = true
        languageNotice = nil
        // Flush the preference before the new process resolves its main bundle's language.
        UserDefaults.standard.synchronize()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] app, _ in
            let started = app.map { $0.processIdentifier != getpid() } ?? false
            Task { @MainActor in
                if started {
                    NSApplication.shared.terminate(nil)
                } else {
                    self?.restartingForLanguage = false
                    self?.languageNotice = String(localized: "Перезапуск не удался. Выйдите из приложения и откройте его снова.")
                }
            }
        }
    }

    func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func selectionChanged() {
        stopRoute()
        store.selectPair(primary: primaryUID, external: externalUID)
        store.persist()
        loadProfile()
        reconcile()
    }

    private func apply(_ value: Profile) {
        var next = value
        next.normalize()
        profile = next
        refreshSystemVolume()
        session?.configure(next, systemVolume: systemVolume)
        if let primary, let external {
            store.save(next, format: formatKey(primary, external))
            store.persist()
        }
    }

    private func formatKey(_ primary: OutputDevice, _ external: OutputDevice) -> String {
        "\(primary.rate):\(primary.channels)|\(external.rate):\(external.channels)"
    }

    private func loadProfile() {
        let entry = store.entry(primary: primaryUID, external: externalUID)
        var next = entry?.profile ?? Profile()
        next.normalize()
        profile = next
        reviewCalibration = false
        if let entry, let primary, let external {
            reviewCalibration = entry.format != formatKey(primary, external)
        }
    }

    private func refreshDevices() {
        let available = HAL.outputs()
        if devices != available { devices = available }
        if primaryUID.isEmpty,
           let preferred = available.first(where: { $0.builtIn && $0.uid != externalUID }) ??
                           available.first(where: { $0.id == HAL.defaultOutput && $0.uid != externalUID }) ??
                           available.first(where: { $0.uid != externalUID }) {
            primaryUID = preferred.uid
            store.primaryUID = preferred.uid
            store.persist()
        }
    }

    private func reconcile() {
        guard enabled, !sleeping else { updateIdleMessage(); return }
        guard let primary, let external, primary.id != external.id else {
            if session != nil { reviewCalibration = true }
            stopRoute()
            phase = .waiting
            message = String(localized: "Нет одного из выходов. Используется обычный вывод macOS.")
            return
        }
        let route = Route(primary: primary.signature, external: external.signature, systemDefault: HAL.defaultOutput)
        if activeRoute == route { return }
        if activeRoute != nil { reviewCalibration = true }
        stopRoute()
        activeRoute = route
        phase = .preparing
        message = String(localized: "Подготавливаем аудиовыходы…")
        let proposed = AudioSession()
        session = proposed
        refreshSystemVolume()
        startup = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try proposed.prepare(primary: primary, external: external)
                proposed.configure(self.profile, systemVolume: self.systemVolume)
                for _ in 0..<20 {
                    if proposed.stats.allSatisfy({ $0.callbacks > 0 }) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                try Task.checkCancellation()
                self.message = String(localized: "Запускаем системный захват. macOS может запросить разрешение.")
                try proposed.startCapture()
                for _ in 0..<150 {
                    if proposed.inputCallbacks > 0 { break }
                    try await Task.sleep(for: .milliseconds(200))
                }
                try Task.checkCancellation()
                guard proposed.inputCallbacks > 0, proposed.formatIsCurrent() else {
                    throw AudioFailure(action: "Нет PCM от Core Audio. Проверьте разрешение на запись системного звука и подключение устройств.")
                }
                self.captureRate = proposed.sampleRate
                self.previousInput = proposed.inputCallbacks
                self.previousStats = proposed.stats
                self.phase = .running
                self.updateRunningMessage()
            } catch is CancellationError {
                return
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    private func tick() {
        guard !sleeping else { return }
        refreshDevices()
        updateLoginStatus()
        if enabled { reconcile() }
        else if phase == .idle { updateIdleMessage() }
        refreshSystemVolume()
        guard phase == .running, let session else { return }
        guard session.formatIsCurrent() else {
            reviewCalibration = true
            stopRoute()
            reconcile()
            return
        }

        let input = session.inputCallbacks
        let outputs = session.stats
        let callbacksStopped = input == previousInput ||
            zip(outputs, previousStats).contains { $0.callbacks == $1.callbacks }
        stagnantTicks = callbacksStopped ? stagnantTicks + 1 : 0
        if stagnantTicks >= 3 {
            fail(String(localized: "Аудиопоток остановился. Обычный вывод восстановлен."))
            return
        }
        let newXruns = zip(outputs, previousStats).contains {
            $0.underruns > $1.underruns || $0.overruns > $1.overruns
        }
        recentXruns = newXruns ? min(10, recentXruns + 3) : max(0, recentXruns - 1)
        unstable = recentXruns >= 5
        previousInput = input
        previousStats = outputs
        diagnostics = outputs
        hasInput = session.hasSignal
        updateRunningMessage()
    }

    private func stopTest() {
        toneTimeout?.cancel()
        toneTimeout = nil
        testing = false
        session?.testSound(false)
    }

    private func stopRoute() {
        startup?.cancel()
        startup = nil
        stopTest()
        stopAutoCalibration()
        calibrationNotice = nil
        session?.stop()
        session = nil
        unwatchVolume()
        systemVolume = nil
        activeRoute = nil
        previousInput = 0
        previousStats = []
        stagnantTicks = 0
        recentXruns = 0
        unstable = false
        hasInput = false
        captureRate = 0
    }

    private func refreshSystemVolume() {
        let wanted = profile.followSystemVolume ? activeRoute?.systemDefault : nil
        if wanted != volumeDevice {
            unwatchVolume()
            if let wanted {
                let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        guard let self, self.volumeDevice == wanted else { return }
                        self.refreshSystemVolume()
                    }
                }
                volumeDevice = wanted
                volumeListener = listener
                volumeProperties = HAL.volumeProperties.filter { property in
                    var property = property
                    return AudioObjectHasProperty(wanted, &property) &&
                        AudioObjectAddPropertyListenerBlock(wanted, &property, .main, listener) == noErr
                }
            }
        }
        let next = wanted.flatMap(HAL.outputVolume)
        // Keep a known level across a transient read failure on the same device.
        if next == nil, let wanted, systemVolume?.device == wanted { return }
        if next != systemVolume {
            systemVolume = next
            session?.configure(profile, systemVolume: next)
        }
    }

    private func unwatchVolume() {
        if let volumeDevice, let volumeListener {
            for var property in volumeProperties {
                AudioObjectRemovePropertyListenerBlock(volumeDevice, &property, .main, volumeListener)
            }
        }
        volumeDevice = nil
        volumeListener = nil
        volumeProperties = []
    }

    private func fail(_ error: String) {
        if let session { diagnostics = session.stats }
        stopRoute()
        enabled = false
        phase = .failed
        message = error
    }

    private func sleep() {
        sleeping = true
        stopRoute()
        phase = enabled ? .waiting : .idle
        message = String(localized: "Приостановлено на время сна.")
    }

    private func wake() {
        sleeping = false
        if enabled { reviewCalibration = store.entry(primary: primaryUID, external: externalUID) != nil }
        refreshDevices()
        reconcile()
    }

    private func updateIdleMessage() {
        phase = .idle
        message = pairAvailable ? String(localized: "Используется обычный вывод macOS.") :
            String(localized: "Выберите два подключённых аудиовыхода.")
    }

    private func updateRunningMessage() {
        if unstable { message = String(localized: "Нестабильная задержка. Проверьте соединение и счётчики потока.") }
        else if !hasInput {
            message = String(localized: "Запустите музыку. Если сигнал не появится, проверьте разрешение на запись системного звука.")
        } else if reviewCalibration { message = String(localized: "Проверьте ручную коррекцию после смены устройства или формата.") }
        else { message = String(localized: "Системный звук направляется на оба выхода.") }
    }
}
