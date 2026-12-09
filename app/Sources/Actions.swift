// ActionConfig execution engine supporting state switching, synthetic keys, media keys, apps, URLs, shell, and screen lock.

import AppKit
import Carbon.HIToolbox

@MainActor
final class ActionRunner {
    weak var stateManager: StateManager?
    weak var configStore: ConfigStore?

    private static let loginFramework = dlopen(
        "/System/Library/PrivateFrameworks/login.framework/login",
        RTLD_LAZY
    )

    func run(_ action: ActionConfig) {
        switch action.action {
        case "switchState":
            if let stateId = action.state {
                stateManager?.selectManual(stateId)
            }

        case "toggleNative":
            stateManager?.toggleNative()

        case "keystroke":
            if let keyCode = action.keyCode {
                guard (0...Int(UInt16.max)).contains(keyCode) else {
                    fputs("ActionRunner: invalid keyCode \(keyCode)\n", stderr)
                    return
                }
                let flags = Self.cgEventFlags(from: action.modifiers ?? [])
                SystemKeyPoster.postKeystroke(keyCode: CGKeyCode(keyCode), flags: flags)
            }

        case "mediaKey":
            if let key = action.key, let nxKey = Self.nxKeyCode(for: key) {
                SystemKeyPoster.postMediaKey(nxKey)
            }

        case "launchApp":
            if let app = action.app {
                Self.launchApp(app)
            }

        case "openURL":
            if let raw = action.url, let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }

        case "shell":
            if let command = action.command, !command.isEmpty {
                Self.runShell(command)
            }

        case "lockScreen":
            Self.lockScreen()

        case "reloadConfig":
            configStore?.reload(force: true)

        default:
            fputs("ActionRunner: unknown action '\(action.action)'\n", stderr)
        }
    }

    private static func cgEventFlags(from modifiers: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod.lowercased() {
            case "command", "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option", "alt": flags.insert(.maskAlternate)
            case "control", "ctrl": flags.insert(.maskControl)
            default: break
            }
        }
        return flags
    }

    private static func nxKeyCode(for name: String) -> Int32? {
        switch name {
        case "volUp": return SystemKeyPoster.nxSoundUp
        case "volDown": return SystemKeyPoster.nxSoundDown
        case "brightUp": return SystemKeyPoster.nxBrightnessUp
        case "brightDown": return SystemKeyPoster.nxBrightnessDown
        case "mute": return SystemKeyPoster.nxMute
        case "play": return SystemKeyPoster.nxPlay
        case "next": return SystemKeyPoster.nxNext
        case "prev": return SystemKeyPoster.nxPrev
        case "kbBrightUp": return SystemKeyPoster.nxKbBrightnessUp
        case "kbBrightDown": return SystemKeyPoster.nxKbBrightnessDown
        default: return nil
        }
    }

    private static func launchApp(_ target: String) {
        let ws = NSWorkspace.shared
        let expanded = (target as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") || expanded.hasSuffix(".app") {
            let fm = FileManager.default
            var resolvedPath = expanded
            if resolvedPath == "/System/Applications/Apps.app",
               !fm.fileExists(atPath: resolvedPath),
               fm.fileExists(atPath: "/System/Applications/Launchpad.app") {
                resolvedPath = "/System/Applications/Launchpad.app"
            }
            let url = URL(fileURLWithPath: resolvedPath)
            ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else if let url = ws.urlForApplication(withBundleIdentifier: target) {
            ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            fputs("ActionRunner: app not found '\(target)'\n", stderr)
        }
    }

    private static func runShell(_ command: String) {
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let components = currentPath.split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin"].filter { !components.contains($0) }
        if !extra.isEmpty {
            env["PATH"] = (extra + [currentPath]).joined(separator: ":")
        }

        DispatchQueue.global(qos: .userInitiated).async { [env] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.environment = env
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                fputs("ActionRunner shell error: \(error)\n", stderr)
            }
        }
    }

    private static func lockScreen() {
        if let sym = dlsym(loginFramework, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Void
            unsafeBitCast(sym, to: Fn.self)()
            return
        }
        // Fallback: Ctrl+Cmd+Q
        SystemKeyPoster.postKeystroke(keyCode: CGKeyCode(kVK_ANSI_Q), flags: [.maskControl, .maskCommand])
    }
}
