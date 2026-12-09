// Debounced parent-directory DispatchSource file watcher with symlink resolution.

import Foundation

@MainActor
final class FileWatcher {
    private let targetURL: URL
    private let debounceMs: Int
    private let onChange: () -> Void

    private var dirSource: DispatchSourceFileSystemObject?
    private var debounceWork: DispatchWorkItem?

    var isWatching: Bool { dirSource != nil }

    init(url: URL, debounceMs: Int = 150, onChange: @escaping () -> Void) {
        self.targetURL = url
        self.debounceMs = debounceMs
        self.onChange = onChange
    }

    deinit {
        dirSource?.cancel()
    }

    func start() {
        guard dirSource == nil else { return }
        let resolvedDir = targetURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        let fd = open(resolvedDir, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .attrib, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.schedule()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        dirSource = source
        source.resume()
    }

    func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        dirSource?.cancel()
        dirSource = nil
    }

    private func schedule() {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.onChange()
            }
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
    }
}
