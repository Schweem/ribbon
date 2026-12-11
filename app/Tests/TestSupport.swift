import AppKit
import Foundation

@MainActor
enum TestRunner {
    static func check(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        if !condition() {
            fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
            exit(1)
        }
    }

    static func spinMainRunLoop(maxSeconds: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while !condition() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    static func withTempDir(_ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("ribbon-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        try body(tempDir)
    }

    static func makeTestWidgetContext(root: URL) -> WidgetContext {
        let configURL = root.appendingPathComponent("ctx-config-\(UUID().uuidString).json")
        let store = ConfigStore(configURL: configURL)
        let sm = StateManager(config: .default)
        let actions = ActionRunner()
        let host = TouchBarHost(configStore: store, stateManager: sm, actions: actions)
        return WidgetContext(
            host: host,
            stateManager: sm,
            configStore: store,
            actions: actions,
            volume: VolumeService(),
            audioDevices: host.audioDeviceService,
            pomodoro: host.pomodoroService,
            nowPlaying: host.nowPlayingService,
            brightness: BrightnessService(),
            kbBrightness: KeyboardBrightnessService(),
            ipcTelemetry: host.ipcTelemetry,
            theme: ResolvedTheme(.default)
        )
    }
}
