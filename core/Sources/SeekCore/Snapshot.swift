// The snapshot (docs/ARCHITECTURE.md §6.5): a cache of one corpus plus what the
// watcher needs to resume (§6.6), in one versioned binary file.
//
// Layout (native little-endian, arm64):
//   header, 96 bytes: magic "SEEKSNAP", version u32, record stride u32, parent
//     stride u32, reserved u32, then u64 lengths of meta, raw, folded, and u64
//     counts of records, parents, then a u64 checksum, then zeros;
//   meta (JSON, `SnapshotMeta`), raw, folded, records, parents — back to back.
// The checksum covers the header (with the checksum field zero) and every section.
// Writes go to a temp file in the same directory and are renamed over the old one.
// A load never trusts the file: sizes must add up to the file size exactly, the
// checksum must match, and every offset and length in every record is checked
// against the buffer it points into before the matcher's unsafe code sees it.

import Foundation

public struct SnapshotMeta: Codable, Sendable, Equatable {
    public var scope: Scope
    public var lastFullScan: Date
    /// The last FSEvents event id whose changes the corpus contains.
    public var eventId: UInt64
    /// `FSEventsCopyUUIDForDevice` of the first root's device when written.
    public var volumeUUID: String?
    public var unreadable: [String]

    public init(scope: Scope, lastFullScan: Date, eventId: UInt64, volumeUUID: String?, unreadable: [String]) {
        self.scope = scope
        self.lastFullScan = lastFullScan
        self.eventId = eventId
        self.volumeUUID = volumeUUID
        self.unreadable = unreadable
    }
}

public enum SeekPaths {
    /// `$SEEK_HOME/index.snapshot`, else `~/Library/Caches/Seek/index.snapshot` (§3).
    public static func snapshot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["SEEK_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home).appendingPathComponent("index.snapshot")
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/Seek/index.snapshot")
    }
}

public enum Snapshot {
    static let magic = Array("SEEKSNAP".utf8)
    public static let version: UInt32 = 1
    static let headerSize = 96

    public struct Loaded: Sendable {
        public let corpus: Corpus
        public let meta: SnapshotMeta
    }

    // MARK: write

    public static func write(_ corpus: Corpus, meta: SnapshotMeta, to url: URL) throws {
        let metaBytes = try JSONEncoder().encode(meta)
        var header = [UInt8](repeating: 0, count: headerSize)
        func put<T: FixedWidthInteger>(_ v: T, at o: Int) {
            withUnsafeBytes(of: v.littleEndian) { for (k, b) in $0.enumerated() { header[o + k] = b } }
        }
        header.replaceSubrange(0..<8, with: magic)
        put(version, at: 8)
        put(UInt32(MemoryLayout<EntryRecord>.stride), at: 12)
        put(UInt32(MemoryLayout<ParentRecord>.stride), at: 16)
        put(UInt64(metaBytes.count), at: 24)
        put(UInt64(corpus.raw.count), at: 32)
        put(UInt64(corpus.folded.count), at: 40)
        put(UInt64(corpus.records.count), at: 48)
        put(UInt64(corpus.parents.count), at: 56)
        let h = header
        let sum = metaBytes.withUnsafeBytes { mb in
            corpus.raw.withUnsafeBytes { rb in
                corpus.folded.withUnsafeBytes { fb in
                    checksum(header: h, sections: [mb, rb, fb], records: corpus.records, parents: corpus.parents)
                }
            }
        }
        put(sum, at: 64)

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp-\(getpid())")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SnapshotError("cannot create \(tmp.path): errno \(errno)") }
        var ok = false
        defer {
            close(fd)
            if !ok { unlink(tmp.path) }
        }
        func emit(_ b: UnsafeRawBufferPointer) throws {
            var off = 0
            while off < b.count {
                let n = Darwin.write(fd, b.baseAddress! + off, b.count - off)
                if n <= 0 { throw SnapshotError("write failed: errno \(errno)") }
                off += n
            }
        }
        try header.withUnsafeBytes(emit)
        try metaBytes.withUnsafeBytes(emit)
        try corpus.raw.withUnsafeBytes(emit)
        try corpus.folded.withUnsafeBytes(emit)
        try corpus.records.withUnsafeBytes(emit)
        try corpus.parents.withUnsafeBytes(emit)
        guard rename(tmp.path, url.path) == 0 else { throw SnapshotError("rename failed: errno \(errno)") }
        ok = true
    }

    // MARK: load

    /// The snapshot at `url`, or the reason it cannot be used. Never crashes on a
    /// bad file and never returns data that failed a check.
    public static func load(_ url: URL) -> Result<Loaded, SnapshotError> {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return .failure(SnapshotError(errno == ENOENT ? "no snapshot" : "cannot open: errno \(errno)")) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return .failure(SnapshotError("cannot stat")) }
        let fileSize = Int(st.st_size)
        guard fileSize >= headerSize else { return .failure(SnapshotError("truncated: \(fileSize) bytes, header needs \(headerSize)")) }
        var header = [UInt8](repeating: 0, count: headerSize)
        guard readFully(fd, &header, at: 0) else { return .failure(SnapshotError("cannot read header")) }
        func get<T: FixedWidthInteger>(_ o: Int, _: T.Type) -> T {
            header.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: T.self)) }
        }
        guard Array(header[0..<8]) == magic else { return .failure(SnapshotError("not a snapshot (bad magic)")) }
        let ver = get(8, UInt32.self)
        guard ver == version else { return .failure(SnapshotError("format version \(ver), this build reads \(version)")) }
        guard get(12, UInt32.self) == MemoryLayout<EntryRecord>.stride, get(16, UInt32.self) == MemoryLayout<ParentRecord>.stride else {
            return .failure(SnapshotError("record layout differs from this build"))
        }
        let metaLen = get(24, UInt64.self)
        let rawLen = get(32, UInt64.self)
        let foldLen = get(40, UInt64.self)
        let recCount = get(48, UInt64.self)
        let parCount = get(56, UInt64.self)
        let stored = get(64, UInt64.self)
        // Every length is bounded by the file size before any arithmetic or allocation.
        let fs = UInt64(fileSize)
        guard metaLen <= fs, rawLen <= fs, foldLen <= fs, recCount <= fs / UInt64(MemoryLayout<EntryRecord>.stride),
              parCount <= fs / UInt64(MemoryLayout<ParentRecord>.stride) else {
            return .failure(SnapshotError("section length exceeds the file"))
        }
        let recBytes = recCount * UInt64(MemoryLayout<EntryRecord>.stride)
        let parBytes = parCount * UInt64(MemoryLayout<ParentRecord>.stride)
        let expected = UInt64(headerSize) + metaLen + rawLen + foldLen + recBytes + parBytes
        guard expected == fs else {
            return .failure(SnapshotError("truncated or oversized: header implies \(expected) bytes, file has \(fileSize)"))
        }
        guard rawLen < UInt64(UInt32.max), foldLen < UInt64(UInt32.max), parCount < UInt64(UInt32.max) else {
            return .failure(SnapshotError("buffer exceeds 32-bit offsets"))
        }
        var off = headerSize
        var metaBytes = [UInt8](repeating: 0, count: Int(metaLen))
        guard readFully(fd, &metaBytes, at: off) else { return .failure(SnapshotError("cannot read meta")) }
        off += Int(metaLen)
        guard let raw: [UInt8] = readArray(fd, count: Int(rawLen), at: off) else { return .failure(SnapshotError("cannot read paths")) }
        off += Int(rawLen)
        guard let folded: [UInt8] = readArray(fd, count: Int(foldLen), at: off) else { return .failure(SnapshotError("cannot read folded")) }
        off += Int(foldLen)
        guard let records: [EntryRecord] = readArray(fd, count: Int(recCount), at: off) else { return .failure(SnapshotError("cannot read records")) }
        off += Int(recBytes)
        guard let parents: [ParentRecord] = readArray(fd, count: Int(parCount), at: off) else { return .failure(SnapshotError("cannot read parents")) }

        var zeroed = header
        for k in 64..<72 { zeroed[k] = 0 }
        let sum = metaBytes.withUnsafeBytes { mb in
            raw.withUnsafeBytes { rb in
                folded.withUnsafeBytes { fb in
                    checksum(header: zeroed, sections: [mb, rb, fb], records: records, parents: parents)
                }
            }
        }
        guard sum == stored else { return .failure(SnapshotError("checksum mismatch")) }
        if let bad = firstInvalidRecord(raw: raw.count, folded: folded.count, records: records, parents: parents) {
            return .failure(SnapshotError(bad))
        }
        guard let meta = try? JSONDecoder().decode(SnapshotMeta.self, from: Data(metaBytes)) else {
            return .failure(SnapshotError("metadata unreadable"))
        }
        return .success(Loaded(corpus: Corpus(raw: raw, folded: folded, records: records, parents: parents), meta: meta))
    }

    /// The first structural fault that would let the matcher read out of bounds, or nil.
    static func firstInvalidRecord(raw: Int, folded: Int, records: [EntryRecord], parents: [ParentRecord]) -> String? {
        for (i, p) in parents.enumerated() where Int(p.foldOffset) + Int(p.foldLength) > folded {
            return "parent \(i) points outside the folded buffer"
        }
        let chunk = 65_536
        let chunks = (records.count + chunk - 1) / chunk
        var bad = [Int](repeating: -1, count: chunks)
        let nPar = parents.count
        records.withUnsafeBufferPointer { rb in
            bad.withUnsafeMutableBufferPointer { out in
                // Invariant: iteration c writes only out[c].
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    for i in (c * chunk)..<min(rb.count, (c + 1) * chunk) {
                        let r = rb[i]
                        let ro = Int(r.rawOffset)
                        if ro + Int(r.pathLength) > raw || ro + Int(r.titleStart) + Int(r.titleLength) > raw
                            || Int(r.nameOffset) + Int(r.nameLength) > folded || Int(r.parent) >= nPar || r.kind > 2
                            || r.pathLength == 0 {
                            out[c] = i
                            return
                        }
                    }
                }
            }
        }
        if let i = bad.first(where: { $0 >= 0 }) { return "record \(i) points outside its buffers" }
        return nil
    }

    // MARK: checksum

    /// A 64-bit hash of the header and every section, computed in parallel 1 MiB
    /// chunks. Not cryptographic: it detects bit rot and truncation, and bounds
    /// checks (not the hash) are what keep a crafted file from reading out of bounds.
    static func checksum(header: [UInt8], sections: [UnsafeRawBufferPointer], records: [EntryRecord], parents: [ParentRecord]) -> UInt64 {
        var parts: [UInt64] = header.withUnsafeBytes { [hash($0)] }
        for s in sections { parts.append(hash(s)) }
        parts.append(records.withUnsafeBytes { hash($0) })
        parts.append(parents.withUnsafeBytes { hash($0) })
        return parts.withUnsafeBytes { hashChunk($0, seed: 0x5EEC) }
    }

    static func hash(_ b: UnsafeRawBufferPointer) -> UInt64 {
        let size = 1 << 20
        let n = (b.count + size - 1) / size
        if n <= 1 { return hashChunk(b, seed: UInt64(b.count)) }
        var hs = [UInt64](repeating: 0, count: n)
        hs.withUnsafeMutableBufferPointer { out in
            // Invariant: iteration c reads b[c*size ..< min(count, (c+1)*size)] and writes out[c].
            DispatchQueue.concurrentPerform(iterations: n) { c in
                let lo = c * size
                out[c] = hashChunk(UnsafeRawBufferPointer(rebasing: b[lo..<min(b.count, lo + size)]), seed: UInt64(c))
            }
        }
        return hs.withUnsafeBytes { hashChunk($0, seed: UInt64(b.count)) }
    }

    /// Four independent multiply–rotate lanes over 8-byte words, then the tail.
    static func hashChunk(_ b: UnsafeRawBufferPointer, seed: UInt64) -> UInt64 {
        let p1: UInt64 = 0x9E37_79B1_85EB_CA87
        let p2: UInt64 = 0xC2B2_AE3D_27D4_EB4F
        var l0 = seed &+ p1, l1 = seed &+ p2, l2 = seed ^ p1, l3 = seed &- p2
        @inline(__always) func mix(_ l: UInt64, _ w: UInt64) -> UInt64 {
            let x = (l ^ w) &* p1
            return ((x << 31) | (x >> 33)) &* p2
        }
        var i = 0
        let n = b.count
        guard let base = b.baseAddress else { return seed ^ p2 }
        while i + 32 <= n {
            l0 = mix(l0, base.loadUnaligned(fromByteOffset: i, as: UInt64.self))
            l1 = mix(l1, base.loadUnaligned(fromByteOffset: i + 8, as: UInt64.self))
            l2 = mix(l2, base.loadUnaligned(fromByteOffset: i + 16, as: UInt64.self))
            l3 = mix(l3, base.loadUnaligned(fromByteOffset: i + 24, as: UInt64.self))
            i += 32
        }
        var h = mix(mix(mix(mix(UInt64(n), l0), l1), l2), l3)
        while i < n {
            h = mix(h, UInt64(base.load(fromByteOffset: i, as: UInt8.self)) | UInt64(i) << 8)
            i += 1
        }
        return h ^ (h >> 29)
    }

    // MARK: io

    private static func readFully(_ fd: Int32, _ buf: inout [UInt8], at offset: Int) -> Bool {
        buf.withUnsafeMutableBytes { preadFully(fd, $0, at: offset) }
    }

    private static func preadFully(_ fd: Int32, _ b: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        var done = 0
        while done < b.count {
            let n = pread(fd, b.baseAddress! + done, b.count - done, off_t(offset + done))
            if n <= 0 { return false }
            done += n
        }
        return true
    }

    /// `count` elements of POD type `T` read straight into a new array's storage.
    private static func readArray<T>(_ fd: Int32, count: Int, at offset: Int) -> [T]? {
        var ok = true
        let a = [T](unsafeUninitializedCapacity: count) { buf, initialized in
            // Invariant: T is a plain-old-data record (integers only), so any bytes
            // are a valid value; the buffer holds exactly `count` elements.
            ok = count == 0 || preadFully(fd, UnsafeMutableRawBufferPointer(buf), at: offset)
            initialized = ok ? count : 0
        }
        return ok ? a : nil
    }
}

public struct SnapshotError: Error, Sendable, Equatable, CustomStringConvertible {
    public let reason: String
    init(_ reason: String) { self.reason = reason }
    public var description: String { reason }
}
