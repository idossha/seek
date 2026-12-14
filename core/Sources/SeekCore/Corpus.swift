// Flat corpus storage (docs/ARCHITECTURE.md §6.3) and immutable generations (§6.4).
//
// A corpus is four contiguous buffers and nothing else:
//   raw      — each entry's path bytes exactly as given, followed (apps only) by
//              its display-name bytes;
//   folded   — each entry's folded name, and each distinct parent directory's
//              folded path, stored once;
//   records  — one fixed-width `EntryRecord` per entry;
//   parents  — one fixed-width `ParentRecord` per distinct parent directory.
// Records and parents are plain old data (offsets, masks, integers), so all four
// buffers can be written to a snapshot and read back (or mapped) as-is by M2.
// Parents are shared because siblings share them: a query matches each distinct
// parent once (§5.8), and the folded buffer holds ~25 bytes per entry, not ~80.

import Foundation

/// Fixed-width per-entry record: offsets into the byte buffers plus the
/// precomputed match data the hot loop reads.
public struct EntryRecord: Sendable, Equatable {
    /// Character-presence mask (`Fold.maskBit`) of the folded name.
    public var nameMask: UInt64
    /// Hashed set of adjacent folded-name byte pairs (`Fold.bigramBit`).
    public var nameBigrams: UInt64
    /// Character-presence mask of the folded name bytes that begin a word.
    public var nameStartChars: UInt64
    /// Bit j set when folded name byte j (j < 64) is a word start (§3, unfolded rules).
    public var nameStarts: UInt64
    /// Modification time, seconds since 1970 (§5.7 tie-break).
    public var mtime: Int64
    /// Folded name: `folded[nameOffset ..< nameOffset + nameLength]`.
    public var nameOffset: UInt32
    public var rawOffset: UInt32
    /// Index into `Corpus.parents`.
    public var parent: UInt32
    public var nameLength: UInt16
    public var pathLength: UInt16
    /// Title bytes start, relative to `rawOffset` (inside the path for files and
    /// directories; just after it for an app with a display name).
    public var titleStart: UInt16
    public var titleLength: UInt16
    /// `ItemKind` as 0 app, 1 directory, 2 file.
    public var kind: UInt8
    /// bit 0: the name is hidden (starts with `.`); bit 1: an ancestor is hidden.
    public var flags: UInt8
    /// Number of `/` in the path before the name, saturating at 255.
    public var depth: UInt8
}

/// Fixed-width record of one distinct parent directory.
public struct ParentRecord: Sendable, Equatable {
    public var mask: UInt64
    /// Folded parent path (no trailing `/`): `folded[foldOffset ..< foldOffset + foldLength]`.
    public var foldOffset: UInt32
    public var foldLength: UInt16
}

extension ItemKind {
    var code: UInt8 {
        switch self { case .app: return 0; case .directory: return 1; case .file: return 2 }
    }
    init(code: UInt8) {
        switch code { case 0: self = .app; case 1: self = .directory; default: self = .file }
    }
}

/// Mutable accumulator. One per thread while walking; combine with
/// `append(contentsOf:)`, then `freeze()` into an immutable generation.
public struct CorpusBuilder: Sendable {
    public private(set) var raw: [UInt8] = []
    public private(set) var folded: [UInt8] = []
    public private(set) var records: [EntryRecord] = []
    public private(set) var parents: [ParentRecord] = []
    private var parentIndex: [[UInt8]: UInt32] = [:]
    private var lastParent: [UInt8] = []
    private var lastParentID: UInt32 = 0

    public init(reservingCapacity entries: Int = 0) {
        raw.reserveCapacity(entries * 82)
        folded.reserveCapacity(entries * 30)
        records.reserveCapacity(entries)
    }

    public var count: Int { records.count }

    /// Appends one entry. `title` is an app's display name when it differs from the
    /// last component; nil means the last component. Returns false (and appends
    /// nothing) for a path that is not absolute, ends in `/`, or exceeds the
    /// record's field widths.
    @discardableResult
    public mutating func append(path: String, kind: ItemKind, mtime: Int64, title: String? = nil) -> Bool {
        var p = path
        return p.withUTF8 { pb in
            guard var t = title else { return append(pathBytes: pb, kind: kind, mtime: mtime, titleBytes: nil) }
            return t.withUTF8 { tb in append(pathBytes: pb, kind: kind, mtime: mtime, titleBytes: tb) }
        }
    }

    @discardableResult
    public mutating func append(
        pathBytes pb: UnsafeBufferPointer<UInt8>,
        kind: ItemKind,
        mtime: Int64,
        titleBytes tb: UnsafeBufferPointer<UInt8>?
    ) -> Bool {
        let n = pb.count
        guard n >= 1, n <= 4095, pb[0] == 0x2F, n == 1 || pb[n - 1] != 0x2F else { return false }
        var nameStart = n
        while nameStart > 0 && pb[nameStart - 1] != 0x2F { nameStart -= 1 }
        if n == 1 { nameStart = 0 }  // the root `/` is named `/` (a root is an entry, §6.1)
        let titleLen = tb?.count ?? (n - nameStart)
        guard titleLen > 0, titleLen <= 1023 else { return false }
        guard raw.count + n + titleLen < Int(UInt32.max), folded.count + 4 * (n + titleLen) < Int(UInt32.max) else {
            return false
        }
        let titleBuf = tb ?? UnsafeBufferPointer(rebasing: pb[nameStart..<n])

        // Folded name first: it can still be rejected without side effects.
        let nameOffset = folded.count
        var nameMask: UInt64 = 0
        var nameStarts: UInt64 = 0
        var bigrams: UInt64 = 0
        var startChars: UInt64 = 0
        var prev: UInt8 = 0
        Fold.fold(titleBuf) { b, _, ws in
            let j = folded.count - nameOffset
            if ws {
                if j < 64 { nameStarts |= 1 << UInt64(j) }
                startChars |= Fold.maskBit(b)
            }
            if j > 0 { bigrams |= Fold.bigramBit(prev, b) }
            folded.append(b)
            nameMask |= Fold.maskBit(b)
            prev = b
        }
        if folded.count == nameOffset {
            // Only combining marks: nothing folds, but the entry must still exist (§6.1:
            // "not found" must be explainable). Fall back to the raw bytes, lowercased.
            for (j, b) in titleBuf.enumerated() {
                let f = b >= 0x41 && b <= 0x5A ? b | 0x20 : b
                if j == 0 { nameStarts |= 1; startChars |= Fold.maskBit(f) }
                if j > 0 { bigrams |= Fold.bigramBit(prev, f) }
                folded.append(f)
                nameMask |= Fold.maskBit(f)
                prev = f
            }
        }
        let nameLength = folded.count - nameOffset
        guard nameLength > 0, nameLength <= Int(UInt16.max) else {
            folded.removeLast(nameLength)
            return false
        }
        guard let parent = parentID(UnsafeBufferPointer(rebasing: pb[0..<max(1, nameStart - 1)])) else {
            folded.removeLast(nameLength)
            return false
        }

        var depth = 0
        var flags: UInt8 = titleBuf[0] == 0x2E ? 1 : 0
        for k in 0..<nameStart where pb[k] == 0x2F {
            depth += 1
            if k + 1 < nameStart && pb[k + 1] == 0x2E { flags |= 2 }
        }
        let rawOffset = raw.count
        raw.append(contentsOf: pb)
        if let tb { raw.append(contentsOf: tb) }
        records.append(EntryRecord(
            nameMask: nameMask,
            nameBigrams: bigrams,
            nameStartChars: startChars,
            nameStarts: nameStarts,
            mtime: mtime,
            nameOffset: UInt32(nameOffset),
            rawOffset: UInt32(rawOffset),
            parent: parent,
            nameLength: UInt16(nameLength),
            pathLength: UInt16(n),
            titleStart: UInt16(tb == nil ? nameStart : n),
            titleLength: UInt16(titleLen),
            kind: kind.code,
            flags: flags,
            depth: UInt8(min(depth, 255))
        ))
        return true
    }

    /// The shared parent record for raw parent bytes (`/` for a top-level entry).
    private mutating func parentID(_ pb: UnsafeBufferPointer<UInt8>) -> UInt32? {
        // Walk order makes siblings consecutive, so the last parent usually matches.
        if !parents.isEmpty && lastParent.elementsEqual(pb) { return lastParentID }
        let key = Array(pb)
        if let id = parentIndex[key] {
            lastParent = key
            lastParentID = id
            return id
        }
        let off = folded.count
        var mask: UInt64 = 0
        Fold.fold(pb) { b, _, _ in
            folded.append(b)
            mask |= Fold.maskBit(b)
        }
        let len = folded.count - off
        guard len <= Int(UInt16.max), parents.count < Int(UInt32.max) else {
            folded.removeLast(len)
            return nil
        }
        let id = UInt32(parents.count)
        parents.append(ParentRecord(mask: mask, foldOffset: UInt32(off), foldLength: UInt16(len)))
        parentIndex[key] = id
        lastParent = key
        lastParentID = id
        return id
    }

    /// Appends every entry of `other` (e.g. a per-thread builder) after this one's.
    public mutating func append(contentsOf other: CorpusBuilder) {
        let rawBase = UInt32(raw.count)
        let foldBase = UInt32(folded.count)
        let parentBase = UInt32(parents.count)
        raw.append(contentsOf: other.raw)
        folded.append(contentsOf: other.folded)
        for var p in other.parents {
            p.foldOffset += foldBase
            parents.append(p)
        }
        records.reserveCapacity(records.count + other.records.count)
        for var r in other.records {
            r.rawOffset += rawBase
            r.nameOffset += foldBase
            r.parent += parentBase
            records.append(r)
        }
        for (k, v) in other.parentIndex where parentIndex[k] == nil {
            parentIndex[k] = v + parentBase
        }
    }

    /// An immutable generation sharing this builder's buffers (copy-on-write: no copy
    /// unless the builder is appended to afterwards).
    public func freeze() -> Corpus {
        Corpus(raw: raw, folded: folded, records: records, parents: parents)
    }
}

/// An immutable generation (§6.4). Safe to search from any number of threads;
/// replacing it is a reference swap by its owner.
public final class Corpus: Sendable {
    public let raw: [UInt8]
    public let folded: [UInt8]
    public let records: [EntryRecord]
    public let parents: [ParentRecord]

    public init(raw: [UInt8], folded: [UInt8], records: [EntryRecord], parents: [ParentRecord]) {
        self.raw = raw
        self.folded = folded
        self.records = records
        self.parents = parents
    }

    public var count: Int { records.count }

    public func path(_ i: Int) -> String {
        let r = records[i]
        let o = Int(r.rawOffset)
        return String(decoding: raw[o..<(o + Int(r.pathLength))], as: UTF8.self)
    }

    public func title(_ i: Int) -> String {
        let r = records[i]
        let o = Int(r.rawOffset) + Int(r.titleStart)
        return String(decoding: raw[o..<(o + Int(r.titleLength))], as: UTF8.self)
    }

    public func kind(_ i: Int) -> ItemKind { ItemKind(code: records[i].kind) }
}
