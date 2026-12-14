// The parallel walk (docs/ARCHITECTURE.md §6.2, §6.7, §6.9, §6.10).
//
// `getattrlistbulk` returns name, object type, device and modification time for a
// whole directory per call; no file is ever opened, so a cloud placeholder is
// never materialised. Directories are a shared work stack drained by N threads,
// each appending to its own `CorpusBuilder`; the caller merges the builders.
// A directory the process may not open or list (TCC or POSIX) is recorded and
// the walk goes on.

import Foundation

public struct WalkResult: Sendable {
    /// Per-thread (and flushed) builders; merge with `CorpusBuilder.append(contentsOf:)`.
    public var builders: [CorpusBuilder]
    /// Every directory the walk was denied (§6.7), sorted.
    public var unreadable: [String]
}

enum Walker {
    struct Start {
        let path: String
        /// A root is always descended; any other start is descended per the scope.
        let isRoot: Bool
    }

    private struct Dir {
        let path: [UInt8]
        let dev: Int32
    }

    private final class Shared: @unchecked Sendable {
        let cond = NSCondition()
        var stack: [Dir] = []
        var active = 0
        var unreadable: [String] = []
        var builders: [CorpusBuilder] = []
    }

    static let defaultThreads = max(4, ProcessInfo.processInfo.activeProcessorCount + 4)

    /// Walks `starts`. Each start is itself an entry. Directories that are roots of
    /// `scope` are skipped (each root is walked by its own start). `onFlush`
    /// receives a builder each time a thread's reaches `flushEvery` entries (for
    /// partial generations, §6.8); the flushed builders are also in the result.
    static func walk(
        _ starts: [Start], scope: Scope, threads: Int = defaultThreads,
        flushEvery: Int = 0, onFlush: (@Sendable (CorpusBuilder) -> Void)? = nil
    ) -> WalkResult {
        let rules = Scope.Rules(scope)
        let shared = Shared()
        var first = CorpusBuilder()
        for s in starts {
            let bytes = Array(s.path.utf8)
            guard let st = lstatAttrs(s.path) else { continue }
            first.append(pathBytes: bytes, kind: st.isDir ? .directory : .file, mtime: st.mtime)
            guard st.isDir else { continue }
            var dev = st.dev
            if !s.isRoot {
                guard let root = scope.governingRoot(s.path), let rs = lstatAttrs(root) else { continue }
                let p = bytes[...]
                var k = bytes.count
                while k > 0 && bytes[k - 1] != 0x2F { k -= 1 }
                if rules.skipsContents(path: p, name: bytes[k...]) || st.dev != rs.dev { continue }
                if rules.needsTagCheck(bytes[k...]) && exists(s.path + "/CACHEDIR.TAG") { continue }
                dev = rs.dev
            }
            shared.stack.append(Dir(path: bytes, dev: dev))
        }
        shared.builders.append(first)

        DispatchQueue.concurrentPerform(iterations: max(1, threads)) { _ in
            var builder = CorpusBuilder()
            var unreadable: [String] = []
            let bufSize = 256 * 1024
            let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
            defer { buf.deallocate() }
            while true {
                shared.cond.lock()
                while shared.stack.isEmpty && shared.active > 0 { shared.cond.wait() }
                guard let dir = shared.stack.popLast() else {
                    shared.cond.broadcast()
                    shared.cond.unlock()
                    break
                }
                shared.active += 1
                shared.cond.unlock()

                var children: [Dir] = []
                if !list(dir, rules: rules, buf: buf, bufSize: bufSize, into: &builder, children: &children) {
                    unreadable.append(String(decoding: dir.path, as: UTF8.self))
                }
                if flushEvery > 0 && builder.count >= flushEvery {
                    let full = builder
                    builder = CorpusBuilder()
                    onFlush?(full)
                    shared.cond.lock()
                    shared.builders.append(full)
                    shared.cond.unlock()
                }

                shared.cond.lock()
                shared.stack += children
                shared.active -= 1
                if !children.isEmpty || shared.active == 0 { shared.cond.broadcast() }
                shared.cond.unlock()
            }
            shared.cond.lock()
            shared.builders.append(builder)
            shared.unreadable += unreadable
            shared.cond.unlock()
        }
        return WalkResult(builders: shared.builders.filter { $0.count > 0 }, unreadable: shared.unreadable.sorted())
    }

    /// Lists one directory into `builder`, queueing subdirectories to descend.
    /// Returns false when the directory could not be opened or listed (§6.7).
    private static func list(
        _ dir: Dir, rules: Scope.Rules, buf: UnsafeMutableRawPointer, bufSize: Int,
        into builder: inout CorpusBuilder, children: inout [Dir]
    ) -> Bool {
        let fd = openPath(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        // Gone or replaced by a link since it was listed: nothing to report.
        // Anything else (TCC, POSIX, EMFILE, EIO, …) loses content, so it is reported.
        if fd < 0 { return errno == ENOENT || errno == ENOTDIR || errno == ELOOP }
        defer { close(fd) }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
        var path = childPrefix(dir.path)
        let base = path.count
        var ok = true
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n < 0 {
                if errno != ENOENT { ok = false }  // the rest of the directory is lost: report it
                break
            }
            if n == 0 { break }
            var p = UnsafeRawPointer(buf)
            for _ in 0..<n {
                // Invariant: the kernel wrote `n` entries, each starting with its
                // length, attributes packed in the documented order (returned set,
                // error, then ascending attribute bits), all inside `buf`.
                let len = Int(p.loadUnaligned(as: UInt32.self))
                defer { p += len }
                var f = p + 4
                let returned = f.loadUnaligned(as: attribute_set_t.self).commonattr
                f += MemoryLayout<attribute_set_t>.size
                var error: UInt32 = 0
                if returned & attrgroup_t(ATTR_CMN_ERROR) != 0 { error = f.loadUnaligned(as: UInt32.self); f += 4 }
                guard returned & attrgroup_t(ATTR_CMN_NAME) != 0 else { continue }
                let nameOff = Int(f.loadUnaligned(as: Int32.self))
                let nameLen = Int(f.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) - 1  // includes NUL
                let name = UnsafeRawBufferPointer(start: f + nameOff, count: max(0, nameLen))
                f += 8
                var dev: Int32 = dir.dev
                if returned & attrgroup_t(ATTR_CMN_DEVID) != 0 { dev = f.loadUnaligned(as: Int32.self); f += 4 }
                var type: UInt32?
                if returned & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 { type = f.loadUnaligned(as: UInt32.self); f += 4 }
                var mtime: Int64 = 0
                if returned & attrgroup_t(ATTR_CMN_MODTIME) != 0 { mtime = Int64(f.loadUnaligned(as: Int.self)) }
                guard nameLen > 0 else { continue }
                var isDir = type == VDIR.rawValue
                if type == nil || error != 0 {
                    guard let r = resolve(fd, name: Array(name), type: type, error: error, mtime: mtime, dev: dev) else { continue }
                    if !r.ok { ok = false }
                    (isDir, mtime, dev) = (r.isDir, r.mtime, r.dev)
                }
                path.removeSubrange(base...)
                path.append(contentsOf: name)
                if isDir && rules.roots.contains(path) { continue }  // walked by its own start
                path.withUnsafeBufferPointer { pb in
                    _ = builder.append(pathBytes: pb, kind: isDir ? .directory : .file, mtime: mtime, titleBytes: nil)
                }
                guard isDir, dev == dir.dev else { continue }  // §6.10: never onto another device
                let nameSlice = path[base...]
                if rules.skipsContents(path: path[...], name: nameSlice) { continue }
                if rules.needsTagCheck(nameSlice) && fstatat(fd, Array(nameSlice) + [0], "CACHEDIR.TAG") { continue }
                children.append(Dir(path: path, dev: dir.dev))
            }
        }
        return ok
    }

    /// `dir/` — or `/` itself for the root `/`, whose children are `/name`, not `//name`.
    static func childPrefix(_ dir: [UInt8]) -> [UInt8] { dir == [0x2F] ? dir : dir + [0x2F] }

    struct Resolved {
        let isDir: Bool
        let mtime: Int64
        let dev: Int32
        /// False when the entry's attributes could not be read at all (reported, §6.7).
        let ok: Bool
    }

    /// One bulk entry's type: as returned, or — when the kernel flagged an error or
    /// left the type out — re-read with `fstatat`, so a directory is never indexed
    /// as a file and left undescended. Nil when the entry has vanished.
    static func resolve(_ dirfd: Int32, name: [UInt8], type: UInt32?, error: UInt32, mtime: Int64, dev: Int32) -> Resolved? {
        if let type, error == 0 { return Resolved(isDir: type == VDIR.rawValue, mtime: mtime, dev: dev, ok: true) }
        var st = stat()
        let rc = (name + [0]).withUnsafeBufferPointer {
            Darwin.fstatat(dirfd, UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self), &st, AT_SYMLINK_NOFOLLOW)
        }
        guard rc == 0 else {
            if errno == ENOENT { return nil }
            return Resolved(isDir: false, mtime: mtime, dev: dev, ok: false)
        }
        return Resolved(isDir: st.st_mode & S_IFMT == S_IFDIR, mtime: Int64(st.st_mtimespec.tv_sec), dev: st.st_dev, ok: true)
    }

    struct Attrs {
        let isDir: Bool
        let mtime: Int64
        let dev: Int32
    }

    /// `lstat`: never follows a symbolic link (§6.9). Works past MAXPATHLEN.
    static func lstatAttrs(_ path: String) -> Attrs? {
        var st = stat()
        guard at(path, { Darwin.fstatat($0, $1, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else { return nil }
        return Attrs(isDir: st.st_mode & S_IFMT == S_IFDIR, mtime: Int64(st.st_mtimespec.tv_sec), dev: st.st_dev)
    }

    static func exists(_ path: String) -> Bool { lstatAttrs(path) != nil }

    /// Calls `body(dirfd, relative)` for `path`: `(AT_FDCWD, path)` when the path fits
    /// one syscall, else the parent opened by `openPath` and the last component — so
    /// a path of 1,024 bytes or more is no different from a short one (§6.7).
    /// Returns -1 with `errno` set when the parent cannot be opened.
    static func at(_ path: String, _ body: (Int32, UnsafePointer<CChar>) -> Int32) -> Int32 {
        let bytes = Array(path.utf8)
        if bytes.count < Int(MAXPATHLEN) { return body(AT_FDCWD, path) }
        guard let slash = bytes.lastIndex(of: 0x2F) else { return body(AT_FDCWD, path) }
        let fd = openPath(Array(bytes[..<max(1, slash)]), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        defer { let e = errno; close(fd); errno = e }
        return (Array(bytes[(slash + 1)...]) + [0]).withUnsafeBufferPointer {
            body(fd, UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self))
        }
    }

    /// `open` of an absolute path given as bytes. A path of MAXPATHLEN bytes or more
    /// fails `ENAMETOOLONG` in one call, so it is opened in pieces of whole
    /// components with `openat`. Returns -1 with `errno` set on failure.
    static func openPath(_ path: [UInt8], _ flags: Int32) -> Int32 {
        let limit = Int(MAXPATHLEN) - 1
        var fd = AT_FDCWD
        var start = 0
        while true {
            var end = path.count
            if end - start > limit {
                end = start + limit
                while end > start && path[end] != 0x2F { end -= 1 }
                if end == start { if fd != AT_FDCWD { close(fd) }; errno = ENAMETOOLONG; return -1 }
            }
            let last = end == path.count
            let next = (Array(path[start..<end]) + [0]).withUnsafeBufferPointer {
                openat(fd, UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self),
                       last ? flags : O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            }
            if fd != AT_FDCWD { let e = errno; close(fd); errno = e }
            if next < 0 || last { return next }
            fd = next
            start = end + 1
        }
    }

    /// Whether `<dirfd>/<name>/<file>` exists.
    private static func fstatat(_ dirfd: Int32, _ name: [UInt8], _ file: String) -> Bool {
        var rel = Array(name.dropLast())
        rel.append(0x2F)
        rel += Array(file.utf8)
        rel.append(0)
        var st = stat()
        return rel.withUnsafeBufferPointer {
            Darwin.fstatat(dirfd, UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self), &st, AT_SYMLINK_NOFOLLOW) == 0
        }
    }
}

extension CorpusBuilder {
    @discardableResult
    mutating func append(pathBytes: [UInt8], kind: ItemKind, mtime: Int64) -> Bool {
        pathBytes.withUnsafeBufferPointer { append(pathBytes: $0, kind: kind, mtime: mtime, titleBytes: nil) }
    }
}

