// Fold, token and word start (docs/ARCHITECTURE.md §3).
//
// Folding works scalar by scalar so every folded byte can be traced back to the
// UTF-16 offset of the unfolded scalar it came from (titleMatches, §4) and to
// whether that scalar is a word start (evaluated on the unfolded text, §3).

import Foundation

public enum Fold {
    /// The folded UTF-8 bytes of `text`: canonical decomposition, combining marks
    /// removed, lowercased (§3).
    public static func fold(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        var s = text
        s.withUTF8 { src in
            out.reserveCapacity(src.count)
            fold(src) { b, _, _ in out.append(b) }
        }
        return out
    }

    /// Query tokens: whitespace-separated, each folded (§3). Empty tokens dropped.
    public static func tokens(_ query: String) -> [[UInt8]] {
        query.split(whereSeparator: { $0.isWhitespace }).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// Word-start separators of §3: `/ _ - . space ( [`.
    @inline(__always)
    static func isSeparator(_ b: UInt8) -> Bool {
        switch b {
        case 0x2F, 0x5F, 0x2D, 0x2E, 0x20, 0x28, 0x5B: return true
        default: return false
        }
    }

    /// Bit of the 64-bit character-presence mask for a folded byte.
    @inline(__always)
    static func maskBit(_ b: UInt8) -> UInt64 {
        switch b {
        case 0x61...0x7A: return 1 << UInt64(b - 0x61)
        case 0x30...0x39: return 1 << UInt64(26 + b - 0x30)
        case 0x2E: return 1 << 36
        case 0x2D: return 1 << 37
        case 0x5F: return 1 << 38
        case 0x20: return 1 << 39
        case 0x80...: return 1 << 63
        default: return 1 << 62
        }
    }

    /// Bit of the 64-bit hashed set of adjacent byte pairs.
    @inline(__always)
    static func bigramBit(_ a: UInt8, _ b: UInt8) -> UInt64 {
        let h = (UInt32(a) &* 251 &+ UInt32(b)) &* 2_654_435_761
        return 1 << UInt64(h >> 26)
    }

    static func mask(_ bytes: [UInt8]) -> UInt64 {
        bytes.reduce(0) { $0 | maskBit($1) }
    }

    /// Folds UTF-8 `src`, calling `sink(byte, utf16Offset, isWordStart)` once per
    /// folded byte. `utf16Offset` is the offset of the source scalar in the unfolded
    /// text; `isWordStart` is true only on the first byte of a word-start scalar.
    /// Invalid UTF-8 bytes pass through unchanged, one UTF-16 unit per maximal
    /// invalid subsequence (as `String(decoding:)` counts them).
    @inline(__always)
    static func fold(_ src: UnsafeBufferPointer<UInt8>, _ sink: (UInt8, Int, Bool) -> Void) {
        var i = 0
        var u16 = 0
        var prevSep = true   // start of text is a word start
        var prevLower = false
        let n = src.count
        while i < n {
            let b = src[i]
            if b < 0x80 {
                let upper = b >= 0x41 && b <= 0x5A
                sink(upper ? b | 0x20 : b, u16, prevSep || (prevLower && upper))
                prevSep = isSeparator(b)
                prevLower = b >= 0x61 && b <= 0x7A
                i += 1
                u16 += 1
                continue
            }
            let (decoded, len) = decode(src, i)
            guard let scalar = decoded else {
                // A maximal invalid subsequence: its bytes pass through, and it is
                // one U+FFFD (one UTF-16 unit) in `String(decoding:)`, as in the title.
                for k in 0..<len { sink(src[i + k], u16, k == 0 && prevSep) }
                prevSep = false
                prevLower = false
                i += len
                u16 += 1
                continue
            }
            let props = scalar.properties
            if isMark(props.generalCategory) {
                // A combining mark folds to nothing and leaves the word state alone,
                // so `o` + U+0308 behaves exactly like `ö` and like `o`.
                i += len
                u16 += scalar.utf16.count
                continue
            }
            let ws = prevSep || (prevLower && props.isUppercase)
            var first = true
            for fb in foldedUTF8(scalar) {
                sink(fb, u16, first && ws)
                first = false
            }
            prevSep = false
            prevLower = props.isLowercase
            i += len
            u16 += scalar.utf16.count
        }
    }

    @inline(__always)
    private static func isMark(_ c: Unicode.GeneralCategory) -> Bool {
        c == .nonspacingMark || c == .spacingMark || c == .enclosingMark
    }

    /// Rare path (non-ASCII scalars): lowercase, decompose, drop marks.
    private static func foldedUTF8(_ scalar: Unicode.Scalar) -> [UInt8] {
        let decomposed = String(scalar).lowercased().decomposedStringWithCanonicalMapping
        var kept = String.UnicodeScalarView()
        for x in decomposed.unicodeScalars where !isMark(x.properties.generalCategory) {
            kept.append(x)
        }
        return Array(String(kept).utf8)
    }

    /// The scalar at `i` and its length, or nil and the length of the maximal
    /// invalid subsequence (Unicode §3.9, Table 3-7: overlongs, surrogates and
    /// values past U+10FFFF are invalid) — the rule `String(decoding:)` follows.
    private static func decode(_ src: UnsafeBufferPointer<UInt8>, _ i: Int) -> (Unicode.Scalar?, Int) {
        let b = src[i]
        let len: Int
        var v: UInt32
        var lo: UInt8 = 0x80, hi: UInt8 = 0xBF  // allowed range of the second byte
        switch b {
        case 0xC2...0xDF: len = 2; v = UInt32(b & 0x1F)
        case 0xE0: len = 3; v = UInt32(b & 0x0F); lo = 0xA0
        case 0xED: len = 3; v = UInt32(b & 0x0F); hi = 0x9F
        case 0xE1...0xEF: len = 3; v = UInt32(b & 0x0F)
        case 0xF0: len = 4; v = UInt32(b & 0x07); lo = 0x90
        case 0xF4: len = 4; v = UInt32(b & 0x07); hi = 0x8F
        case 0xF1...0xF3: len = 4; v = UInt32(b & 0x07)
        default: return (nil, 1)
        }
        for k in 1..<len {
            guard i + k < src.count else { return (nil, k) }
            let c = src[i + k]
            guard k == 1 ? (c >= lo && c <= hi) : (c & 0xC0 == 0x80) else { return (nil, k) }
            v = (v << 6) | UInt32(c & 0x3F)
        }
        return (Unicode.Scalar(v), len)
    }
}
