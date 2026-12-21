import CoreAudio
import Foundation

struct AudioFailure: LocalizedError {
    let action: LocalizedStringResource
    var status: OSStatus? = nil

    var errorDescription: String? {
        let message = String(localized: action)
        guard let status else { return message }
        return String(localized: "\(message) (Core Audio: \(status)).")
    }
}

func checkAudio(_ status: OSStatus, _ action: LocalizedStringResource) throws {
    guard status == noErr else { throw AudioFailure(action: action, status: status) }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: element)
    }

    static func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> T? {
        var value = initial
        var property = address(selector, scope, element: element)
        var size = UInt32(MemoryLayout<T>.size)
        let result = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, bytes.baseAddress!)
        }
        return result == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: result))
        let status = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &result)
        guard status == noErr, let result else { return nil }
        return result.takeRetainedValue() as String
    }

    static func list<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [T] {
        var property = address(selector, scope)
        var size: UInt32 = 0
        let stride = MemoryLayout<T>.stride
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr,
              size > 0, Int(size).isMultiple(of: stride) else { return [] }
        var values = Array(repeating: initial, count: Int(size) / stride)
        let status = values.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? Array(values.prefix(Int(size) / stride)) : []
    }

    static var defaultOutput: AudioDeviceID? {
        guard let id = read(system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioDeviceID(0)),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static var volumeProperties: [AudioObjectPropertyAddress] {
        let selectors = [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels,
                         kAudioDevicePropertyMute]
        return (0...2).flatMap { element in
            selectors.map { address($0, kAudioObjectPropertyScopeOutput, element: UInt32(element)) }
        }
    }

    static func outputVolume(_ device: AudioDeviceID) -> OutputVolume? {
        let scope = kAudioObjectPropertyScopeOutput
        let channels: [AudioObjectPropertyElement] = [1, 2]
        let mute = read(device, kAudioDevicePropertyMute, initial: UInt32(0), scope: scope)
        let channelMutes = channels.compactMap {
            read(device, kAudioDevicePropertyMute, initial: UInt32(0), scope: scope, element: $0)
        }
        let muted = mute == 1 || (channelMutes.count == channels.count && channelMutes.allSatisfy { $0 != 0 })

        func readLevel(_ element: AudioObjectPropertyElement) -> (scalar: Float?, gain: Float)? {
            let scalar = read(device, kAudioDevicePropertyVolumeScalar, initial: Float(0),
                              scope: scope, element: element)
                .flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
            if scalar == 0 { return (scalar, 0) }
            let decibels = read(device, kAudioDevicePropertyVolumeDecibels, initial: Float(0),
                                scope: scope, element: element)
            if let decibels, !decibels.isNaN {
                let range = read(device, kAudioDevicePropertyVolumeRangeDecibels,
                                 initial: AudioValueRange(), scope: scope, element: element)
                let maxDB = range?.mMaximum ?? 0
                if maxDB.isFinite {
                    let gain = pow(10, min(0, (Double(decibels) - maxDB) / 20))
                    return (scalar, Float(gain))
                }
            }
            return scalar.map { ($0, $0) }
        }

        if let main = readLevel(kAudioObjectPropertyElementMain) {
            return OutputVolume(device: device, scalar: main.scalar, gain: main.gain, muted: muted)
        }
        let levels = channels.compactMap(readLevel)
        guard let loudest = levels.max(by: { $0.gain < $1.gain }) else { return nil }
        return OutputVolume(device: device, scalar: loudest.scalar, gain: loudest.gain, muted: muted)
    }

    static func ownProcess() throws -> AudioObjectID {
        var pid = getpid()
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        try checkAudio(AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout<pid_t>.size),
                                                   &pid, &size, &id), "Не удалось исключить SemAudioExtender из захвата")
        guard id != kAudioObjectUnknown else {
            throw AudioFailure(action: "Core Audio не зарегистрировал процесс SemAudioExtender")
        }
        return id
    }

    static func outputs() -> [OutputDevice] {
        list(system, kAudioHardwarePropertyDevices, initial: AudioDeviceID(0))
            .compactMap(OutputDevice.init)
            .sorted {
                if $0.builtIn != $1.builtIn { return $0.builtIn }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    static var builtInMicrophone: AudioDeviceID? {
        list(system, kAudioHardwarePropertyDevices, initial: AudioDeviceID(0)).first { id in
            read(id, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) == 1 &&
                read(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn &&
                !list(id, kAudioDevicePropertyStreams, initial: AudioStreamID(0),
                      scope: kAudioObjectPropertyScopeInput).isEmpty
        }
    }
}

struct OutputVolume: Equatable {
    let device: AudioDeviceID
    let scalar: Float?
    let gain: Float
    let muted: Bool

    func correction(for output: AudioDeviceID?) -> Float {
        if muted || gain == 0 { return 0 }
        // The default device applies its own volume after SemAudioExtender renders.
        return output == device ? 1 : gain
    }

    func secondaryCalibrationGain(for output: AudioDeviceID?) -> Float {
        // Recover up to 12 dB of software attenuation within the existing pulse ceiling.
        min(1, correction(for: output) * 4)
    }
}

struct OutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let builtIn: Bool
    let rate: Double
    let channels: UInt32
    let formats: [String]
    let streamSignature: [String]

    init?(id: AudioDeviceID) {
        let scope = kAudioObjectPropertyScopeOutput
        guard HAL.read(id, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) == 1,
              let name = HAL.string(id, kAudioObjectPropertyName),
              let uid = HAL.string(id, kAudioDevicePropertyDeviceUID),
              let rate = HAL.read(id, kAudioDevicePropertyNominalSampleRate, initial: Double(0)),
              rate.isFinite, rate >= 8000, rate <= 384000 else { return nil }
        let streams = HAL.list(id, kAudioDevicePropertyStreams, initial: AudioStreamID(0), scope: scope)
        let active = streams.compactMap {
            HAL.read($0, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
        }
        let channels = active.reduce(UInt32(0)) { $0 + $1.mChannelsPerFrame }
        guard channels > 0 else { return nil }
        let transport = HAL.read(id, kAudioDevicePropertyTransportType, initial: UInt32(0))
        let physicalTransports: Set<UInt32> = [
            kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
            kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
            kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort,
            kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeThunderbolt,
            kAudioDeviceTransportTypeFireWire
        ]
        guard let transport, physicalTransports.contains(transport) else {
            return nil
        }
        // eqMac advertises its software loopback as USB.
        if HAL.string(id, kAudioObjectPropertyManufacturer) == "Bitgapp Ltd" { return nil }
        self.id = id
        self.uid = uid
        self.name = name
        self.rate = rate
        self.channels = channels
        builtIn = transport == kAudioDeviceTransportTypeBuiltIn
        streamSignature = zip(streams, active).map { stream, asbd in
            "\(stream):\(asbd.mSampleRate):\(asbd.mChannelsPerFrame):\(asbd.mFormatID):\(asbd.mFormatFlags):\(asbd.mBitsPerChannel)"
        }
        let ranges = streams.flatMap {
            HAL.list($0, kAudioStreamPropertyAvailableVirtualFormats,
                     initial: AudioStreamRangedDescription())
        }
        formats = Array(Set(ranges.compactMap { format -> String? in
            let range = format.mSampleRateRange
            guard range.mMinimum.isFinite, range.mMaximum.isFinite,
                  range.mMinimum >= 0, range.mMaximum <= 1_000_000 else { return nil }
            let low = Int(range.mMinimum.rounded())
            let high = Int(range.mMaximum.rounded())
            let label = low == high ? "\(low)" : "\(low)–\(high)"
            return String(localized: "\(label) Гц · \(format.mFormat.mChannelsPerFrame) кан.")
        })).sorted()
    }

    var signature: String { "\(id):\(rate):\(channels):\(streamSignature.joined(separator: ","))" }
}
