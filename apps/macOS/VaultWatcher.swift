import CoreServices
import Foundation

final class VaultWatcher {
    private var stream: FSEventStreamRef?
    private let root: String
    private let change: ([String], Bool) -> Void

    init?(root: URL, change: @escaping ([String], Bool) -> Void) {
        self.change = change
        // Foundation abbreviates /private/var to /var in URLs. FSEvents
        // returns the physical path, so compare against realpath as well.
        var watched = root.path
        if let canonical = realpath(root.path, nil) {
            watched = String(cString: canonical)
            free(canonical)
        }
        self.root = watched == "/" ? "/" : watched + "/"
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let flags =
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        let callback: FSEventStreamCallback = { _, context, count, paths, flags, _ in
            guard let context else { return }
            let owner = Unmanaged<VaultWatcher>.fromOpaque(context).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self)
            owner.handle(array, flags: UnsafeBufferPointer(start: flags, count: count))
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, [watched] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.45, FSEventStreamCreateFlags(flags))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            if !FSEventStreamStart(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
        guard stream != nil else { return nil }
    }
    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func handle(_ paths: NSArray, flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        var unique = Set<String>()
        var scan = flags.count > 2048
        let mustScan =
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagUserDropped
        for i in flags.indices {
            if flags[i] & UInt32(mustScan) != 0 { scan = true }
            guard let path = paths[i] as? String, path.hasPrefix(root) else { continue }
            let relative = String(path.dropFirst(root.count))
            if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "node_modules" }) {
                continue
            }
            if !relative.isEmpty { unique.insert(relative) }
        }
        if scan || !unique.isEmpty { change(Array(unique), scan) }
    }
}
