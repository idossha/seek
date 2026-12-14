// Pins §3: fold, token and word start. Expected values are spelled out from the
// contract's own examples (`Dörrfeld`, `Dorrfeld`, `DÖRRFELD`, precomposed and
// decomposed) and from the Unicode code points written into each literal.
// Fold properties over generated strings are PropertyTests.
// Reproduce: swift test --package-path core --filter FoldTests
// Ranking that depends on folding is the relevance evaluation (G5). 2026-12-13.

import XCTest
@testable import SeekCore

final class FoldTests: XCTestCase {
    /// §3: precomposed, decomposed, unaccented and upper-case spellings fold to the
    /// same bytes.
    func testFoldEquivalence() {
        let precomposed = "D\u{00F6}rrfeld"          // ö as one scalar
        let decomposed = "Do\u{0308}rrfeld"          // o + COMBINING DIAERESIS
        let spellings = [precomposed, decomposed, "Dorrfeld", "D\u{00D6}RRFELD", "DO\u{0308}RRFELD", "dorrfeld"]
        // The two inputs really differ at the byte level, or this test proves nothing.
        XCTAssertNotEqual(Array(precomposed.utf8), Array(decomposed.utf8))
        let expected = Array("dorrfeld".utf8)
        for s in spellings {
            XCTAssertEqual(Fold.fold(s), expected, "fold(\(s.unicodeScalars.map { String($0.value, radix: 16) }))")
        }
        XCTAssertEqual(Fold.fold("Vörösvári"), Array("vorosvari".utf8))
        XCTAssertEqual(Fold.fold("Ångström"), Array("angstrom".utf8))
    }

    /// §3: tokens split on whitespace; order is the caller's business.
    func testTokens() {
        XCTAssertEqual(Fold.tokens("  Tavrin\t2018  "), [Array("tavrin".utf8), Array("2018".utf8)])
        XCTAssertEqual(Fold.tokens("   "), [])
    }

    /// §3: word starts — first character, after `/ _ - . space ( [`, and at a
    /// lower→upper transition of the unfolded text; offsets are UTF-16 of the source.
    func testWordStartsAndOffsets() {
        let text = "fooBar_baz-q.r s(t[u Fro\u{0308}rest"
        var starts: [Int] = []
        var offsets: [Int] = []
        var s = text
        s.withUTF8 { src in
            Fold.fold(src) { _, u16, ws in
                offsets.append(u16)
                if ws { starts.append(u16) }
            }
        }
        // f=0, B=3 (camel), b=7 after _, q=11 after -, r=13 after ., s=15 after space,
        // t=17 after (, u=19 after [, F=21 after space.
        XCTAssertEqual(starts, [0, 3, 7, 11, 13, 15, 17, 19, 21])
        // The decomposed ö (o at 23, U+0308 at 24) yields one folded byte at offset 23;
        // `r` comes from offset 25.
        XCTAssertEqual(Array(offsets.suffix(5)), [23, 25, 26, 27, 28])
    }
}
