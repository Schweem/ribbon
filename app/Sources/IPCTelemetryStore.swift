// In-memory pub/sub telemetry store for push-based updates delivered over local IPC (`ribbon push`).

import Foundation

@MainActor
final class IPCTelemetryStore {
    struct Entry: Equatable, Sendable {
        let payload: TelemetryPayload
        let rawBytes: Data
        let receivedAt: TimeInterval

        init(payload: TelemetryPayload, rawBytes: Data = Data(), receivedAt: TimeInterval) {
            self.payload = payload
            self.rawBytes = rawBytes
            self.receivedAt = receivedAt
        }
    }

    private var entries: [String: Entry] = [:]
    private var subscribers: [String: [UUID: (Entry?) -> Void]] = [:]

    var keys: [String] {
        entries.keys.sorted()
    }

    func entry(for key: String) -> Entry? {
        entries[key]
    }

    func push(key: String, payload: TelemetryPayload, now: TimeInterval = Date().timeIntervalSince1970) {
        let entry = Entry(payload: payload, receivedAt: now)
        entries[key] = entry
        notifySubscribers(for: key, entry: entry)
    }

    func clear(key: String) {
        entries.removeValue(forKey: key)
        notifySubscribers(for: key, entry: nil)
    }

    func addSubscriber(key: String, id: UUID, handler: @escaping (Entry?) -> Void) {
        var map = subscribers[key] ?? [:]
        map[id] = handler
        subscribers[key] = map
        handler(entries[key])
    }

    func removeSubscriber(key: String, id: UUID) {
        guard var map = subscribers[key] else { return }
        map.removeValue(forKey: id)
        if map.isEmpty {
            subscribers.removeValue(forKey: key)
        } else {
            subscribers[key] = map
        }
    }

    private func notifySubscribers(for key: String, entry: Entry?) {
        guard let handlers = subscribers[key]?.values else { return }
        for handler in handlers {
            handler(entry)
        }
    }
}
