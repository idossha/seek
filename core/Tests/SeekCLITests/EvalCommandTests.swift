// `seek-cli eval` (docs/ARCHITECTURE.md §9, §12) as a process: the built-in suite exits 0 and its
// JSON report decodes with one result per case; a cases file with a failing gate case exits 1;
// a missing or invalid cases file exits 2 with the reason; `--real` with a missing file stops
// before any index is opened. `--real` against an existing index is never run here — that is
// the owner's `scripts/e2e-real.sh` and `scripts/test.sh real` with a private cases file. The
// redaction those use is tested here with `--redact` on a temp cases file and the synthetic corpus,
// and `scripts/test.sh real` is run with `SEEK_EVAL_CASES` at a missing file to pin its SKIP.
// Where the numbers come from: the case counts are the suite's own; exit codes are §9's.
// Reproduce: swift test --package-path core --filter EvalCommandTests. 2026-12-14.

import Foundation
import SeekCore
import XCTest

final class EvalCommandTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-eval-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func run(_ args: [String], executable: URL? = nil, environment: [String: String] = [:]) throws -> (code: Int32, out: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("seek-cli")
        let p = Process()
        p.executableURL = executable ?? binary
        p.arguments = executable == nil ? ["eval"] + args : args
        p.environment = ["SEEK_HOME": dir.path, "PATH": "/usr/bin:/bin"].merging(environment) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testBuiltInSuitePassesAndReportsJSON() throws {
        let (code, out) = try run(["--json"])
        XCTAssertEqual(code, 0, out)
        let report = try JSONDecoder().decode(RelevanceReport.self, from: Data(out.utf8))
        XCTAssertEqual(report.results.count, try RelevanceSuite.builtIn().cases.count)
        XCTAssertEqual(report.gateFailures.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "writes nothing under SEEK_HOME")
    }

    func testFailingGateCaseExitsOne() throws {
        let file = dir.appendingPathComponent("cases.json")
        try Data(#"{"version": 1, "cases": [{"id": "w", "category": "c", "severity": "gate", "query": "saf", "expect": {"noHits": true}}]}"#.utf8)
            .write(to: file)
        let (code, out) = try run(["--cases", file.path])
        XCTAssertEqual(code, 1, out)
        XCTAssertTrue(out.contains("FAIL gate w"), out)
    }

    func testMissingOrInvalidCasesExitTwo() throws {
        let missing = dir.appendingPathComponent("none.json").path
        XCTAssertEqual(try run(["--cases", missing]).code, 2)
        let real = try run(["--real", "--cases", missing])
        XCTAssertEqual(real.code, 2)
        XCTAssertTrue(real.out.contains("no cases file"), real.out)
        let bad = dir.appendingPathComponent("bad.json")
        try Data(#"{"version": 1, "cases": []}"#.utf8).write(to: bad)
        let (code, out) = try run(["--cases", bad.path])
        XCTAssertEqual(code, 2)
        XCTAssertTrue(out.contains("no cases"), out)
    }

    /// §12: a redacted report names case ids, built-in categories and ranks — never a query, a path,
    /// a title or a category the cases file invented. Each private string below is planted where an
    /// unredacted report prints it (the control run shows they would appear).
    func testRedactKeepsQueriesPathsAndPrivateCategoriesOut() throws {
        let file = dir.appendingPathComponent("cases.json")
        try Data(#"""
            {"version": 1, "cases": [
              {"id": "R1", "category": "exact-words", "severity": "gate", "query": "tavrin 2018",
               "expect": {"path": "~/Research/reference_library/Marine-Ecology/Coral-Reefs/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf"}},
              {"id": "R2", "category": "zz-private-topic", "severity": "tracked", "query": "corsten",
               "expect": {"title": "Corsten_2016_Integrating-Reef-Survey-And-Remote-Sensing.pdf", "within": 1}},
              {"id": "R3", "category": "zz-private-topic", "severity": "tracked", "query": "saf",
               "expect": {"everyHitContains": ["zzprivateword"]}},
              {"id": "R4", "category": "zz-other-topic", "severity": "gate", "query": "quan 2024",
               "expect": {"noHits": true}}
            ]}
            """#.utf8).write(to: file)
        let control = try run(["--cases", file.path])
        for planted in ["corsten", "Corsten_", "zz-private-topic", "zzprivateword", "quan 2024"] {
            XCTAssertTrue(control.out.contains(planted), "control run prints \(planted)")
        }
        let (code, out) = try run(["--cases", file.path, "--redact"])
        XCTAssertEqual(code, 1, "R4 is a failing gate case: redaction does not change the verdict\n\(out)")
        for id in ["R2", "R3", "R4"] { XCTAssertTrue(out.contains(id), "names \(id)\n\(out)") }
        XCTAssertTrue(out.contains("exact-words"), "a built-in category is kept")
        XCTAssertTrue(out.contains("category-1") && out.contains("category-2"), out)
        XCTAssertTrue(out.contains("FAIL gate R4"), out)
        for planted in ["tavrin", "Tavrin", "corsten", "Corsten", "/Users", "/Applications", "zz-private-topic", "zz-other-topic",
                        "zzprivateword", "quan", "saf", ".pdf"] {
            XCTAssertFalse(out.contains(planted), "redacted output carries \(planted)\n\(out)")
        }
        let json = try run(["--cases", file.path, "--redact", "--json"])
        let report = try JSONDecoder().decode(RelevanceReport.self, from: Data(json.out.utf8))
        XCTAssertTrue(report.results.allSatisfy { $0.queries.isEmpty }, "no queries in the JSON report")
        XCTAssertEqual(report.results.first { $0.id == "R2" }?.targetRanks?.count, 1, "ranks are kept")
        for planted in ["tavrin", "corsten", "Corsten", "/Users", "zz-private", "zzprivateword", "quan"] {
            XCTAssertFalse(json.out.contains(planted), "redacted JSON carries \(planted)")
        }
    }

    /// `scripts/test.sh real` without the private file SKIPs with the reason and exits 0, before any build.
    func testRealLayerSkipsWithoutTheCasesFile() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../scripts/test.sh").standardized
        let missing = dir.appendingPathComponent("absent-cases.json").path
        let (code, out) = try run(["real"], executable: script, environment: ["SEEK_EVAL_CASES": missing])
        XCTAssertEqual(code, 0, out)
        XCTAssertTrue(out.contains("real-search: SKIP: no private cases file at \(missing)"), out)
    }
}
