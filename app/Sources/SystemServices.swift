// System hardware services: CoreAudio VolumeService, DisplayServices BrightnessService,
// IOKit BatteryService, and synthetic SystemKeyPoster.

import AppKit
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio
import IOKit.ps

enum SystemKeyPoster {
    static let nxSoundUp: Int32 = 0
    static let nxSoundDown: Int32 = 1
    static let nxBrightnessUp: Int32 = 2
    static let nxBrightnessDown: Int32 = 3
    static let nxMute: Int32 = 7
    static let nxPlay: Int32 = 16
    static let nxNext: Int32 = 17
    static let nxPrev: Int32 = 18
    static let nxKbBrightnessUp: Int32 = 21
    static let nxKbBrightnessDown: Int32 = 22

    static func postKeystroke(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        if !flags.isEmpty {
            down.flags = flags
            up.flags = flags
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func postMediaKey(_ key: Int32) {
        postSystemDefinedKey(key, down: true)
        postSystemDefinedKey(key, down: false)
    }

    static func postSteppedFallback(
        delta: Float,
        accumulator: inout Float,
        upKey: Int32,
        downKey: Int32,
        step: Float = 0.0625
    ) {
        accumulator += delta
        while accumulator >= step {
            postMediaKey(upKey)
            accumulator -= step
        }
        while accumulator <= -step {
            postMediaKey(downKey)
            accumulator += step
        }
    }

    private static func postSystemDefinedKey(_ key: Int32, down: Bool) {
        let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
        let data1 = Int((key << 16) | (down ? 0xa00 : 0xb00))
        let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        )
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
}

struct VolumeState: Equatable {
    var volume: Float
    var isMuted: Bool
    var isSupported: Bool
}

@MainActor
final class VolumeService {
    private(set) var state = VolumeState(volume: 0.5, isMuted: false, isSupported: false)
    private var subscribers: [UUID: (VolumeState) -> Void] = [:]

    private var activeDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var devicePropertyListener: AudioObjectPropertyListenerBlock?
    private var isListening = false
    private var fallbackDeltaAccumulator: Float = 0

    func addSubscriber(_ id: UUID, handler: @escaping (VolumeState) -> Void) {
        let wasEmpty = subscribers.isEmpty
        subscribers[id] = handler
        if wasEmpty {
            startListening()
        }
        refresh()
        handler(state)
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopListening()
        }
    }

    func setVolume(_ value: Float) {
        let clamped = max(0, min(1, value))
        guard activeDeviceID != kAudioObjectUnknown else {
            refresh()
            return
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(activeDeviceID, &addr),
           AudioObjectIsPropertySettable(activeDeviceID, &addr, &settable) == noErr,
           settable.boolValue {
            var v = clamped
            let status = AudioObjectSetPropertyData(
                activeDeviceID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<Float32>.size),
                &v
            )
            if status == noErr {
                state.volume = clamped
                if clamped > 0.01 && state.isMuted {
                    var muteAddr = AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyMute,
                        mScope: kAudioDevicePropertyScopeOutput,
                        mElement: kAudioObjectPropertyElementMain
                    )
                    var muteSettable: DarwinBoolean = false
                    if AudioObjectHasProperty(activeDeviceID, &muteAddr),
                       AudioObjectIsPropertySettable(activeDeviceID, &muteAddr, &muteSettable) == noErr,
                       muteSettable.boolValue {
                        var unmuted: UInt32 = 0
                        if AudioObjectSetPropertyData(
                            activeDeviceID,
                            &muteAddr,
                            0,
                            nil,
                            UInt32(MemoryLayout<UInt32>.size),
                            &unmuted
                        ) == noErr {
                            state.isMuted = false
                        }
                    }
                }
                notifySubscribers()
                return
            }
        }

        // Fallback for devices without virtual main volume (e.g. certain USB DACs)
        SystemKeyPoster.postSteppedFallback(
            delta: clamped - state.volume,
            accumulator: &fallbackDeltaAccumulator,
            upKey: SystemKeyPoster.nxSoundUp,
            downKey: SystemKeyPoster.nxSoundDown
        )
        state.volume = clamped
        notifySubscribers()
    }

    func toggleMute() {
        guard activeDeviceID != kAudioObjectUnknown else {
            SystemKeyPoster.postMediaKey(SystemKeyPoster.nxMute)
            return
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(activeDeviceID, &addr),
           AudioObjectIsPropertySettable(activeDeviceID, &addr, &settable) == noErr,
           settable.boolValue {
            var muted: UInt32 = state.isMuted ? 0 : 1
            let status = AudioObjectSetPropertyData(
                activeDeviceID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &muted
            )
            if status == noErr {
                state.isMuted = (muted != 0)
                notifySubscribers()
                return
            }
        }

        SystemKeyPoster.postMediaKey(SystemKeyPoster.nxMute)
    }

    func refresh() {
        let devID = defaultOutputDeviceID()
        if devID != activeDeviceID {
            detachDeviceListeners()
            activeDeviceID = devID
            if isListening {
                attachDeviceListeners()
            }
        }

        guard activeDeviceID != kAudioObjectUnknown else {
            state = VolumeState(volume: 0, isMuted: false, isSupported: false)
            notifySubscribers()
            return
        }

        var vol: Float32 = state.volume
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let hasVol = AudioObjectHasProperty(activeDeviceID, &volAddr) &&
            AudioObjectGetPropertyData(activeDeviceID, &volAddr, 0, nil, &volSize, &vol) == noErr

        var muted: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let hasMute = AudioObjectHasProperty(activeDeviceID, &muteAddr) &&
            AudioObjectGetPropertyData(activeDeviceID, &muteAddr, 0, nil, &muteSize, &muted) == noErr

        let newState = VolumeState(
            volume: hasVol ? max(0, min(1, vol)) : state.volume,
            isMuted: hasMute ? (muted != 0) : false,
            isSupported: hasVol || hasMute
        )
        if newState != state {
            state = newState
            notifySubscribers()
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return deviceID
    }

    private func startListening() {
        guard !isListening else { return }
        isListening = true

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        defaultDeviceListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, nil, block)

        activeDeviceID = defaultOutputDeviceID()
        attachDeviceListeners()
    }

    private func stopListening() {
        guard isListening else { return }
        isListening = false

        if let block = defaultDeviceListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, nil, block)
            defaultDeviceListener = nil
        }
        detachDeviceListeners()
    }

    private func attachDeviceListeners() {
        guard activeDeviceID != kAudioObjectUnknown, devicePropertyListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        devicePropertyListener = block

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(activeDeviceID, &volAddr, nil, block)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(activeDeviceID, &muteAddr, nil, block)
    }

    private func detachDeviceListeners() {
        guard activeDeviceID != kAudioObjectUnknown, let block = devicePropertyListener else { return }

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(activeDeviceID, &volAddr, nil, block)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(activeDeviceID, &muteAddr, nil, block)
        devicePropertyListener = nil
    }

    private func notifySubscribers() {
        for handler in subscribers.values {
            handler(state)
        }
    }
}

@MainActor
final class BrightnessService {
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let displayServices = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
        RTLD_LAZY
    )

    private static let getFn: GetBrightnessFn? = {
        guard let sym = dlsym(displayServices, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetBrightnessFn.self)
    }()

    private static let setFn: SetBrightnessFn? = {
        guard let sym = dlsym(displayServices, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(sym, to: SetBrightnessFn.self)
    }()

    private(set) var brightness: Float = 0.5
    private var subscribers: [UUID: (Float) -> Void] = [:]
    private var pollTimer: Timer?
    private var fallbackDeltaAccumulator: Float = 0

    func addSubscriber(_ id: UUID, handler: @escaping (Float) -> Void) {
        let wasEmpty = subscribers.isEmpty
        subscribers[id] = handler
        refresh()
        handler(brightness)
        if wasEmpty {
            startPolling()
        }
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopPolling()
        }
    }

    private static func targetDisplayID() -> CGDirectDisplayID {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGMainDisplayID()
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else {
            return CGMainDisplayID()
        }
        return displays.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
    }

    func setBrightness(_ value: Float) {
        let clamped = max(0, min(1, value))
        if let setFn = Self.setFn, setFn(Self.targetDisplayID(), clamped) == 0 {
            brightness = clamped
            notifySubscribers()
            return
        }

        // Fallback: emit NX brightness step keys
        SystemKeyPoster.postSteppedFallback(
            delta: clamped - brightness,
            accumulator: &fallbackDeltaAccumulator,
            upKey: SystemKeyPoster.nxBrightnessUp,
            downKey: SystemKeyPoster.nxBrightnessDown
        )
        brightness = clamped
        notifySubscribers()
    }

    func refresh() {
        guard let getFn = Self.getFn else { return }
        var current: Float = brightness
        if getFn(Self.targetDisplayID(), &current) == 0 {
            let clamped = max(0, min(1, current))
            if abs(clamped - brightness) > 0.005 {
                brightness = clamped
                notifySubscribers()
            }
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func notifySubscribers() {
        for handler in subscribers.values {
            handler(brightness)
        }
    }
}

@MainActor
final class KeyboardBrightnessService {
    private static let coreBrightness = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
        RTLD_LAZY
    )

    private static let client: NSObject? = {
        _ = coreBrightness
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return nil
        }
        return cls.init()
    }()

    private typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private static let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private static let setSel = NSSelectorFromString("setBrightness:forKeyboard:")

    private(set) var brightness: Float = 0.5
    private var subscribers: [UUID: (Float) -> Void] = [:]
    private var pollTimer: Timer?
    private var fallbackDeltaAccumulator: Float = 0

    func addSubscriber(_ id: UUID, handler: @escaping (Float) -> Void) {
        let wasEmpty = subscribers.isEmpty
        subscribers[id] = handler
        refresh()
        handler(brightness)
        if wasEmpty {
            startPolling()
        }
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopPolling()
        }
    }

    func setBrightness(_ value: Float) {
        let clamped = max(0, min(1, value))
        if let client = Self.client,
           let method = class_getInstanceMethod(type(of: client), Self.setSel) {
            let fn = unsafeBitCast(method_getImplementation(method), to: SetFn.self)
            if fn(client, Self.setSel, clamped, 1) {
                brightness = clamped
                notifySubscribers()
                return
            }
        }

        // Fallback: emit NX keyboard illumination step keys
        SystemKeyPoster.postSteppedFallback(
            delta: clamped - brightness,
            accumulator: &fallbackDeltaAccumulator,
            upKey: SystemKeyPoster.nxKbBrightnessUp,
            downKey: SystemKeyPoster.nxKbBrightnessDown
        )
        brightness = clamped
        notifySubscribers()
    }

    func refresh() {
        guard let client = Self.client,
              let method = class_getInstanceMethod(type(of: client), Self.getSel) else {
            return
        }
        let fn = unsafeBitCast(method_getImplementation(method), to: GetFn.self)
        let raw = fn(client, Self.getSel, 1)
        guard raw >= 0 else { return }
        let current = max(0, min(1, raw))
        if abs(current - brightness) > 0.005 {
            brightness = current
            notifySubscribers()
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func notifySubscribers() {
        for handler in subscribers.values {
            handler(brightness)
        }
    }
}

struct BatteryState: Equatable {
    let percentage: Int
    let isCharging: Bool
    let isPluggedIn: Bool
}

enum BatteryService {
    static func current() -> BatteryState? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            guard let type = desc[kIOPSTypeKey as String] as? String,
                  type == (kIOPSInternalBatteryType as String) else {
                continue
            }

            let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let isCharging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
            let isPluggedIn = powerState == (kIOPSACPowerValue as String)

            return BatteryState(percentage: pct, isCharging: isCharging, isPluggedIn: isPluggedIn)
        }
        return nil
    }
}
