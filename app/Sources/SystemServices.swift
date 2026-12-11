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
class PolledLevelService {
    private(set) var level: Float = 0.5
    private(set) var isPaused = false
    private var subscribers: [UUID: (Float) -> Void] = [:]
    private var pollTimer: Timer?
    private var fallbackDeltaAccumulator: Float = 0

    var hasSubscribers: Bool { !subscribers.isEmpty }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            stopPolling()
        } else if !subscribers.isEmpty {
            refresh()
            startPolling()
        }
    }

    func addSubscriber(_ id: UUID, handler: @escaping (Float) -> Void) {
        let wasEmpty = subscribers.isEmpty
        subscribers[id] = handler
        refresh()
        handler(level)
        if wasEmpty && !isPaused {
            startPolling()
        }
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopPolling()
        }
    }

    func refresh() {
        guard let raw = readHardwareLevel(), raw >= 0 else { return }
        let clamped = max(0, min(1, raw))
        if abs(clamped - level) > 0.005 {
            level = clamped
            notifySubscribers()
        }
    }

    func setLevel(_ value: Float) {
        let clamped = max(0, min(1, value))
        if writeHardwareLevel(clamped) {
            level = clamped
            notifySubscribers()
            return
        }
        SystemKeyPoster.postSteppedFallback(
            delta: clamped - level,
            accumulator: &fallbackDeltaAccumulator,
            upKey: fallbackUpKey,
            downKey: fallbackDownKey
        )
        level = clamped
        notifySubscribers()
    }

    var fallbackUpKey: Int32 { SystemKeyPoster.nxBrightnessUp }
    var fallbackDownKey: Int32 { SystemKeyPoster.nxBrightnessDown }
    func readHardwareLevel() -> Float? { nil }
    func writeHardwareLevel(_ value: Float) -> Bool { false }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        t.tolerance = 0.5
        pollTimer = t
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func notifySubscribers() {
        for handler in subscribers.values {
            handler(level)
        }
    }
}

@MainActor
final class BrightnessService: PolledLevelService {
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

    private var cachedDisplayID: CGDirectDisplayID?
    private var screenObserver: NSObjectProtocol?

    func invalidateCachedDisplayID() {
        cachedDisplayID = nil
    }

    override func addSubscriber(_ id: UUID, handler: @escaping (Float) -> Void) {
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.invalidateCachedDisplayID()
                    self?.refresh()
                }
            }
        }
        super.addSubscriber(id, handler: handler)
    }

    override func removeSubscriber(_ id: UUID) {
        super.removeSubscriber(id)
        if !hasSubscribers, let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }

    private func targetDisplayID() -> CGDirectDisplayID {
        if let cachedDisplayID {
            return cachedDisplayID
        }
        let resolved = Self.resolveTargetDisplayID()
        cachedDisplayID = resolved
        return resolved
    }

    private static func resolveTargetDisplayID() -> CGDirectDisplayID {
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

    override func readHardwareLevel() -> Float? {
        guard let getFn = Self.getFn else { return nil }
        var current: Float = level
        if getFn(targetDisplayID(), &current) == 0 {
            return current
        }
        invalidateCachedDisplayID()
        if getFn(targetDisplayID(), &current) == 0 {
            return current
        }
        return nil
    }

    override func writeHardwareLevel(_ value: Float) -> Bool {
        guard let setFn = Self.setFn else { return false }
        if setFn(targetDisplayID(), value) == 0 {
            return true
        }
        invalidateCachedDisplayID()
        return setFn(targetDisplayID(), value) == 0
    }
}

@MainActor
final class KeyboardBrightnessService: PolledLevelService {
    private static let coreBrightness = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
        RTLD_LAZY
    )

    private var client: NSObject?
    private var cachedKeyboardID: UInt64?
    private var cachedGetFn: GetFn?
    private var cachedSetFn: SetFn?
    private var cachedAutoFn: BoolFn?
    private var cachedSaturatedFn: BoolFn?
    private var consecutiveReadFailures = 0

    private typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias BoolFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool

    private static let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private static let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
    private static let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
    private static let autoSel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private static let saturatedSel = NSSelectorFromString("isBacklightSaturatedOnKeyboard:")

    private(set) var isBlockedByAmbientLight = false
    private(set) var hasBlockedAttempt = false
    var onBlockedAttemptChanged: ((Bool) -> Void)?

    override var fallbackUpKey: Int32 { SystemKeyPoster.nxKbBrightnessUp }
    override var fallbackDownKey: Int32 { SystemKeyPoster.nxKbBrightnessDown }

    func clearBlockedAttempt() {
        guard hasBlockedAttempt else { return }
        hasBlockedAttempt = false
        onBlockedAttemptChanged?(false)
    }

    override func setLevel(_ value: Float) {
        let clamped = max(0, min(1, value))
        let ambientBlocked = checkAmbientBlocked()
        if ambientBlocked && clamped > 0.01 {
            _ = writeHardwareLevel(clamped)
            let actual = readOnce(resetClient: false) ?? 0
            if actual <= 0.005 {
                if !hasBlockedAttempt {
                    hasBlockedAttempt = true
                    onBlockedAttemptChanged?(true)
                }
                return
            }
        }
        clearBlockedAttempt()
        super.setLevel(clamped)
    }

    private func ensureClient(reset: Bool = false) -> NSObject? {
        if reset {
            client = nil
            cachedKeyboardID = nil
            cachedGetFn = nil
            cachedSetFn = nil
            cachedAutoFn = nil
            cachedSaturatedFn = nil
        }
        if let client {
            return client
        }
        _ = Self.coreBrightness
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return nil
        }
        let instance = cls.init()
        client = instance
        let objClass: AnyClass = type(of: instance)
        if let m = class_getInstanceMethod(objClass, Self.getSel) {
            cachedGetFn = unsafeBitCast(method_getImplementation(m), to: GetFn.self)
        }
        if let m = class_getInstanceMethod(objClass, Self.setSel) {
            cachedSetFn = unsafeBitCast(method_getImplementation(m), to: SetFn.self)
        }
        if let m = class_getInstanceMethod(objClass, Self.autoSel) {
            cachedAutoFn = unsafeBitCast(method_getImplementation(m), to: BoolFn.self)
        }
        if let m = class_getInstanceMethod(objClass, Self.saturatedSel) {
            cachedSaturatedFn = unsafeBitCast(method_getImplementation(m), to: BoolFn.self)
        }
        return instance
    }

    private func targetKeyboardID(for client: NSObject) -> UInt64 {
        if let cachedKeyboardID {
            return cachedKeyboardID
        }
        if client.responds(to: Self.idsSel),
           let ids = client.perform(Self.idsSel)?.takeRetainedValue() as? [NSNumber],
           let first = ids.first {
            let id = first.uint64Value
            cachedKeyboardID = id
            return id
        }
        return 1
    }

    private func checkAmbientBlocked() -> Bool {
        guard let client = ensureClient() else { return false }
        let id = targetKeyboardID(for: client)
        let autoEnabled = cachedAutoFn?(client, Self.autoSel, id) ?? false
        let saturated = autoEnabled ? (cachedSaturatedFn?(client, Self.saturatedSel, id) ?? false) : false
        let blocked = autoEnabled && saturated
        isBlockedByAmbientLight = blocked
        if !blocked, hasBlockedAttempt {
            hasBlockedAttempt = false
            onBlockedAttemptChanged?(false)
        }
        return blocked
    }

    override func readHardwareLevel() -> Float? {
        // Back off XPC retries when hardware repeatedly fails (e.g. external keyboard).
        if consecutiveReadFailures >= 3 {
            consecutiveReadFailures += 1
            if consecutiveReadFailures % 10 != 0 {
                return nil
            }
        }
        _ = checkAmbientBlocked()
        if let val = readOnce(resetClient: false), val >= 0 {
            consecutiveReadFailures = 0
            return val
        }
        if let val = readOnce(resetClient: true), val >= 0 {
            consecutiveReadFailures = 0
            return val
        }
        consecutiveReadFailures += 1
        return nil
    }

    override func writeHardwareLevel(_ value: Float) -> Bool {
        if writeOnce(value, resetClient: false) {
            consecutiveReadFailures = 0
            return true
        }
        if writeOnce(value, resetClient: true) {
            consecutiveReadFailures = 0
            return true
        }
        return false
    }

    private func readOnce(resetClient: Bool) -> Float? {
        guard let client = ensureClient(reset: resetClient),
              let fn = cachedGetFn else {
            return nil
        }
        return fn(client, Self.getSel, targetKeyboardID(for: client))
    }

    private func writeOnce(_ value: Float, resetClient: Bool) -> Bool {
        guard let client = ensureClient(reset: resetClient),
              let fn = cachedSetFn else {
            return false
        }
        return fn(client, Self.setSel, value, targetKeyboardID(for: client))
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

@MainActor
final class BatteryPowerSourceMonitor {
    private final class CallbackBox {
        var onChange: (@MainActor () -> Void)?
        init(_ onChange: @escaping @MainActor () -> Void) {
            self.onChange = onChange
        }
    }

    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?
    nonisolated(unsafe) private var retainedBox: Unmanaged<CallbackBox>?

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        if let unmanaged = retainedBox {
            unmanaged.release()
        }
    }

    func start(onChange: @escaping @MainActor () -> Void) -> Bool {
        stop()
        let box = CallbackBox(onChange)
        let unmanaged = Unmanaged.passRetained(box)
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                box.onChange?()
            }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, unmanaged.toOpaque())?.takeRetainedValue() else {
            unmanaged.release()
            return false
        }
        retainedBox = unmanaged
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            runLoopSource = nil
        }
        if let unmanaged = retainedBox {
            unmanaged.takeUnretainedValue().onChange = nil
            unmanaged.release()
            retainedBox = nil
        }
    }
}
