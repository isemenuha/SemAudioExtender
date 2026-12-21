import CoreAudio
import Foundation

@main
struct HALProbe {
    static func main() {
        if CommandLine.arguments.contains("--routes") {
            reportRoutes()
            return
        }
        if CommandLine.arguments.contains("--volume") {
            if let device = HAL.defaultOutput, let volume = HAL.outputVolume(device) {
                print("Уровень системного выхода доступен: \(volume.scalar != nil ? "шкала и усиление" : "усиление")")
            } else {
                print("Уровень системного выхода недоступен")
            }
            return
        }
        let devices = HAL.outputs()
        print("Выходы HAL: \(devices.count)")
        for output in devices {
            print("\(output.name) · \(output.rate) Гц · \(output.channels) каналов")
        }
        guard !devices.isEmpty else { return }
        var tap = AudioObjectID(kAudioObjectUnknown)
        var aggregate = AudioDeviceID(kAudioObjectUnknown)
        defer {
            if aggregate != kAudioObjectUnknown {
                print("Уничтожение aggregate: \(AudioHardwareDestroyAggregateDevice(aggregate))")
            }
            if tap != kAudioObjectUnknown {
                print("Уничтожение tap: \(AudioHardwareDestroyProcessTap(tap))")
            }
        }
        do {
            let config = CATapDescription(stereoGlobalTapButExcludeProcesses: [try HAL.ownProcess()])
            config.isPrivate = true
            config.muteBehavior = .unmuted
            try checkAudio(AudioHardwareCreateProcessTap(config, &tap), "Создание tap")
            let format = HAL.read(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
            print("Tap: \(format?.mSampleRate ?? 0) Гц · \(format?.mChannelsPerFrame ?? 0) каналов")
            guard let uid = HAL.string(tap, kAudioTapPropertyUID) else {
                throw AudioFailure(action: "UID tap недоступен")
            }
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "SemAudioExtender HAL Probe",
                kAudioAggregateDeviceUIDKey: "SemAudioExtender.Probe.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uid]]
            ]
            try checkAudio(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
                           "Создание частного aggregate")
            print("Aggregate: \(HAL.read(aggregate, kAudioDevicePropertyNominalSampleRate, initial: Double(0)) ?? 0) Гц")
            if let format { try checkPlaybackUnits(devices: devices, captureRate: format.mSampleRate) }
        } catch {
            print(error.localizedDescription)
        }
    }

    static func reportRoutes() {
        func name(_ device: AudioDeviceID?) -> String {
            guard let device else { return "нет" }
            return HAL.string(device, kAudioObjectPropertyName) ?? "HAL \(device)"
        }
        let systemOutput = HAL.read(HAL.system, kAudioHardwarePropertyDefaultSystemOutputDevice,
                                    initial: AudioDeviceID(0))
        print("Основной вывод macOS: \(name(HAL.defaultOutput))")
        print("Вывод системных сигналов: \(name(systemOutput))")
        let processes = HAL.list(HAL.system, kAudioHardwarePropertyProcessObjectList, initial: AudioObjectID(0))
        for process in processes {
            guard HAL.read(process, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) == 1 else { continue }
            let outputs = HAL.list(process, kAudioProcessPropertyDevices, initial: AudioDeviceID(0),
                                   scope: kAudioObjectPropertyScopeOutput)
            let bundle = HAL.string(process, kAudioProcessPropertyBundleID) ?? "Процесс"
            print("\(bundle) → \(outputs.map { name($0) }.joined(separator: ", "))")
        }
        let taps = HAL.list(HAL.system, kAudioHardwarePropertyTapList, initial: AudioObjectID(0))
        let ownedNames = taps.compactMap { HAL.string($0, kAudioObjectPropertyName) }
                             .filter { $0.hasPrefix("SemAudioExtender") || $0.hasPrefix("AudioBridge") }
        print("Видимые tap SemAudioExtender: \(ownedNames.count)")
    }

    static func checkPlaybackUnits(devices: [OutputDevice], captureRate: Double) throws {
        guard let main = devices.first(where: { $0.builtIn }) else { return }
        var selected = [main]
        if CommandLine.arguments.contains("--pair"), let external = devices.first(where: { !$0.builtIn }) {
            selected.append(external)
        }
        let systemDefault = HAL.defaultOutput
        var outputs: [OpaquePointer] = []
        defer { outputs.forEach(BridgeOutputDestroy) }
        for device in selected {
            var status: OSStatus = noErr
            guard let output = BridgeOutputCreate(device.id, captureRate, &status) else {
                throw AudioFailure(action: "Подготовка \(device.name)", status: status)
            }
            outputs.append(output)
            try checkAudio(BridgeOutputStart(output), "Запуск \(device.name) с тишиной")
        }
        Thread.sleep(forTimeInterval: 0.4)
        for (device, output) in zip(selected, outputs) {
            let count = BridgeOutputStats(output).callbacks
            guard count > 0 else { throw AudioFailure(action: "Нет callbacks: \(device.name)") }
            print("\(device.name): \(count) callback с нулевым PCM")
        }
        outputs.forEach(BridgeOutputSilence)
        for output in outputs {
            guard BridgeOutputClose(output) else { throw AudioFailure(action: "Ошибка закрытия AUHAL") }
        }
        let stopped = outputs.map { BridgeOutputStats($0).callbacks }
        Thread.sleep(forTimeInterval: 0.15)
        guard stopped == outputs.map({ BridgeOutputStats($0).callbacks }), systemDefault == HAL.defaultOutput else {
            throw AudioFailure(action: "Выход продолжил callbacks или сменился системный маршрут")
        }
        print("Выходы закрыты; callbacks остановились; системный выход не изменился")
    }
}
