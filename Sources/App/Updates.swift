import AppKit
import CryptoKit
import SwiftUI

struct AppUpdate {
    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let digest: String?
            let size: Int
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    static let releases = URL(string: "https://github.com/isemenuha/SemAudioExtender/releases")!
    private static let endpoint = URL(string: "https://api.github.com/repos/isemenuha/SemAudioExtender/releases/latest")!
    private static let session = URLSession(configuration: .ephemeral)
    let version: String
    private let name: String
    private let digest: String
    private let size: Int

    static func latest(after current: String) async throws -> AppUpdate? {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("SemAudioExtender", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try parse(data, after: current)
    }

    static func parse(_ data: Data, after current: String) throws -> AppUpdate? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        let version = String(release.tag_name.dropFirst())
        guard release.tag_name.hasPrefix("v"),
              version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil else {
            throw URLError(.cannotParseResponse)
        }
        guard version.compare(current, options: .numeric) == .orderedDescending else { return nil }
        let name = "SemAudioExtender-\(version).dmg"
        guard let asset = release.assets.first(where: { $0.name == name }),
              let digest = asset.digest, digest.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil,
              asset.size > 0 else { throw URLError(.cannotParseResponse) }
        return AppUpdate(version: version, name: name, digest: digest, size: asset.size)
    }

    func download() async throws -> URL {
        let url = Self.releases.appending(path: "download/v\(version)/\(name)")
        let (file, response) = try await Self.session.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https" else { throw URLError(.badServerResponse) }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == size, "sha256:" + SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw URLError(.cannotDecodeContentData)
        }
        let directory = URL.cachesDirectory.appending(path: "SemAudioExtender/Updates")
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appending(path: name)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: file)
        } else {
            try manager.moveItem(at: file, to: destination)
        }
        return destination
    }
}

@MainActor
final class UpdateController: ObservableObject {
    enum Status {
        case idle, checking, current, checkFailed, openFailed
        case available(AppUpdate), downloading, failed(AppUpdate), ready(URL)
    }

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    @Published private(set) var status = Status.idle
    @Published var automatic = UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "automaticUpdates")
            schedule()
        }
    }
    private var timer: Task<Void, Never>?

    func schedule() {
        timer?.cancel()
        guard automatic else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
                let remaining = 86400 + last.timeIntervalSinceNow
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(min(remaining, 86400)))
                }
                guard !Task.isCancelled else { return }
                self?.check()
                try? await Task.sleep(for: .seconds(86400))
            }
        }
    }

    func check() {
        switch status {
        case .downloading, .ready, .checking: return
        default: break
        }
        let previous = status
        status = .checking
        Task {
            do {
                let update = try await AppUpdate.latest(after: version)
                // Recheck on next launch if the user hasn't installed the available version.
                UserDefaults.standard.set(update == nil ? Date() : nil, forKey: "lastUpdateCheck")
                status = update.map(Status.available) ?? .current
            } catch {
                switch previous {
                case .available, .failed: status = previous
                default: status = .checkFailed
                }
            }
        }
    }

    func download(_ update: AppUpdate) {
        status = .downloading
        Task {
            do {
                status = .ready(try await update.download())
            } catch {
                status = .failed(update)
            }
        }
    }

    func open(_ file: URL) {
        guard NSWorkspace.shared.open(file) else {
            status = .openFailed
            return
        }
        NSApplication.shared.terminate(nil)
    }
}

struct UpdatePanel: View {
    @ObservedObject var updates: UpdateController
    let settings: Bool

    var body: some View {
        Group {
            if settings {
                Toggle("Проверять обновления ежедневно", isOn: $updates.automatic)
                Text(verbatim: "SemAudioExtender \(updates.version)").foregroundStyle(.secondary)
            }
            switch updates.status {
            case .available(let update):
                HStack(spacing: 8) {
                    Text("Доступна версия \(update.version)")
                    Button("Скачать DMG") { updates.download(update) }
                        .accessibilityLabel("Скачать обновление \(update.version)")
                }
                approvalHint
            case .downloading:
                Text("Загрузка и проверка DMG…")
            case .failed(let update):
                Text("Не удалось загрузить или проверить DMG.")
                Button("Скачать обновление \(update.version)") { updates.download(update) }
                Button("Проверить обновления") { updates.check() }
                Link("Релизы на GitHub", destination: AppUpdate.releases)
            case .ready(let file):
                Text("Перетащите приложение в «Программы», выберите «Заменить» и запустите его снова.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                approvalHint
                Button("Выйти и открыть DMG") { updates.open(file) }
            case .openFailed:
                Text("Не удалось открыть DMG.")
                Button("Проверить обновления") { updates.check() }
                Link("Релизы на GitHub", destination: AppUpdate.releases)
            case .checking:
                if settings { Text("Проверка обновлений…") }
            case .idle, .current, .checkFailed:
                if settings {
                    Button("Проверить обновления") { updates.check() }
                    if case .current = updates.status { Text("Установлена последняя версия.") }
                    if case .checkFailed = updates.status {
                        Text("Не удалось проверить обновления.")
                        Link("Релизы на GitHub", destination: AppUpdate.releases)
                    }
                }
            }
        }
        .font(.callout)
    }

    private var approvalHint: some View {
        Text("Если после обновления macOS снова блокирует запуск, откройте «Системные настройки» → «Конфиденциальность и безопасность» и нажмите «Все равно открыть».")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}
