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
    private var watcher: FileWatcher?
    private var pendingSaveWork: DispatchWorkItem?
    private var pendingSaveConfig: AppConfig?
    private var pendingLiveApplyWork: DispatchWorkItem?
    private var lastLiveApplyTime: CFAbsoluteTime = 0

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

    func start() {
        seedDefaultIfNeeded()
        loadInitial()
        watcher = FileWatcher(url: configURL) { [weak self] in
            self?.reload(force: false)
        }
        watcher?.start()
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
        save(updated)
    }

    @discardableResult
    func save(_ updated: AppConfig) -> Bool {
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        pendingSaveConfig = nil
        pendingLiveApplyWork?.cancel()
        pendingLiveApplyWork = nil

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let dir = configURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let data = try encoder.encode(updated)
            try data.write(to: configURL, options: .atomic)
            lastRawData = data
            currentConfig = updated
            setError(nil)
            setWarning(Self.validateConfig(updated))
            lastLiveApplyTime = CFAbsoluteTimeGetCurrent()
            onChange?(updated)
            return true
        } catch {
            let summary = "Failed to save config: \(error.localizedDescription)"
            fputs("ConfigStore save error: \(error)\n", stderr)
            setError(summary)
            return false
        }
    }

    func applyAndScheduleSave(_ updated: AppConfig, debounceMs: Int = 200) {
        currentConfig = updated
        setWarning(Self.validateConfig(updated))

        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastLiveApplyTime
        pendingLiveApplyWork?.cancel()
        pendingLiveApplyWork = nil
        if elapsed >= 0.06 {
            lastLiveApplyTime = now
            onChange?(updated)
        } else {
            let remainingMs = max(10, Int(((0.06 - elapsed) * 1000).rounded()))
            let liveWork = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingLiveApplyWork = nil
                    self.lastLiveApplyTime = CFAbsoluteTimeGetCurrent()
                    self.onChange?(self.currentConfig)
                }
            }
            pendingLiveApplyWork = liveWork
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(remainingMs), execute: liveWork)
        }

        pendingSaveConfig = updated
        pendingSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let pending = self.pendingSaveConfig else { return }
                self.save(pending)
            }
        }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
    }

    func flushPendingSave() {
        pendingLiveApplyWork?.cancel()
        pendingLiveApplyWork = nil
        guard let pending = pendingSaveConfig else { return }
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        pendingSaveConfig = nil
        save(pending)
    }

    @discardableResult
    func resetToDefault() -> Bool {
        var defaultConfig: AppConfig = .default
        if let bundledURL = Bundle.main.url(forResource: "default-config", withExtension: "json"),
           let data = try? Data(contentsOf: bundledURL),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            defaultConfig = decoded
        }
        return save(defaultConfig)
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

    static func validateConfig(_ config: AppConfig) -> String? {
        var warnings: [String] = []
        if config.states.isEmpty {
            warnings.append("states array is empty")
        }
        var seenIds = Set<String>()
        for state in config.states {
            if !seenIds.insert(state.id).inserted {
                warnings.append("duplicate state id '\(state.id)'")
            }
        }
        let stateIds = seenIds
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
        for state in config.states {
            for item in state.resolvedItems {
                if item.type == "stateButton", let target = item.optionString("target"), !target.isEmpty,
                   !stateIds.contains(target) {
                    warnings.append("stateButton in '\(state.id)' targets unknown state '\(target)'")
                }
                for action in [item.onTap, item.onLongPress].compactMap({ $0 }) {
                    if action.action == "switchState", let target = action.state, !stateIds.contains(target) {
                        warnings.append("switchState in '\(state.id)' targets unknown state '\(target)'")
                    }
                    if action.action == "keystroke", let kc = action.keyCode, !(0...Int(UInt16.max)).contains(kc) {
                        warnings.append("keystroke in '\(state.id)' has invalid keyCode \(kc)")
                    }
                }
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
