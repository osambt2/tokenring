import CoreServices
import Foundation

/// Calls `handler` shortly after anything changes under the watched folders.
///
/// FSEvents groups the changes within `latency`, so a burst of log writes
/// leads to one call. The handler runs on a private background queue.
public final class DirectoryWatcher: @unchecked Sendable {
    private let paths: [String]
    private let latency: CFTimeInterval
    private let handler: @Sendable () -> Void
    private let queue = DispatchQueue(label: "tokenring.directory-watcher", qos: .utility)
    private var stream: FSEventStreamRef?

    public init(urls: [URL], latency: TimeInterval = 0.75, handler: @escaping @Sendable () -> Void) {
        self.paths = urls.map(\.path)
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    /// Starts watching. Folders that don't exist yet are skipped; the app's
    /// periodic refresh picks them up if they're created later.
    @discardableResult
    public func start() -> Bool {
        stop()
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return false }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue().handler()
        }
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existing as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)
        ) else { return false }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        return true
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
