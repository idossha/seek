// The --ctl surface (docs/ARCHITECTURE.md §8.1, §9) over a real Unix socket in a temp SEEK_HOME,
// against an in-process quiet Shell: query → key → activate records the expected path, dry-run
// records nothing, toggle never puts a window on screen, and nothing registers a hotkey.
//
// Where the numbers come from: the expected path is the fixture's literal Safari path and the
// FixtureEngine's own answer; the action file is parsed back from disk. The client runs off the
// main thread because the server answers on it. Reproduce:
// `swift test --package-path app --filter ControlTests`. The bundled-process version of this
// flow is scripts/e2e-quiet.sh. 2026-12-13.

import AppKit
import SeekAPI
import XCTest

@testable import SeekShell

@MainActor
final class ControlTests: XCTestCase {
    func testQueryKeyActivateOverSocket() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Short path: sun_path holds 104 bytes.
        let home = URL(fileURLWithPath: "/tmp/seek-ctl-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        let engine = FixtureEngine()
        let shell = Shell(settings: settings, engine: engine, fullDiskAccessProbe: { true })
        shell.start()

        func ctl(_ args: String...) async throws -> [String: Any] {
            let path = settings.socketPath
            let reply = await Task.detached { ControlClient.send(args, to: path) }.value
            let text = try XCTUnwrap(reply, "no answer on the socket")
            XCTAssertFalse(text.hasPrefix("error:"), text)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }

        let answer = await engine.search(SearchQuery(text: "a"))
        let expected = try XCTUnwrap(answer).hits
        let listed = try await ctl("query", "a")
        let hits = try XCTUnwrap(listed["hits"] as? [[String: Any]])
        XCTAssertEqual(hits.compactMap { $0["path"] as? String }, expected.map(\.path))
        XCTAssertEqual(listed["selected"] as? Int, 0)

        let moved = try await ctl("key", "down")
        XCTAssertEqual(moved["selected"] as? Int, 1)
        let target = expected[1].path

        let dry = try await ctl("activate", "--dry-run")
        XCTAssertEqual(dry["path"] as? String, target)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.actionsFile.path), "dry run records nothing")

        let done = try await ctl("activate")
        XCTAssertEqual(done["path"] as? String, target)
        let lines = try String(contentsOf: settings.actionsFile, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: String])
        XCTAssertEqual(record, ["action": "open", "path": target])
        XCTAssertEqual(engine.recordedActivations.map(\.path), [target])

        let shown = try await ctl("toggle")
        XCTAssertEqual(shown["shown"] as? Bool, true)
        let status = try await ctl("status")
        XCTAssertEqual(status["visibleWindows"] as? Int, 0, "quiet mode orders nothing front")
        XCTAssertEqual(status["hotkey"] as? String, "not registered (SEEK_QUIET=1)")
        XCTAssertEqual(status["menu"] as? [String], [
            DisplayText.summary(engine.status()), "Rebuild Index", "Open Config", "Clear Search History", "Grant Full Disk Access…",
            "Launch at Login", "Quit Seek",
        ])
        let hidden = try await ctl("key", "escape")
        XCTAssertEqual(hidden["shown"] as? Bool, false)
        let afterHide = try await ctl("status")
        XCTAssertEqual(afterHide["query"] as? String, "", "hiding clears the query")

        let unknown = await Task.detached { [path = settings.socketPath] in ControlClient.send(["bogus"], to: path) }.value
        XCTAssertEqual(unknown?.hasPrefix("error:"), true)
    }
}
