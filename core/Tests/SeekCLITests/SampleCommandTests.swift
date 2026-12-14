// `seek-cli sample` and `seek-cli query --sample` (docs/ARCHITECTURE.md §9) as a process: the sample
// is exactly `SyntheticTree.evaluationCorpus(entries:seed: 12)` (every path, in order, apps with
// their titles), and `query --sample` answers as the Engine over that corpus does — G1's target is
// rank 1 for `tavrin 2018` and the app is rank 1 for `saf` (§12) — writing nothing under SEEK_HOME.
// Where the numbers come from: the corpus is read back from SeekCore, not retyped; the expected
// ranks are §12's gate cases. Reproduce: swift test --package-path core --filter SampleCommandTests.
// The website's matcher is checked against these answers in website/tests (2026-12-14).

import Foundation
import SeekAPI
import SeekCore
import XCTest

final class SampleCommandTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-sample-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func run(_ args: [String]) throws -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("seek-cli")
        p.arguments = args
        p.environment = ["SEEK_HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testSampleIsTheEvaluationCorpusPrefix() throws {
        let (code, out) = try run(["sample", "--entries", "400"])
        XCTAssertEqual(code, 0)
        struct Item: Decodable { let kind: String; let path: String; let title: String?; let mtime: Int64 }
        struct File: Decodable { let entries: Int; let seed: Int; let count: Int; let items: [Item] }
        let file = try JSONDecoder().decode(File.self, from: Data(out.utf8))
        let corpus = SyntheticTree.evaluationCorpus(entries: 400, seed: 12)
        XCTAssertGreaterThan(corpus.count, 400, "has entries to check")
        XCTAssertEqual(file.count, corpus.count)
        XCTAssertEqual(file.items.map(\.path), (0..<corpus.count).map(corpus.path))
        XCTAssertEqual(file.items.map(\.kind), (0..<corpus.count).map { corpus.kind($0).rawValue })
        XCTAssertEqual(file.items.map(\.mtime), corpus.records.map(\.mtime))
        for (k, item) in file.items.enumerated() {
            XCTAssertEqual(item.title, corpus.kind(k) == .app ? corpus.title(k) : nil, item.path)
        }
        XCTAssertTrue(file.items.contains { $0.path == SyntheticTree.paper1 })
    }

    func testQuerySampleAnswersThroughTheEngine() throws {
        func top(_ words: [String]) throws -> SearchResponse {
            let (code, out) = try run(["query"] + words + ["--sample", "400", "--json"])
            XCTAssertEqual(code, 0, out)
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601  // printJSON's encoding
            return try dec.decode(SearchResponse.self, from: Data(out.utf8))
        }
        XCTAssertEqual(try top(["tavrin", "2018"]).hits.first?.path, SyntheticTree.paper1)
        XCTAssertEqual(try top(["tarvin"]).hits.first?.tier, .typo)
        let saf = try top(["saf"]).hits.first
        XCTAssertEqual(saf?.kind, .app)
        XCTAssertEqual(saf?.title, "Safari")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "writes nothing under SEEK_HOME")
    }
}
