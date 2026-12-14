import XCTest
@testable import SeekAPI

final class SeekAPITests: XCTestCase {
    /// §4: a hit survives a JSON round trip unchanged, which is what `--ctl`
    /// and `seek-cli --json` rely on.
    func testHitRoundTripsThroughJSON() throws {
        let hit = SearchHit(
            kind: .file,
            path: "/Users/user/papers/Tavrin_2018_Precise.pdf",
            title: "Tavrin_2018_Precise.pdf",
            titleMatches: [0, 1, 2, 3, 4],
            score: 912,
            bundleID: nil
        )
        let data = try JSONEncoder().encode(hit)
        XCTAssertEqual(try JSONDecoder().decode(SearchHit.self, from: data), hit)
        XCTAssertEqual(hit.id, hit.path)
    }

    /// §4: `limit` defaults to 50.
    func testQueryDefaultLimit() {
        XCTAssertEqual(SearchQuery(text: "saf").limit, 50)
    }

    /// §4 additions (2026-12-13): JSON written before `scope`, `tier` and `modified`
    /// existed decodes with them nil, and a value without them encodes exactly as
    /// before, so older consumers and producers keep working in both directions.
    func testAdditiveFieldsAreAbsentInOldJSON() throws {
        let oldQuery = #"{"limit":50,"text":"saf"}"#
        let q = try JSONDecoder().decode(SearchQuery.self, from: Data(oldQuery.utf8))
        XCTAssertNil(q.scope)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        XCTAssertEqual(String(decoding: try enc.encode(SearchQuery(text: "saf")), as: UTF8.self), oldQuery)
        let oldHit = #"{"kind":"file","path":"/a/b.pdf","score":3,"title":"b.pdf","titleMatches":[0]}"#
        let h = try JSONDecoder().decode(SearchHit.self, from: Data(oldHit.utf8))
        XCTAssertNil(h.tier)
        XCTAssertNil(h.modified)
        XCTAssertEqual(String(decoding: try enc.encode(h), as: UTF8.self), oldHit)
    }

    /// The new fields round-trip, with the tier spelled as its §4 name.
    func testNewFieldsRoundTrip() throws {
        let hit = SearchHit(kind: .file, path: "/a/b.pdf", title: "b.pdf", tier: .partial,
                            modified: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONEncoder().encode(hit)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""tier":"partial""#))
        XCTAssertEqual(try JSONDecoder().decode(SearchHit.self, from: data), hit)
        let q = SearchQuery(text: "", limit: 10, scope: "~/papers")
        XCTAssertEqual(try JSONDecoder().decode(SearchQuery.self, from: JSONEncoder().encode(q)), q)
        XCTAssertEqual(HitTier.allCases.map(\.rawValue), ["strict", "typo", "partial"])
    }
}
