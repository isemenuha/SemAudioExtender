import AppKit
import SwiftUI

@main
struct SemAudioExtenderApp: App {
    @NSApplicationDelegateAdaptor(SessionController.self) private var controller

    var body: some Scene {
        MenuBarExtra {
            BridgePanel(controller: controller)
        } label: {
            MenuBarLabel(controller: controller)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        Image(nsImage: controller.phase.menuBarIcon.image)
            .accessibilityLabel("SemAudioExtender")
    }
}

private struct BridgePanel: View {
    @ObservedObject var controller: SessionController
    private var showingSettings = State<Bool>(initialValue: false)
    private var presetName = State<String>(initialValue: "")
    private let outputLabelWidth: CGFloat = 116

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if showingSettings.wrappedValue {
                        settings
                    } else {
                        routing
                        Divider()
                        levels
                        if controller.profile.mode == .bass {
                            Divider()
                            bass
                        }
                        Divider()
                        sync
                        Divider()
                        details
                    }
                }
                .padding(16)
            }
            Divider()
            VStack(spacing: 8) {
                UpdatePanel(updates: controller.updates, settings: showingSettings.wrappedValue)
                Link(destination: URL(string: "https://github.com/isemenuha/SemAudioExtender")!) {
                    Label {
                        Text("Поставить звезду на GitHub")
                    } icon: {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                    }
                    .font(.callout)
                }
                HStack {
                    Button {
                        showingSettings.wrappedValue.toggle()
                    } label: {
                        if showingSettings.wrappedValue {
                            Label("К звуку", systemImage: "chevron.left")
                        } else {
                            Label("Настройки…", systemImage: "gearshape")
                        }
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button("Выйти") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(.borderless)
                        .keyboardShortcut("q", modifiers: .command)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .frame(width: 400, height: 680)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 42, height: 42)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                        .overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("SemAudioExtender")
                    .font(.system(size: 18, weight: .semibold))
                Text(controller.headerStatus)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(controller.message)
                    .accessibilityLabel(controller.message)
                    .accessibilityIdentifier("routingStatus")
            }
            Spacer(minLength: 4)
            Toggle("Расширение аудио", isOn: Binding(
                get: { controller.enabled }, set: controller.setEnabled
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!controller.enabled && !controller.pairAvailable)
            .accessibilityIdentifier("routingEnabled")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var statusColor: Color {
        switch controller.phase {
        case .running: controller.unstable ? .orange : .teal
        case .preparing, .waiting: .orange
        case .failed: .red
        case .idle: .secondary
        }
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Аудиовыходы", icon: "speaker.wave.2")
            devicePicker("Основной", selection: Binding(
                get: { controller.primaryUID }, set: controller.selectPrimary
            ), excluding: controller.externalUID)
            devicePicker("Дополнительный", selection: Binding(
                get: { controller.externalUID }, set: controller.selectExternal
            ), excluding: controller.primaryUID)
            if controller.presets.isEmpty {
                Button("Сохранить профиль…") { showingSettings.wrappedValue = true }
                    .buttonStyle(.borderless)
                    .disabled(!controller.pairAvailable)
            } else {
                profileMenu
            }
            if controller.devices.count < 2 {
                Text("Подключите Bluetooth-колонку в настройках macOS или подсоедините USB-аудиоустройство.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Режим", selection: field(\.mode)) {
                ForEach(ListeningMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!controller.pairAvailable)
        }
        .font(.callout)
        .controlSize(.regular)
    }

    private var profileMenu: some View {
        HStack {
            Text("Профиль").frame(width: outputLabelWidth, alignment: .leading)
            Menu {
                ForEach(controller.presets) { preset in
                    let label = "\(preset.name) · \(preset.primaryName) → \(preset.externalName)"
                    Button {
                        controller.activatePreset(preset.id)
                    } label: {
                        if preset.id == controller.activePreset?.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                if let profile = controller.activePreset {
                    Text(profile.name).lineLimit(1)
                } else {
                    Text("Выбрать профиль")
                }
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 13) {
            heading("Язык интерфейса", icon: "globe")
            Picker("Язык интерфейса", selection: Binding(
                get: { controller.language }, set: controller.selectLanguage
            )) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.title).tag(language)
                }
            }
            .labelsHidden()
            .disabled(controller.restartingForLanguage)
            if controller.languageChangePending {
                HStack {
                    Text("Язык изменится после перезапуска.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Перезапустить") { controller.restartForLanguage() }
                        .disabled(controller.restartingForLanguage)
                }
                if let notice = controller.languageNotice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            heading("Запуск", icon: "power")
            Toggle("Запускать SemAudioExtender при входе в macOS", isOn: Binding(
                get: { controller.loginEnabled }, set: controller.setLogin
            ))
            if controller.loginNeedsApproval {
                Button("Открыть настройки объектов входа…") { controller.openLoginItems() }
                    .buttonStyle(.borderless)
            }
            if let notice = controller.loginNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            heading("Профили устройств", icon: "bookmark")
            if !controller.presets.isEmpty {
                profileMenu
            }
            if let primary = controller.primary, let external = controller.external {
                Text("\(primary.name) → \(external.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Название профиля", text: presetName.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(savePreset)
                    Button("Сохранить", action: savePreset)
                        .disabled(!controller.canSavePreset(named: presetName.wrappedValue))
                }
                if controller.presetHasChanges, let active = controller.activePreset {
                    Button("Обновить «\(active.name)»") { controller.updateActivePreset() }
                }
            } else {
                Text("Подключите и выберите оба выхода, чтобы сохранить профиль.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Button("Разрешения на захват звука…") { controller.openPrivacy() }
                .buttonStyle(.borderless)
        }
    }

    private func savePreset() {
        if controller.savePreset(named: presetName.wrappedValue) {
            presetName.wrappedValue = ""
        }
    }

    private func devicePicker(_ label: LocalizedStringKey, selection: Binding<String>, excluding: String) -> some View {
        HStack {
            Text(label).frame(width: outputLabelWidth, alignment: .leading)
            Picker(label, selection: selection) {
                Text("Выберите устройство").tag("")
                if !selection.wrappedValue.isEmpty,
                   !controller.devices.contains(where: { $0.uid == selection.wrappedValue }) {
                    Text("Устройство отключено").tag(selection.wrappedValue)
                        .disabled(true)
                }
                ForEach(controller.devices.filter { $0.uid != excluding }) { device in
                    Text(device.name).tag(device.uid)
                }
            }
            .labelsHidden()
        }
    }

    private var levels: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Громкость", icon: "slider.horizontal.3")
            HStack(spacing: 8) {
                slider("Общая", value: field(\.master), range: 0...100, step: 1, unit: "%")
                Color.clear.frame(width: 20, height: 0)
                    .accessibilityHidden(true)
            }
            outputLevel("Основной", level: field(\.primary), mute: field(\.primaryMuted))
            outputLevel("Дополнительный", level: field(\.external), mute: field(\.externalMuted))
            Toggle("Следовать громкости macOS", isOn: field(\.followSystemVolume))
                .help("Клавиши громкости и выключение звука macOS действуют на оба выхода.")
            if controller.profile.followSystemVolume, controller.phase == .running {
                Text(systemVolumeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .controlSize(.regular)
        .disabled(!controller.pairAvailable)
    }

    private var systemVolumeDescription: String {
        guard let volume = controller.systemVolume else {
            return String(localized: "Системный выход не сообщает громкость.")
        }
        if volume.muted || volume.gain == 0 { return String(localized: "Звук macOS выключен.") }
        guard let scalar = volume.scalar else { return String(localized: "Связь с громкостью macOS активна.") }
        return String(localized: "Громкость macOS · \(Int((scalar * 100).rounded()))%")
    }

    private func outputLevel(_ label: LocalizedStringKey, level: Binding<Double>, mute: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            slider(label, value: level, range: 0...100, step: 1, unit: "%")
            Button {
                mute.wrappedValue.toggle()
            } label: {
                Image(systemName: mute.wrappedValue ? "speaker.slash.fill" : "speaker.wave.2")
                    .frame(width: 20)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(mute.wrappedValue ? Color.orange : Color.secondary)
            .accessibilityLabel(label)
            .accessibilityValue(mute.wrappedValue ? Text("Звук выключен") : Text("Звук включён"))
        }
    }

    private var bass: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Низкие частоты колонки", icon: "waveform.path")
            slider("Срез", value: field(\.cutoff), range: Profile.cutoffRange, step: 5, unit: String(localized: "Гц"))
            slider("Усиление", value: field(\.bassBoost), range: 0...6, step: 1, unit: String(localized: "дБ"))
            HStack(spacing: 18) {
                Toggle("Моно", isOn: field(\.mono))
                    .help("Смешивает левый и правый каналы внешней колонки.")
                Toggle("Защита ниже 35 Гц", isOn: field(\.subsonic))
                    .help("Ослабляет самые низкие частоты на внешней колонке.")
            }
            HStack {
                Button("Срез по умолчанию") { controller.resetBassCutoff() }
                    .disabled(controller.profile.cutoff == Profile.defaultCutoff)
                Spacer()
                Button(controller.testing ? String(localized: "Остановить тест") : String(localized: "Проверить бас")) {
                    controller.toggleTest()
                }
                .disabled(controller.phase != .running || controller.calibrating)
            }
        }
        .font(.callout)
        .controlSize(.regular)
        .disabled(!controller.pairAvailable)
    }

    private var sync: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Синхронизация", icon: "metronome")
            Button(controller.calibrating
                   ? String(localized: "Остановить автосинхронизацию")
                   : String(localized: "Автосинхронизация…"), action: controller.toggleAutoCalibration)
                .disabled(controller.phase != .running)
                .help("Измеряет задержку между выходами встроенным микрофоном MacBook.")
            if let notice = controller.calibrationNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            delayControl
                .disabled(controller.calibrating)
            Text(delayDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(controller.testing ? String(localized: "Остановить тест") : String(localized: "Тестовый звук")) {
                    controller.toggleTest()
                }
                    .disabled(controller.phase != .running)
                Button("Сбросить") { controller.resetDelay() }
                    .disabled(controller.profile.delay == 0)
            }
            .disabled(controller.calibrating)
        }
        .font(.callout)
        .controlSize(.regular)
        .disabled(!controller.pairAvailable)
    }

    private var delayControl: some View {
        let delay = controller.profile.delay
        let range = Profile.delayRange
        return HStack(spacing: 8) {
            Text("Коррекция").frame(width: outputLabelWidth, alignment: .leading)
            Slider(value: steppedValue(field(\.delay), in: range, step: 1), in: range) { Text("Коррекция") }
                .labelsHidden()
                .accessibilityValue("\(Int(delay)) мс")
            HStack(spacing: 4) {
                Button {
                    controller.update(\.delay, controller.profile.delay - 1)
                } label: {
                    Image(systemName: "minus").frame(width: 12)
                }
                .help("Уменьшить коррекцию на 1 мс")
                .accessibilityLabel("Уменьшить коррекцию на 1 мс")
                .disabled(delay <= range.lowerBound)
                Text("\(Int(delay)) мс")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 72)
                    .accessibilityHidden(true)
                Button {
                    controller.update(\.delay, controller.profile.delay + 1)
                } label: {
                    Image(systemName: "plus").frame(width: 12)
                }
                .help("Увеличить коррекцию на 1 мс")
                .accessibilityLabel("Увеличить коррекцию на 1 мс")
                .disabled(delay >= range.upperBound)
            }
        }
    }

    private var delayDescription: String {
        if controller.unstable { return String(localized: "Нестабильная задержка") }
        if controller.reviewCalibration { return String(localized: "Проверьте коррекцию после переподключения.") }
        if controller.profile.delay > 0 { return String(localized: "Ручная коррекция задерживает основной выход.") }
        if controller.profile.delay < 0 { return String(localized: "Ручная коррекция задерживает внешнюю колонку.") }
        return String(localized: "Если Bluetooth-колонка запаздывает, сдвиньте ползунок вправо.")
    }

    private var details: some View {
        DisclosureGroup("Диагностика") {
            VStack(alignment: .leading, spacing: 8) {
                if controller.captureRate > 0 {
                    Text("Захват: \(Int(controller.captureRate)) Гц")
                }
                ForEach(Array(controller.diagnostics.enumerated()), id: \.offset) { index, stats in
                    let name = index == 0 ? String(localized: "Основной") : String(localized: "Дополнительный")
                    Text("\(name): пропуски \(stats.underruns), переполнения \(stats.overruns)")
                    Text("Буфер \(stats.queuedFrames) кадров · коррекция частоты \(stats.driftPPM) ppm")
                        .foregroundStyle(.secondary)
                    Text(outputPeak(stats.peak))
                        .foregroundStyle(.secondary)
                }
                ForEach([controller.primary, controller.external].compactMap { $0 }) { device in
                    Text(device.name).fontWeight(.medium)
                    Text("\(Int(device.rate)) Гц · \(device.channels) кан.")
                    Text(device.uid).textSelection(.enabled).foregroundStyle(.secondary)
                    if !device.formats.isEmpty {
                        Text(device.formats.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        }
    }

    private func heading(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func outputPeak(_ peak: Float) -> String {
        guard peak > 0 else { return String(localized: "Выходной PCM: тишина") }
        let db = Int((20 * log10(Double(peak))).rounded())
        return String(localized: "Выходной PCM: \(db) dBFS")
    }

    private func slider(_ label: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double, unit: String) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: outputLabelWidth, alignment: .leading)
            Slider(value: steppedValue(value, in: range, step: step), in: range) { Text(label) }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: "\(Int(value.wrappedValue)) \(unit)"))
            Text(verbatim: "\(Int(value.wrappedValue)) \(unit)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 63, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func steppedValue(_ value: Binding<Double>, in range: ClosedRange<Double>,
                              step: Double) -> Binding<Double> {
        // Keep the native slider track free of tick marks while preserving the setting's step.
        Binding(get: { value.wrappedValue }, set: { position in
            let steps = ((position - range.lowerBound) / step).rounded()
            let snapped = min(range.upperBound, range.lowerBound + steps * step)
            if snapped != value.wrappedValue {
                value.wrappedValue = snapped
            }
        })
    }

    private func field<Value>(_ path: WritableKeyPath<Profile, Value>) -> Binding<Value> {
        Binding(get: { controller.profile[keyPath: path] }, set: { controller.update(path, $0) })
    }
}
