// File loader, default config seeding, and parent-directory DispatchSource hot-reload.

import Foundation

@MainActor
final class ConfigStore {
    let configURL: URL
    private(set) var currentConfig: AppConfig
    private(set) var lastError: String?
    private(set) var lastWarning: String?

    var onChange: ((AppConfig) -> Void)?
    var onErrorStateChange: ((String?) -> Void)?
    var onWarningStateChange: ((String?) -> Void)?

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
            let warning = Self.validateConfig(decoded)
            if let warning {
                fputs("ConfigStore warning: \(warning)\n", stderr)
            }
            currentConfig = decoded
            setError(nil)
            setWarning(warning)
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

    func toggleNativeAppRule(bundleId: String) {
        guard let updated = currentConfig.withToggledNativeRule(for: bundleId) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(updated)
            try data.write(to: configURL, options: .atomic)
            lastRawData = data
            currentConfig = updated
            setError(nil)
            setWarning(Self.validateConfig(updated))
            onChange?(updated)
        } catch {
            let summary = "Failed to save config: \(error.localizedDescription)"
            fputs("ConfigStore save error: \(error)\n", stderr)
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

        if let bundledURL = Bundle.main.url(forResource: "default-config", withExtension: "json") {
            do {
                let data = try Data(contentsOf: bundledURL)
                try data.write(to: configURL, options: .atomic)
                return
            } catch {
                fputs("ConfigStore failed to copy bundled default config: \(error)\n", stderr)
            }
        }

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

    private func setWarning(_ message: String?) {
        guard lastWarning != message else { return }
        lastWarning = message
        onWarningStateChange?(message)
    }

    private static let validModifiers: Set<String> = [
        "option", "alt", "control", "ctrl", "command", "cmd", "shift", "fn", "function"
    ]

    private static func validateConfig(_ config: AppConfig) -> String? {
        var warnings: [String] = []
        if config.states.isEmpty {
            warnings.append("states array is empty")
        }
        let stateIds = Set(config.states.map(\.id))
        if !stateIds.contains(config.defaultState) {
            warnings.append("defaultState '\(config.defaultState)' does not exist")
        }
        for rule in config.triggers?.appRules ?? [] where !stateIds.contains(rule.state) {
            warnings.append("appRule references unknown state '\(rule.state)'")
        }
        for peek in config.triggers?.modifierPeeks ?? [] {
            if !stateIds.contains(peek.state) {
                warnings.append("modifierPeek references unknown state '\(peek.state)'")
            }
            if !validModifiers.contains(peek.modifier.lowercased()) {
                warnings.append("unknown modifier '\(peek.modifier)'")
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "; ")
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
