// Event-driven CoreAudio output device switcher and hardware microphone mute service.

import AppKit
import AudioToolbox
import CoreAudio

enum AudioTransportKind: String, Equatable, Sendable {
    case builtIn
    case bluetooth
    case usb
    case hdmi
    case displayPort
    case airPlay
    case aggregate
    case virtual
    case unknown
}

struct AudioOutputDevice: Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: AudioTransportKind
}

struct AudioOutputState: Equatable, Sendable {
    let devices: [AudioOutputDevice]
    let defaultDeviceID: AudioDeviceID

    var currentDevice: AudioOutputDevice? {
        devices.first { $0.id == defaultDeviceID }
    }
}

struct MicMuteState: Equatable, Sendable {
    let deviceID: AudioDeviceID
    let deviceName: String?
    let isMuted: Bool
    let isSupported: Bool
}

@MainActor
final class AudioDeviceService {
    private(set) var outputState = AudioOutputState(devices: [], defaultDeviceID: kAudioObjectUnknown)
    private(set) var micState = MicMuteState(
        deviceID: kAudioObjectUnknown,
        deviceName: nil,
        isMuted: false,
        isSupported: false
    )

    private var outputSubscribers: [UUID: (AudioOutputState) -> Void] = [:]
    private var micSubscribers: [UUID: (MicMuteState) -> Void] = [:]

    private var systemListenerBlock: AudioObjectPropertyListenerBlock?
    private var isSystemListening = false

    private var activeInputDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var inputListenerBlock: AudioObjectPropertyListenerBlock?
    private var savedInputVolumes: [String: Float] = [:]

    // MARK: - Pure Helpers

    nonisolated static func transportKind(from raw: UInt32) -> AudioTransportKind {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeHDMI:
            return .hdmi
        case kAudioDeviceTransportTypeDisplayPort:
            return .displayPort
        case kAudioDeviceTransportTypeAirPlay:
            return .airPlay
        case kAudioDeviceTransportTypeAggregate:
            return .aggregate
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .unknown
        }
    }

    nonisolated static func symbolName(for device: AudioOutputDevice) -> String {
        let lower = device.name.lowercased()
        switch device.transport {
        case .bluetooth:
            if lower.contains("airpods") {
                return lower.contains("max") ? "airpodsmax" : "airpodspro"
            }
            return "headphones"
        case .builtIn:
            if lower.contains("headphone") {
                return "headphones"
            }
            return "laptopcomputer"
        case .usb:
            return "cable.connector"
        case .hdmi, .displayPort:
            return "display"
        case .airPlay:
            return "airplayaudio"
        case .aggregate, .virtual, .unknown:
            return "hifispeaker.fill"
        }
    }

    nonisolated static func shortDeviceName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var candidate = trimmed

        // Strip leading possessive owner prefix like "Alex's " or "Alex’s "
        if let spaceIdx = candidate.firstIndex(of: " ") {
            let firstWord = candidate[..<spaceIdx]
            if firstWord.count >= 3 && (firstWord.hasSuffix("'s") || firstWord.hasSuffix("’s")) {
                let rest = candidate[candidate.index(after: spaceIdx)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty {
                    candidate = rest
                }
            }
        }

        let prefixes = [
            "MacBook Pro ",
            "MacBook Air ",
            "MacBook ",
            "iMac ",
            "Mac Studio ",
            "Mac mini ",
            "External ",
            "Built-in ",
        ]

        for prefix in prefixes {
            if candidate.count > prefix.count,
               candidate.lowercased().hasPrefix(prefix.lowercased()) {
                candidate = String(candidate.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return candidate.isEmpty ? trimmed : candidate
    }

    nonisolated static func parseStringList(_ raw: JSONValue?) -> [String] {
        guard let raw else { return [] }
        switch raw {
        case .string(let s):
            return s.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case .array(let arr):
            return arr.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        default:
            return []
        }
    }

    nonisolated static func nextOutputDevice(
        currentID: AudioDeviceID,
        devices: [AudioOutputDevice],
        excludeNames: [String] = []
    ) -> AudioOutputDevice? {
        let loweredExcludes = excludeNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        let eligible = devices.filter { device in
            let lowerName = device.name.lowercased()
            return !loweredExcludes.contains { lowerName.contains($0) }
        }

        guard !eligible.isEmpty else { return nil }

        if let currentIndex = eligible.firstIndex(where: { $0.id == currentID }) {
            guard eligible.count >= 2 else { return nil }
            return eligible[(currentIndex + 1) % eligible.count]
        }

        return eligible.first
    }

    // MARK: - Subscriptions

    func addOutputSubscriber(_ id: UUID, handler: @escaping (AudioOutputState) -> Void) {
        let wasEmpty = outputSubscribers.isEmpty && micSubscribers.isEmpty
        outputSubscribers[id] = handler
        if wasEmpty {
            startSystemListening()
        }
        refreshOutputState()
        handler(outputState)
    }

    func removeOutputSubscriber(_ id: UUID) {
        outputSubscribers.removeValue(forKey: id)
        if outputSubscribers.isEmpty && micSubscribers.isEmpty {
            stopSystemListening()
        }
    }

    func addMicSubscriber(_ id: UUID, handler: @escaping (MicMuteState) -> Void) {
        let wasSystemEmpty = outputSubscribers.isEmpty && micSubscribers.isEmpty
        let wasMicEmpty = micSubscribers.isEmpty
        micSubscribers[id] = handler
        if wasSystemEmpty {
            startSystemListening()
        }
        refreshMicState()
        if wasMicEmpty {
            attachInputDeviceListeners()
        }
        handler(micState)
    }

    func removeMicSubscriber(_ id: UUID) {
        micSubscribers.removeValue(forKey: id)
        if micSubscribers.isEmpty {
            detachInputDeviceListeners()
            activeInputDeviceID = kAudioObjectUnknown
        }
        if outputSubscribers.isEmpty && micSubscribers.isEmpty {
            stopSystemListening()
        }
    }

    // MARK: - Output Control

    @discardableResult
    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var target = deviceID
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &target
        )
        refreshOutputState()
        return status == noErr
    }

    func cycleOutputDevice(excludeNames: [String] = []) {
        refreshOutputState()
        guard let next = Self.nextOutputDevice(
            currentID: outputState.defaultDeviceID,
            devices: outputState.devices,
            excludeNames: excludeNames
        ) else {
            return
        }
        _ = setDefaultOutputDevice(next.id)
    }

    func refreshOutputState() {
        let allIDs = Self.allAudioDeviceIDs()
        let devices: [AudioOutputDevice] = allIDs.compactMap { id in
            guard Self.hasChannels(deviceID: id, scope: kAudioDevicePropertyScopeOutput) else {
                return nil
            }
            let name = Self.stringProperty(deviceID: id, selector: kAudioObjectPropertyName) ?? "Audio Device"
            let uid = Self.stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) ?? "\(id)"
            let rawTransport = Self.uint32Property(deviceID: id, selector: kAudioDevicePropertyTransportType) ?? 0
            return AudioOutputDevice(
                id: id,
                uid: uid,
                name: name,
                transport: Self.transportKind(from: rawTransport)
            )
        }

        let defaultID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let nextState = AudioOutputState(devices: devices, defaultDeviceID: defaultID)
        if nextState != outputState {
            outputState = nextState
            notifyOutputSubscribers()
        }
    }

    // MARK: - Microphone Mute Control

    func toggleMicMute() {
        refreshMicState()
        let deviceID = activeInputDeviceID != kAudioObjectUnknown
            ? activeInputDeviceID
            : Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        guard deviceID != kAudioObjectUnknown else { return }

        // 1. Prefer native settable kAudioDevicePropertyMute on input scope (main or channel 1).
        for element in [kAudioObjectPropertyElementMain, UInt32(1)] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
               settable.boolValue {
                var currentMuted: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                _ = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &currentMuted)
                var nextMuted: UInt32 = (currentMuted != 0) ? 0 : 1
                if AudioObjectSetPropertyData(
                    deviceID,
                    &addr,
                    0,
                    nil,
                    UInt32(MemoryLayout<UInt32>.size),
                    &nextMuted
                ) == noErr {
                    // Also mirror channel 2 if stereo input has separate per-channel mute
                    if element == 1 {
                        var ch2Addr = AudioObjectPropertyAddress(
                            mSelector: kAudioDevicePropertyMute,
                            mScope: kAudioDevicePropertyScopeInput,
                            mElement: 2
                        )
                        var ch2Settable: DarwinBoolean = false
                        if AudioObjectHasProperty(deviceID, &ch2Addr),
                           AudioObjectIsPropertySettable(deviceID, &ch2Addr, &ch2Settable) == noErr,
                           ch2Settable.boolValue {
                            _ = AudioObjectSetPropertyData(
                                deviceID,
                                &ch2Addr,
                                0,
                                nil,
                                UInt32(MemoryLayout<UInt32>.size),
                                &nextMuted
                            )
                        }
                    }
                    refreshMicState()
                    return
                }
            }
        }

        // 2. Fallback: zero/restore input gain via VirtualMainVolume or VolumeScalar.
        let uid = Self.stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "\(deviceID)"
        guard let currentGain = readInputGain(deviceID: deviceID) else { return }

        let targetGain: Float
        if currentGain <= 0.005 {
            let saved = savedInputVolumes[uid] ?? 0.75
            targetGain = max(0.1, min(1.0, saved))
        } else {
            savedInputVolumes[uid] = currentGain
            targetGain = 0.0
        }

        if writeInputGain(targetGain, deviceID: deviceID) {
            refreshMicState()
        }
    }

    func refreshMicState() {
        let devID = Self.defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        if devID != activeInputDeviceID {
            detachInputDeviceListeners()
            activeInputDeviceID = devID
            if !micSubscribers.isEmpty {
                attachInputDeviceListeners()
            }
        }

        guard devID != kAudioObjectUnknown else {
            let empty = MicMuteState(
                deviceID: kAudioObjectUnknown,
                deviceName: nil,
                isMuted: false,
                isSupported: false
            )
            if empty != micState {
                micState = empty
                notifyMicSubscribers()
            }
            return
        }

        let name = Self.stringProperty(deviceID: devID, selector: kAudioObjectPropertyName)
        let uid = Self.stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID) ?? "\(devID)"

        var muted = false
        var supported = false

        for element in [kAudioObjectPropertyElementMain, UInt32(1)] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            var val: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectHasProperty(devID, &addr),
               AudioObjectGetPropertyData(devID, &addr, 0, nil, &size, &val) == noErr {
                supported = true
                muted = (val != 0)
                break
            }
        }

        if !supported, let gain = readInputGain(deviceID: devID) {
            supported = true
            muted = gain <= 0.005
            if gain > 0.005 {
                savedInputVolumes[uid] = gain
            }
        }

        let nextState = MicMuteState(
            deviceID: devID,
            deviceName: name,
            isMuted: muted,
            isSupported: supported
        )
        if nextState != micState {
            micState = nextState
            notifyMicSubscribers()
        }
    }

    private func readInputGain(deviceID: AudioDeviceID) -> Float? {
        let candidates: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
        ]
        for (selector, element) in candidates {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            var val: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr {
                return max(0, min(1, val))
            }
        }
        return nil
    }

    private func writeInputGain(_ value: Float, deviceID: AudioDeviceID) -> Bool {
        let clamped = max(0, min(1, value))
        let mainCandidates: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
        ]
        for (selector, element) in mainCandidates {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
               settable.boolValue {
                var v = clamped
                if AudioObjectSetPropertyData(
                    deviceID,
                    &addr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float32>.size),
                    &v
                ) == noErr {
                    return true
                }
            }
        }

        var wroteAny = false
        for channel: UInt32 in [1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: channel
            )
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
               settable.boolValue {
                var v = clamped
                if AudioObjectSetPropertyData(
                    deviceID,
                    &addr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float32>.size),
                    &v
                ) == noErr {
                    wroteAny = true
                }
            }
        }
        return wroteAny
    }

    // MARK: - CoreAudio Listeners

    private nonisolated static func makeListenerBlock(
        _ handler: @escaping @Sendable () -> Void
    ) -> AudioObjectPropertyListenerBlock {
        { _, _ in
            handler()
        }
    }

    private func startSystemListening() {
        guard !isSystemListening else { return }
        isSystemListening = true

        let block = Self.makeListenerBlock { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleSystemAudioChange()
                }
            }
        }
        systemListenerBlock = block

        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
        ]
        for selector in selectors {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main,
                block
            )
        }
    }

    private func stopSystemListening() {
        guard isSystemListening else { return }
        isSystemListening = false

        if let block = systemListenerBlock {
            let selectors: [AudioObjectPropertySelector] = [
                kAudioHardwarePropertyDevices,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDefaultInputDevice,
            ]
            for selector in selectors {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &addr,
                    DispatchQueue.main,
                    block
                )
            }
            systemListenerBlock = nil
        }
        detachInputDeviceListeners()
    }

    private func handleSystemAudioChange() {
        if !outputSubscribers.isEmpty {
            refreshOutputState()
        }
        if !micSubscribers.isEmpty {
            refreshMicState()
        }
    }

    private func attachInputDeviceListeners() {
        guard activeInputDeviceID != kAudioObjectUnknown, inputListenerBlock == nil else { return }
        let block = Self.makeListenerBlock { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refreshMicState()
                }
            }
        }
        inputListenerBlock = block

        let pairs: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
        ]
        for (selector, element) in pairs {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            AudioObjectAddPropertyListenerBlock(activeInputDeviceID, &addr, DispatchQueue.main, block)
        }
    }

    private func detachInputDeviceListeners() {
        guard activeInputDeviceID != kAudioObjectUnknown, let block = inputListenerBlock else { return }
        let pairs: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
        ]
        for (selector, element) in pairs {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            AudioObjectRemovePropertyListenerBlock(activeInputDeviceID, &addr, DispatchQueue.main, block)
        }
        inputListenerBlock = nil
    }

    private func notifyOutputSubscribers() {
        for handler in outputSubscribers.values {
            handler(outputState)
        }
    }

    private func notifyMicSubscribers() {
        for handler in micSubscribers.values {
            handler(micState)
        }
    }

    // MARK: - CoreAudio Property Readers

    private nonisolated static func allAudioDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &ids
        ) == noErr else {
            return []
        }
        return ids.filter { $0 != kAudioObjectUnknown }
    }

    private nonisolated static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var deviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        return deviceID
    }

    private nonisolated static func hasChannels(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return false
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, rawPtr) == noErr else {
            return false
        }

        let listPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private nonisolated static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr,
              let cfStr = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private nonisolated static func uint32Property(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
