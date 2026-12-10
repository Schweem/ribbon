import AppKit
import CoreAudio
import Foundation

@MainActor
enum Pass7Tests {
    static func run(repoRoot: URL) throws {
        testAudioDeviceHelpers()
        testPomodoroEngineAndService()
        testNowPlayingHelpers()
        testAppDockModel()
        try testCatalogAndDefaultConfigParity(repoRoot: repoRoot)
        try testExampleScripts(repoRoot: repoRoot)
    }

    private static func testAudioDeviceHelpers() {
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeBuiltIn) == .builtIn,
            "builtIn transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeBluetooth) == .bluetooth,
            "bluetooth transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth,
            "bluetoothLE transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeUSB) == .usb,
            "USB transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeHDMI) == .hdmi,
            "HDMI transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeDisplayPort) == .displayPort,
            "DisplayPort transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeAirPlay) == .airPlay,
            "AirPlay transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeAggregate) == .aggregate,
            "Aggregate transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: kAudioDeviceTransportTypeVirtual) == .virtual,
            "Virtual transport maps correctly"
        )
        TestRunner.check(
            AudioDeviceService.transportKind(from: 0xDEAD_BEEF) == .unknown,
            "unknown transport maps to .unknown"
        )

        let speakers = AudioOutputDevice(id: 1, uid: "built-in", name: "MacBook Pro Speakers", transport: .builtIn)
        let wiredPhones = AudioOutputDevice(id: 2, uid: "jack", name: "External Headphones", transport: .builtIn)
        let airpods = AudioOutputDevice(id: 3, uid: "ap", name: "Alex's AirPods Pro", transport: .bluetooth)
        let airpodsMax = AudioOutputDevice(id: 4, uid: "apm", name: "AirPods Max", transport: .bluetooth)
        let btPhones = AudioOutputDevice(id: 5, uid: "bt", name: "WH-1000XM5", transport: .bluetooth)
        let usbDac = AudioOutputDevice(id: 6, uid: "usb", name: "Schiit Modi", transport: .usb)
        let monitor = AudioOutputDevice(id: 7, uid: "dp", name: "Studio Display", transport: .displayPort)
        let homepod = AudioOutputDevice(id: 8, uid: "ap2", name: "Living Room", transport: .airPlay)
        let virtualDev = AudioOutputDevice(id: 9, uid: "v", name: "BlackHole 2ch", transport: .virtual)

        TestRunner.check(AudioDeviceService.symbolName(for: speakers) == "laptopcomputer", "built-in speakers symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: wiredPhones) == "headphones", "built-in headphones symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: airpods) == "airpodspro", "AirPods Pro symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: airpodsMax) == "airpodsmax", "AirPods Max symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: btPhones) == "headphones", "generic BT headphones symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: usbDac) == "cable.connector", "USB symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: monitor) == "display", "DisplayPort symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: homepod) == "airplayaudio", "AirPlay symbol")
        TestRunner.check(AudioDeviceService.symbolName(for: virtualDev) == "hifispeaker.fill", "virtual device symbol")

        TestRunner.check(AudioDeviceService.shortDeviceName("MacBook Pro Speakers") == "Speakers", "shortens MacBook Pro Speakers")
        TestRunner.check(AudioDeviceService.shortDeviceName("External Headphones") == "Headphones", "shortens External Headphones")
        TestRunner.check(AudioDeviceService.shortDeviceName("  AirPods Pro  ") == "AirPods Pro", "trims AirPods Pro")
        TestRunner.check(AudioDeviceService.shortDeviceName("Alex's AirPods Pro") == "AirPods Pro", "strips ASCII possessive prefix")
        TestRunner.check(AudioDeviceService.shortDeviceName("Alex’s AirPods Max") == "AirPods Max", "strips curly possessive prefix")
        TestRunner.check(AudioDeviceService.shortDeviceName("John’s MacBook Pro Speakers") == "Speakers", "strips possessive and hardware prefix")

        let list = [speakers, airpods, usbDac, virtualDev]
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(currentID: speakers.id, devices: list)?.id == airpods.id,
            "cycles to next device"
        )
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(currentID: virtualDev.id, devices: list)?.id == speakers.id,
            "wraps around to first device"
        )
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(
                currentID: usbDac.id,
                devices: list,
                excludeNames: ["blackhole"]
            )?.id == speakers.id,
            "skips excluded virtual device case-insensitively"
        )
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(currentID: speakers.id, devices: [speakers]) == nil,
            "single current device returns nil"
        )
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(currentID: 999, devices: [speakers])?.id == speakers.id,
            "sole eligible device returned when currentID is not eligible"
        )
        TestRunner.check(
            AudioDeviceService.nextOutputDevice(currentID: 1, devices: []) == nil,
            "empty device list returns nil"
        )
    }

    private static func testPomodoroEngineAndService() {
        let cfg = PomodoroConfig(
            workSeconds: 10,
            shortBreakSeconds: 4,
            longBreakSeconds: 8,
            sessionsBeforeLongBreak: 2
        )
        var engine = PomodoroEngine(config: cfg)

        TestRunner.check(engine.snapshot.phase == .idle, "starts idle")
        TestRunner.check(engine.snapshot.formattedTime == "00:10", "idle formattedTime")
        TestRunner.check(engine.snapshot.progress == 0, "idle progress is 0")
        TestRunner.check(!engine.isTicking, "not ticking while idle")
        TestRunner.check(engine.tick(elapsedSeconds: 5) == nil, "tick while idle is no-op")

        engine.startOrToggle()
        TestRunner.check(engine.snapshot.phase == .work && !engine.snapshot.isPaused, "starts work running")
        TestRunner.check(engine.isTicking, "ticking during running work")

        TestRunner.check(engine.tick(elapsedSeconds: 5) == nil, "halfway tick doesn't finish")
        TestRunner.check(engine.snapshot.remainingSeconds == 5, "remaining seconds decremented")
        TestRunner.check(abs(engine.snapshot.progress - 0.5) < 0.001, "progress is 0.5")

        // Pause & resume
        engine.startOrToggle()
        TestRunner.check(engine.snapshot.isPaused && !engine.isTicking, "pause stops ticking")
        TestRunner.check(engine.tick(elapsedSeconds: 5) == nil, "tick while paused is no-op")
        TestRunner.check(engine.snapshot.remainingSeconds == 5, "remaining unchanged while paused")
        engine.startOrToggle()
        TestRunner.check(!engine.snapshot.isPaused && engine.isTicking, "resume restarts ticking")

        // Config update while active should not clobber running countdown
        engine.updateConfig(PomodoroConfig(workSeconds: 20, shortBreakSeconds: 4, longBreakSeconds: 8, sessionsBeforeLongBreak: 2))
        TestRunner.check(engine.snapshot.remainingSeconds == 5, "updateConfig preserves active countdown")
        engine.updateConfig(cfg)

        // Complete 1st work session -> paused shortBreak
        let finished1 = engine.tick(elapsedSeconds: 5)
        TestRunner.check(finished1 == .work, "1st work session completes")
        TestRunner.check(engine.snapshot.completedWorkSessions == 1, "completedWorkSessions == 1")
        TestRunner.check(engine.snapshot.phase == .shortBreak, "transitions to shortBreak")
        TestRunner.check(engine.snapshot.isPaused, "next phase starts paused")
        TestRunner.check(engine.snapshot.remainingSeconds == 4, "shortBreak duration loaded")

        // Resume & finish short break -> paused work
        engine.startOrToggle()
        let finishedBreak = engine.tick(elapsedSeconds: 4)
        TestRunner.check(finishedBreak == .shortBreak, "shortBreak completes")
        TestRunner.check(engine.snapshot.phase == .work && engine.snapshot.isPaused, "returns to paused work")

        // Complete 2nd work session -> paused longBreak
        engine.startOrToggle()
        let finished2 = engine.tick(elapsedSeconds: 10)
        TestRunner.check(finished2 == .work, "2nd work session completes")
        TestRunner.check(engine.snapshot.completedWorkSessions == 2, "completedWorkSessions == 2")
        TestRunner.check(engine.snapshot.phase == .longBreak, "transitions to longBreak on Nth session")
        TestRunner.check(engine.snapshot.remainingSeconds == 8, "longBreak duration loaded")

        // skipPhase transitions cleanly and starts running
        engine.skipPhase()
        TestRunner.check(engine.snapshot.phase == .work && !engine.snapshot.isPaused, "skipPhase from break starts work running")
        engine.skipPhase()
        TestRunner.check(engine.snapshot.phase == .shortBreak && !engine.snapshot.isPaused, "skipPhase from work starts break running")

        // reset returns to idle
        engine.reset()
        TestRunner.check(engine.snapshot.phase == .idle, "reset returns to idle")
        TestRunner.check(engine.snapshot.completedWorkSessions == 0, "reset clears completedWorkSessions")
        TestRunner.check(engine.snapshot.remainingSeconds == 10, "reset restores work duration")

        // Service timer hygiene: zero timers when idle or paused
        let service = PomodoroService()
        TestRunner.check(!service.isTimerRunning, "service has no timer when idle")
        service.startOrToggle()
        TestRunner.check(service.isTimerRunning, "service starts timer when running")
        service.startOrToggle()
        TestRunner.check(!service.isTimerRunning, "service invalidates timer when paused")
        service.startOrToggle()
        TestRunner.check(service.isTimerRunning, "service restarts timer on resume")
        service.reset()
        TestRunner.check(!service.isTimerRunning, "service invalidates timer on reset")
    }

    private static func testNowPlayingHelpers() {
        let track = NowPlayingInfo(
            title: "Midnight City",
            artist: "M83",
            appName: "Spotify",
            isPlaying: true
        )
        TestRunner.check(
            NowPlayingService.formatDisplayText(track, showArtist: true, maxChars: 40) == "Midnight City — M83",
            "formats title and artist"
        )
        TestRunner.check(
            NowPlayingService.formatDisplayText(track, showArtist: false, maxChars: 40) == "Midnight City",
            "omits artist when showArtist is false"
        )
        let truncated = NowPlayingService.formatDisplayText(track, showArtist: true, maxChars: 12)
        TestRunner.check(truncated.hasSuffix("…") && truncated.count <= 12, "truncates with ellipsis within maxChars")

        let noArtist = NowPlayingInfo(title: "Solo Track", artist: nil, appName: "Music", isPlaying: false)
        TestRunner.check(
            NowPlayingService.formatDisplayText(noArtist, showArtist: true) == "Solo Track",
            "handles nil artist cleanly"
        )

        let parsedPlaying = NowPlayingService.parseAppleScriptResponse("playing\u{1F}Time\u{1F}Hans Zimmer\n", appName: "Music")
        TestRunner.check(
            parsedPlaying == NowPlayingInfo(title: "Time", artist: "Hans Zimmer", appName: "Music", isPlaying: true),
            "parses playing AppleScript response"
        )

        let parsedPaused = NowPlayingService.parseAppleScriptResponse("paused\u{1F}Intro\u{1F}", appName: "Spotify")
        TestRunner.check(
            parsedPaused == NowPlayingInfo(title: "Intro", artist: nil, appName: "Spotify", isPlaying: false),
            "parses paused AppleScript response with empty artist"
        )

        TestRunner.check(
            NowPlayingService.parseAppleScriptResponse("stopped\u{1F}Song\u{1F}Artist", appName: "Music") == nil,
            "stopped state returns nil"
        )
        TestRunner.check(
            NowPlayingService.parseAppleScriptResponse("playing\u{1F}   \u{1F}Artist", appName: "Music") == nil,
            "blank title returns nil"
        )
        TestRunner.check(
            NowPlayingService.parseAppleScriptResponse("malformed", appName: "Music") == nil,
            "malformed response returns nil"
        )
        TestRunner.check(
            NowPlayingService.isAutomationDeniedError("execution error: Not authorized to send Apple events to Spotify. (-1743)"),
            "detects -1743 Automation denial"
        )
    }

    private static func testAppDockModel() {
        TestRunner.check(
            AppDockModel.parseBundleList(.string("com.apple.Safari, com.apple.Terminal , ")) == ["com.apple.Safari", "com.apple.Terminal"],
            "parses comma-separated bundle list"
        )
        TestRunner.check(
            AppDockModel.parseBundleList(.array([.string("a.b"), .string("  c.d  "), .string("")])) == ["a.b", "c.d"],
            "parses JSON array bundle list"
        )
        TestRunner.check(AppDockModel.parseBundleList(nil).isEmpty, "nil bundle list returns empty")

        let safari = AppDockEntry(bundleId: "com.apple.Safari", name: "Safari", isRunning: true, isActive: false)
        let terminal = AppDockEntry(bundleId: "com.apple.Terminal", name: "Terminal", isRunning: true, isActive: true)
        let notes = AppDockEntry(bundleId: "com.apple.Notes", name: "Notes", isRunning: true, isActive: false)
        let finder = AppDockEntry(bundleId: "com.apple.finder", name: "Finder", isRunning: true, isActive: false)
        let running = [safari, terminal, notes, finder]

        // Running mode sorted by MRU
        let mruSelected = AppDockModel.selectEntries(
            mode: .running,
            pinnedBundleIds: [],
            runningApps: running,
            mruOrder: ["com.apple.Terminal", "com.apple.Notes"],
            excludeBundleIds: ["com.apple.finder"],
            maxApps: 6
        )
        TestRunner.check(
            mruSelected.map(\.bundleId) == ["com.apple.Terminal", "com.apple.Notes", "com.apple.Safari"],
            "running mode sorts by MRU, falls back to input order, and excludes excluded IDs"
        )

        // Pinned mode preserves order & merges running status
        let pinnedSelected = AppDockModel.selectEntries(
            mode: .pinned,
            pinnedBundleIds: ["com.example.Closed", "com.apple.Safari", "com.apple.Safari"],
            runningApps: running,
            mruOrder: [],
            excludeBundleIds: [],
            maxApps: 6
        )
        TestRunner.check(
            pinnedSelected.map(\.bundleId) == ["com.example.Closed", "com.apple.Safari"],
            "pinned mode deduplicates and preserves pinned order"
        )
        TestRunner.check(!pinnedSelected[0].isRunning && pinnedSelected[1].isRunning, "pinned mode reflects running state")

        // pinnedAndRunning merges without duplicates and caps at maxApps
        let hybrid = AppDockModel.selectEntries(
            mode: .pinnedAndRunning,
            pinnedBundleIds: ["com.example.Closed", "com.apple.Safari"],
            runningApps: running,
            mruOrder: ["com.apple.Terminal"],
            excludeBundleIds: ["com.apple.finder"],
            maxApps: 3
        )
        TestRunner.check(
            hybrid.map(\.bundleId) == ["com.example.Closed", "com.apple.Safari", "com.apple.Terminal"],
            "pinnedAndRunning combines pinned then MRU running and caps at maxApps"
        )
    }

    private static func testCatalogAndDefaultConfigParity(repoRoot: URL) throws {
        try TestRunner.withTempDir { tempDir in
            let ctx = TestRunner.makeTestWidgetContext(root: tempDir)
            let registry = WidgetRegistry()
            StockWidgets.registerAll(in: registry)

            let expectedNewTypes = ["audioOutput", "micMute", "nowPlaying", "pomodoro", "appDock"]
            for type in expectedNewTypes {
                guard let descriptor = WidgetCatalog.descriptor(for: type) else {
                    TestRunner.check(false, "WidgetCatalog missing descriptor for \(type)")
                    return
                }
                let widget = registry.make(for: descriptor.defaultItem, context: ctx)
                TestRunner.check(widget != nil, "WidgetRegistry builds \(type)")
                TestRunner.check(!(widget is StaticWidget), "\(type) does not fall back to StaticWidget")
                widget?.mount()
                TestRunner.spinMainRunLoop(maxSeconds: 0.05) { false }
                widget?.unmount()
            }

            let defaultConfigURL = repoRoot.appendingPathComponent("config/default-config.json")
            let raw = try Data(contentsOf: defaultConfigURL)
            let diskConfig = try JSONDecoder().decode(AppConfig.self, from: raw)
            TestRunner.check(diskConfig == AppConfig.default, "config/default-config.json mirrors AppConfig.default")

            let controls = diskConfig.state(for: "controls")
            TestRunner.check(controls?.name == "Quick Tools", "controls state renamed to Quick Tools")
            let controlTypes = controls?.resolvedItems.map(\.type) ?? []
            TestRunner.check(controlTypes.contains("audioOutput"), "controls includes audioOutput")
            TestRunner.check(controlTypes.contains("micMute"), "controls includes micMute")
            TestRunner.check(controlTypes.contains("pomodoro"), "controls includes pomodoro")
            TestRunner.check(controlTypes.contains("nowPlaying"), "controls includes nowPlaying")
        }
    }

    private static func testExampleScripts(repoRoot: URL) throws {
        let gitScript = repoRoot.appendingPathComponent("examples/git-status.sh")
        let statsScript = repoRoot.appendingPathComponent("examples/system-stats.sh")

        // 1. git-status.sh inside repo
        let gitData = try runScript(gitScript, arguments: [repoRoot.path])
        let gitPayload = try JSONDecoder().decode(TelemetryPayload.self, from: gitData)
        TestRunner.check(gitPayload.symbol == "arrow.triangle.branch", "git-status emits branch symbol")
        TestRunner.check((gitPayload.label?.isEmpty == false), "git-status emits branch label")
        TestRunner.check((gitPayload.value?.isEmpty == false), "git-status emits status value")

        // 2. git-status.sh outside git repo (graceful fallback)
        try TestRunner.withTempDir { nonRepoDir in
            let fallbackData = try runScript(gitScript, arguments: [nonRepoDir.path])
            let fallbackPayload = try JSONDecoder().decode(TelemetryPayload.self, from: fallbackData)
            TestRunner.check(fallbackPayload.value == "—", "git-status emits placeholder outside git repo")
        }

        // 3. system-stats.sh multi-segment JSON
        let statsData = try runScript(statsScript, arguments: [])
        let statsPayload = try JSONDecoder().decode(TelemetryPayload.self, from: statsData)
        TestRunner.check(statsPayload.symbol == "cpu", "system-stats emits cpu symbol")
        TestRunner.check(statsPayload.segments?.count == 2, "system-stats emits CPU and RAM segments")
        if let segs = statsPayload.segments, segs.count == 2 {
            TestRunner.check(segs[0].label == "CPU" && segs[0].progress != nil, "first segment is CPU with progress")
            TestRunner.check(segs[1].label == "RAM" && segs[1].progress != nil, "second segment is RAM with progress")
        }
    }

    private static func runScript(_ url: URL, arguments: [String]) throws -> Data {
        let proc = Process()
        proc.executableURL = url
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        TestRunner.check(proc.terminationStatus == 0, "\(url.lastPathComponent) exited cleanly")
        return data
    }
}
