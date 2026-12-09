// File loader, default config seeding, and parent-directory DispatchSource hot-reload.

import Foundation

@MainActor
final class ConfigStore {
    let configURL: URL
    private(set) var currentConfig: AppConfig
    private(set) var lastError: String?

    var onChange: ((AppConfig) -> Void)?
    var onErrorStateChange: ((String?) -> Void)?

    private var lastRawData: Data?
    private var dirFD: Int32 = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var debounceWork: DispatchWorkItem?

    init(configURL: URL? = nil) {
        if let configURL {
            self.configURL = configURL
        } else if let envPath = ProcessInfo.processInfo.environment["TBC_CONFIG"], !envPath.isEmpty {
            let expanded = (envPath as NSString).expandingTildeInPath
            self.configURL = URL(fileURLWithPath: expanded)
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.configURL = home
                .appendingPathComponent(".config", isDirectory: true)
                .appendingPathComponent("touchbar-canvas", isDirectory: true)
                .appendingPathComponent("config.json", isDirectory: false)
        }

        self.currentConfig = .default
    }

    deinit {
        dirSource?.cancel()
    }

    func start() {
        seedDefaultIfNeeded()
        loadInitial()
        startWatchingDirectory()
    }

    func reload(force: Bool = false) {
        guard let data = try? Data(contentsOf: configURL) else {
            let msg = "Unable to read config at \(configURL.path)"
            fputs("ConfigStore error: \(msg)\n", stderr)
            setError(msg)
            return
        }

        if !force, let lastRawData, lastRawData == data {
            return
        }
        lastRawData = data

        do {
            let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
            currentConfig = decoded
            setError(nil)
            onChange?(decoded)
        } catch let error as DecodingError {
            let summary = Self.formatDecodingError(error)
            fputs("ConfigStore decode error: \(error)\n", stderr)
            setError(summary)
        } catch {
            let summary = error.localizedDescription
            fputs("ConfigStore error: \(error)\n", stderr)
            setError(summary)
        }
    }

    private func seedDefaultIfNeeded() {
        let fm = FileManager.default
        let dir = configURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                fputs("ConfigStore failed to create directory \(dir.path): \(error)\n", stderr)
                return
            }
        }

        guard !fm.fileExists(atPath: configURL.path) else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(AppConfig.default)
            try data.write(to: configURL, options: .atomic)
        } catch {
            fputs("ConfigStore failed to write default config: \(error)\n", stderr)
        }
    }

    private func loadInitial() {
        reload(force: true)
    }

    private func startWatchingDirectory() {
        let dirPath = configURL.deletingLastPathComponent().path
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else {
            fputs("ConfigStore failed to open directory for watching: \(dirPath)\n", stderr)
            return
        }
        dirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .attrib],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduleDebouncedReload()
            }
        }

        source.setCancelHandler { [fd] in
            close(fd)
        }

        dirSource = source
        source.resume()
    }

    private func scheduleDebouncedReload() {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.reload(force: false)
            }
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func setError(_ message: String?) {
        guard lastError != message else { return }
        lastError = message
        onErrorStateChange?(message)
    }

    private static func formatDecodingError(_ error: DecodingError) -> String {
        switch error {
        case .typeMismatch(_, let ctx),
             .valueNotFound(_, let ctx),
             .keyNotFound(_, let ctx),
             .dataCorrupted(let ctx):
            let path = ctx.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? ctx.debugDescription : "\(path): \(ctx.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }
}
