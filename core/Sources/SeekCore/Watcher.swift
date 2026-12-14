// FSEvents stream over the scope's roots (docs/ARCHITECTURE.md §6.6): file-level
// events, resumable from a persisted event id. No polling anywhere.

import CoreServices
import Foundation

final class Watcher {
    struct Event: Sendable {
        let path: String
        let flags: UInt32
        let id: UInt64
    }

    private var stream: FSEventStreamRef?
    private let handler: ([Event]) -> Void

    /// Starts a stream on `paths` replaying from `since` (an event id). Returns nil
    /// when the stream cannot be created or started.
    init?(paths: [String], since: UInt64, latency: Double = 0.1, queue: DispatchQueue, handler: @escaping ([Event]) -> Void) {
        self.handler = handler
        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        ctx.info = Unmanaged.passUnretained(self).toOpaque()
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, ids in
            guard let info else { return }
            let w = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            // Without kFSEventStreamCreateFlagUseCFTypes, `paths` is a C array of C strings.
            let ps = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var events: [Event] = []
            events.reserveCapacity(n)
            for i in 0..<n {
                events.append(Event(path: String(cString: ps[i]), flags: flags[i], id: ids[i]))
            }
            w.handler(events)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
            | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, since, latency, flags) else { return nil }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return nil
        }
        stream = s
    }

    /// Stops and releases the stream; no callback runs after this returns
    /// (FSEventStreamInvalidate waits for an in-flight one on the queue).
    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }

    static var currentEventId: UInt64 { FSEventsGetCurrentEventId() }

    /// The FSEvents database UUID of the volume holding `path`; a change means
    /// stored event ids no longer refer to this history (§6.6).
    static func volumeUUID(for path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, let u = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }

    static let createdOrRenamed = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)
    static let mustScan = UInt32(kFSEventStreamEventFlagMustScanSubDirs)
    static let dropped = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
        | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged)
    static let historyDone = UInt32(kFSEventStreamEventFlagHistoryDone)
}

/// `seek-cli doctor`'s FSEvents line (§9): whether a stream starts on the roots
/// now, and whether a snapshot's stored history can be replayed (§6.6).
public enum FSEventsProbe {
    public static func describe(roots: [String], snapshot meta: SnapshotMeta?) -> String {
        let q = DispatchQueue(label: "dev.seek.doctor.events")
        let w = Watcher(paths: roots, since: Watcher.currentEventId, queue: q) { _ in }
        var out = w == nil ? "stream on the roots could NOT be started" : "stream on \(roots.count) root(s) starts"
        w?.stop()
        if let meta {
            let uuidOK = meta.volumeUUID == roots.first.flatMap(Watcher.volumeUUID)
            let stale = Date().timeIntervalSince(meta.lastFullScan) > 24 * 3600
            if !uuidOK {
                out += "; snapshot history not resumable (volume event database changed) — next start walks"
            } else if meta.eventId > Watcher.currentEventId {
                out += "; snapshot event id is ahead of the system's — next start walks"
            } else if stale {
                out += "; snapshot older than 24 h — next start walks (§6.6)"
            } else {
                out += "; snapshot history resumable from event id \(meta.eventId)"
            }
        }
        return out
    }
}
