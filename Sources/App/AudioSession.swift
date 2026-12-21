import CoreAudio
import Foundation

@MainActor
final class AudioSession {
    private var primary: OpaquePointer?
    private var external: OpaquePointer?
    private var primaryDevice: AudioDeviceID?
    private var externalDevice: AudioDeviceID?
    private var capture: OpaquePointer?
    private var microphone: OpaquePointer?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioDeviceID(kAudioObjectUnknown)

    private(set) var sampleRate = 0.0
    private var channels: UInt32 = 0
    var inputCallbacks: UInt64 { capture.map(BridgeCaptureCallbacks) ?? 0 }
    var hasSignal: Bool { capture.map(BridgeCaptureHasSignal) ?? false }
    var stats: [BridgeStats] { [primary, external].compactMap { $0.map(BridgeOutputStats) } }

    func prepare(primary main: OutputDevice, external speaker: OutputDevice) throws {
        guard main.id != speaker.id else {
            throw AudioFailure(action: "Выберите два разных аудиовыхода")
        }
        primaryDevice = main.id
        externalDevice = speaker.id
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [try HAL.ownProcess()])
        description.name = "SemAudioExtender System Audio"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try checkAudio(AudioHardwareCreateProcessTap(description, &tap), "Не удалось создать захват системного звука")
        guard let format = currentTapFormat(), valid(format),
              let tapUID = HAL.string(tap, kAudioTapPropertyUID) else {
            throw AudioFailure(action: "Core Audio вернул неподдерживаемый формат захвата")
        }
        sampleRate = format.mSampleRate
        channels = format.mChannelsPerFrame
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SemAudioExtender Capture",
            kAudioAggregateDeviceUIDKey: "SemAudioExtender.Capture.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]]
        ]
        try checkAudio(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
                       "Не удалось создать частный аудиовход")

        var result: OSStatus = noErr
        primary = BridgeOutputCreate(main.id, sampleRate, &result)
        try require(primary, status: result, action: "Не удалось подготовить \(main.name)")
        external = BridgeOutputCreate(speaker.id, sampleRate, &result)
        try require(external, status: result, action: "Не удалось подготовить \(speaker.name)")
        guard let primary, let external else { return }
        try checkAudio(BridgeOutputStart(primary), "Не удалось запустить \(main.name)")
        try checkAudio(BridgeOutputStart(external), "Не удалось запустить \(speaker.name)")
    }

    func startCapture() throws {
        guard let primary, let external,
              stats.allSatisfy({ $0.callbacks > 0 }),
              formatIsCurrent() else {
            throw AudioFailure(action: "Аудиовыходы не запустились или изменился формат захвата")
        }
        var status: OSStatus = noErr
        capture = BridgeCaptureCreate(aggregate, channels, primary, external, &status)
        try require(capture, status: status, action: "Не удалось подготовить системный захват")
        if let capture {
            try checkAudio(BridgeCaptureStart(capture),
                           "Не удалось начать захват. Проверьте разрешение на запись системного звука")
        }
    }

    func formatIsCurrent() -> Bool {
        guard let format = currentTapFormat(), let aggregateRate = HAL.read(
            aggregate, kAudioDevicePropertyNominalSampleRate, initial: Double(0)
        ) else { return false }
        return valid(format) && format.mSampleRate == sampleRate &&
            format.mChannelsPerFrame == channels && aggregateRate == sampleRate
    }

    func configure(_ p: Profile, systemVolume: OutputVolume?) {
        let mainCorrection = systemVolume?.correction(for: primaryDevice) ?? 1
        let externalCorrection = systemVolume?.correction(for: externalDevice) ?? 1
        if let primary {
            BridgeOutputSetCalibrationGain(primary, mainCorrection)
            BridgeOutputConfigure(primary, BridgeSettings(
                gain: p.primaryMuted ? 0 : Float(p.master * p.primary / 10000) * mainCorrection,
                cutoff: 100, delayMS: Float(max(0, p.delay)), boostDB: 0,
                bass: false, mono: false, subsonic: false
            ))
        }
        if let external {
            let calibrationGain = systemVolume?.secondaryCalibrationGain(for: externalDevice) ?? 1
            BridgeOutputSetCalibrationGain(external, calibrationGain)
            let bass = p.mode == .bass
            BridgeOutputConfigure(external, BridgeSettings(
                gain: p.externalMuted ? 0 : Float(p.master * p.external / 10000) * externalCorrection,
                cutoff: Float(p.cutoff), delayMS: Float(max(0, -p.delay)), boostDB: Float(p.bassBoost),
                bass: bass, mono: bass && p.mono, subsonic: bass && p.subsonic
            ))
        }
    }

    func testSound(_ enabled: Bool) {
        if let capture { BridgeCaptureTestSound(capture, enabled) }
    }

    func openCalibrationMicrophone(_ device: AudioDeviceID) throws {
        var status: OSStatus = noErr
        microphone = BridgeMicrophoneStart(device, &status)
        try require(microphone, status: status, action: "Не удалось открыть встроенный микрофон")
    }

    func microphoneReady() throws -> Bool {
        guard let microphone else { return false }
        try checkAudio(BridgeMicrophoneError(microphone), "Не удалось получить звук с микрофона")
        return Double(BridgeMicrophoneFrames(microphone)) >= BridgeMicrophoneRate(microphone) * 0.06
    }

    func playCalibration() {
        guard let capture else { return }
        BridgeCaptureCalibrate(capture, true)
    }

    func collectCalibrationSamples() throws -> (samples: [Float], rate: Double) {
        guard let microphone else { throw AudioFailure(action: "Микрофон недоступен") }
        try checkAudio(BridgeMicrophoneStop(microphone), "Не удалось остановить микрофон")
        try checkAudio(BridgeMicrophoneError(microphone), "Не удалось получить звук с микрофона")
        guard let samples = BridgeMicrophoneSamples(microphone) else {
            throw AudioFailure(action: "Не удалось получить звук с микрофона")
        }
        let count = Int(BridgeMicrophoneFrames(microphone))
        return (Array(UnsafeBufferPointer(start: samples, count: count)), BridgeMicrophoneRate(microphone))
    }

    func stopCalibration() {
        if let capture { BridgeCaptureCalibrate(capture, false) }
        if let microphone { BridgeMicrophoneDestroy(microphone) }
        microphone = nil
    }

    func stop() {
        let outputs = [primary, external].compactMap { $0 }
        // Silence and release both playback units before Core Audio unmutes the original sources.
        outputs.forEach(BridgeOutputSilence)
        stopCalibration()
        for output in outputs { _ = BridgeOutputClose(output) }
        let detached = capture.map(BridgeCaptureDetach) ?? true
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        // Aggregate destruction is asynchronous. Keep callback memory alive if detach failed.
        if detached {
            if let capture { BridgeCaptureRelease(capture) }
            outputs.forEach(BridgeOutputDestroy)
        }
        aggregate = kAudioObjectUnknown
        tap = kAudioObjectUnknown
        capture = nil
        primary = nil
        external = nil
        primaryDevice = nil
        externalDevice = nil
    }

    private func currentTapFormat() -> AudioStreamBasicDescription? {
        HAL.read(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
    }

    private func valid(_ format: AudioStreamBasicDescription) -> Bool {
        let nonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let frameBytes = 4 * (nonInterleaved ? 1 : format.mChannelsPerFrame)
        return format.mFormatID == kAudioFormatLinearPCM &&
            format.mFormatFlags & kAudioFormatFlagIsFloat != 0 &&
            format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 &&
            format.mBitsPerChannel == 32 && format.mBytesPerFrame == frameBytes &&
            (1...2).contains(format.mChannelsPerFrame) &&
            (8000...384000).contains(format.mSampleRate)
    }

    private func require(_ pointer: OpaquePointer?, status: OSStatus, action: LocalizedStringResource) throws {
        guard pointer != nil else { throw AudioFailure(action: action, status: status) }
    }
}
