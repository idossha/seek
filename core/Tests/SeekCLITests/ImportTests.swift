// `seek-cli import vicinae` (docs/ARCHITECTURE.md §7.2, §9): only `applications:` keys are used,
// mapped by bundle id (case-insensitively) through the catalog; unknown ids are counted and
// skipped; merging never lowers an existing count and keeps learned queries; the Vicinae file is
// only read; --dry-run writes nothing; a running Seek (a listener on its socket) is refused.
//
// Where the numbers come from: the Vicinae fixture is written by this file in the shape of
// ~/.local/share/vicinae/metadata.json (`{"visited": {"applications:<id>": {"last_visited_at",
// "visit_count"}}}`); expected counts are the fixture's own literals; the written frecency file is
// decoded back from disk. The end-to-end cases run the built seek-cli binary with a temp SEEK_HOME
// and use Finder's bundle id, because Finder.app is in the §7.1 catalog on every Mac.
// Reproduce: `swift test --package-path core --filter SeekCLITests`. 2026-12-13.

import Darwin
import Foundation
import SeekCore
import XCTest

@testable import seek_cli

final class ImportTests: XCTestCase {
    let vicinae = """
        {"visited": {
          "applications:com.example.Alpha": {"last_visited_at": 1765000000, "visit_count": 12},
          "applications:COM.EXAMPLE.BETA": {"last_visited_at": 1765100000, "visit_count": 3},
          "applications:com.example.Gamma": {"last_visited_at": 1700000000, "visit_count": 5},
          "applications:com.example.NotInstalled": {"last_visited_at": 1765000000, "visit_count": 40},
          "files:search": {"last_visited_at": 1765000000, "visit_count": 99},
          "clipboard:history": {"last_visited_at": 1765000000, "visit_count": 7}
        }}
        """

    let apps = [
        AppEntry(path: "/Applications/Alpha.app", title: "Alpha", bundleID: "com.example.Alpha"),
        AppEntry(path: "/Applications/Beta.app", title: "Beta", bundleID: "com.example.beta"),
        AppEntry(path: "/Applications/Gamma.app", title: "Gamma", bundleID: "com.example.Gamma"),
        AppEntry(path: "/Applications/NoID.app", title: "NoID"),
    ]

    func testMergeSeedsAppsAndNeverLowersACount() throws {
        let existing = Frecency(entries: [
            "/Applications/Beta.app": .init(count: 9, lastUsed: 1765200000, queries: ["be": 4]),
            "/Applications/Gamma.app": .init(count: 2, lastUsed: 1765300000, queries: ["ga": 1]),
            "/Users/x/notes.md": .init(count: 1, lastUsed: 1, queries: [:]),
        ])
        let r = try VicinaeImport.merge(Data(vicinae.utf8), apps: apps, into: existing)
        XCTAssertEqual(r.applications, 4, "only applications: keys")
        XCTAssertEqual(r.added, 1, "Alpha")
        XCTAssertEqual(r.raised, 1, "Gamma 2 → 5")
        XCTAssertEqual(r.unchanged, 1, "Beta keeps 9 over 3")
        XCTAssertEqual(r.unknown, 1, "NotInstalled")
        let e = r.frecency.entries
        XCTAssertEqual(e["/Applications/Alpha.app"], .init(count: 12, lastUsed: 1765000000))
        XCTAssertEqual(e["/Applications/Beta.app"], .init(count: 9, lastUsed: 1765200000, queries: ["be": 4]))
        XCTAssertEqual(e["/Applications/Gamma.app"], .init(count: 5, lastUsed: 1765300000, queries: ["ga": 1]))
        XCTAssertEqual(e["/Users/x/notes.md"], .init(count: 1, lastUsed: 1), "non-app entries untouched")
        XCTAssertEqual(e.count, 4)
    }

    func testRejectsAFileOfTheWrongShape() {
        XCTAssertThrowsError(try VicinaeImport.merge(Data("[1,2]".utf8), apps: apps, into: Frecency()))
        XCTAssertThrowsError(try VicinaeImport.merge(Data("{\"visits\":{}}".utf8), apps: apps, into: Frecency()))
    }

    // MARK: the binary

    var dir: URL!

    override func setUpWithError() throws {
        // Short path: the socket probe needs sun_path < 104 bytes.
        dir = URL(fileURLWithPath: "/tmp/seek-imp-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func run(_ args: [String]) throws -> (code: Int32, out: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("seek-cli")
        let p = Process()
        p.executableURL = binary
        p.arguments = args
        p.environment = ["SEEK_HOME": dir.path, "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testCommandDryRunWriteAndRunningRefusal() throws {
        let source = dir.appendingPathComponent("metadata.json")
        try Data("""
            {"visited": {"applications:com.apple.finder": {"last_visited_at": 1765000000, "visit_count": 21},
                         "applications:com.example.NotInstalled": {"last_visited_at": 1765000000, "visit_count": 2}}}
            """.utf8).write(to: source)
        chmod(source.path, 0o444)
        let before = try FileManager.default.attributesOfItem(atPath: source.path)
        let frecency = dir.appendingPathComponent("frecency.json")

        let dry = try run(["import", "vicinae", "--file", source.path, "--dry-run"])
        XCTAssertEqual(dry.code, 0, dry.out)
        XCTAssertTrue(dry.out.contains("1 apps seeded (1 new, 0 raised), 0 unchanged, 1 unknown bundle ids skipped"), dry.out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: frecency.path), "dry run writes nothing")

        // A listener on $SEEK_HOME/ctl.sock stands in for a running Seek.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let sock = dir.appendingPathComponent("ctl.sock").path
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: sock.utf8) }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        listen(fd, 1)
        let refused = try run(["import", "vicinae", "--file", source.path])
        close(fd)
        unlink(sock)
        XCTAssertEqual(refused.code, 1, refused.out)
        XCTAssertTrue(refused.out.contains("Seek is running"), refused.out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: frecency.path))

        let real = try run(["import", "vicinae", "--file", source.path])
        XCTAssertEqual(real.code, 0, real.out)
        let written = try JSONDecoder().decode([String: Frecency.Entry].self, from: Data(contentsOf: frecency))
        XCTAssertEqual(written, ["/System/Library/CoreServices/Finder.app": .init(count: 21, lastUsed: 1765000000)])

        let again = try run(["import", "vicinae", "--file", source.path])
        XCTAssertTrue(again.out.contains("0 apps seeded (0 new, 0 raised), 1 unchanged"), again.out)
        let after = try FileManager.default.attributesOfItem(atPath: source.path)
        XCTAssertEqual(before[.modificationDate] as? Date, after[.modificationDate] as? Date, "the Vicinae file is only read")
        XCTAssertEqual(before[.size] as? Int, after[.size] as? Int)
    }
}
