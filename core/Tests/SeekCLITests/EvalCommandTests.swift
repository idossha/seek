// `seek-cli eval` (docs/ARCHITECTURE.md §9, §12) as a process: the built-in suite exits 0 and its
// JSON report decodes with one result per case; a cases file with a failing gate case exits 1;
// a missing or invalid cases file exits 2 with the reason; `--real` with a missing file stops
// before any index is opened. `--real` against an existing index is never run here — that is
// the owner's `scripts/e2e-real.sh` with a private cases file.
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

    func run(_ args: [String]) throws -> (code: Int32, out: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("seek-cli")
        let p = Process()
        p.executableURL = binary
        p.arguments = ["eval"] + args
        p.environment = ["SEEK_HOME": dir.path, "PATH": "/usr/bin:/bin"]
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
}
