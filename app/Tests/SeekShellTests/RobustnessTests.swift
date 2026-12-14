// Robustness of the shell's two tolerant JSON files (docs/ARCHITECTURE.md §3, §8.14, §8.17):
// `history.json` and `state.json` are loaded through `StateFile.load`. Seeded byte-level mutations
// of a valid file and raw random bytes never crash; anything that does not decode is the default
// plus a reported problem; the file is left exactly as it was. The engine's files (config,
// frecency) are fuzzed in the core package's RobustnessTests.
// A failure names its seed; `SEEK_PROPERTY_SEED=<n>` re-runs only that seed.
// Reproduce: swift test --package-path app --filter RobustnessTests. 2026-12-14.

import Foundation
import XCTest

@testable import SeekShell

final class StateFileRobustnessTests: XCTestCase {
    /// SplitMix64: the same generator the core's `SeededRandom` uses; SeekShell cannot import
    /// SeekCore (§2), so the four lines are repeated here.
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    }

    var seeds: [UInt64] {
        if let s = ProcessInfo.processInfo.environment["SEEK_PROPERTY_SEED"], let n = UInt64(s) { return [n] }
        return [21, 22, 23]
    }

    func mutate(_ input: [UInt8], _ r: inout Rng) -> [UInt8] {
        if r.int(10) == 0 { return (0..<r.int(80)).map { _ in UInt8(r.int(256)) } }
        var b = input
        for _ in 0..<(1 + r.int(4)) where !b.isEmpty {
            let i = r.int(b.count)
            switch r.int(4) {
            case 0: b[i] = UInt8(r.int(256))
            case 1: b.remove(at: i)
            case 2: b.insert(Array("{}[]\",:0\\".utf8)[r.int(9)], at: i)
            default: b = Array(b.prefix(i))
            }
        }
        return b
    }

    func fuzz<T: Codable>(_ type: T.Type, valid: String, what: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-statefuzz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("f.json")
        try Data(valid.utf8).write(to: url)
        XCTAssertNil(StateFile.load(T.self, from: url, what: what).problem, "the unmutated file is valid")
        var malformed = 0
        for seed in seeds {
            var r = Rng(state: seed)
            for _ in 0..<300 {
                let data = Data(mutate(Array(valid.utf8), &r))
                try data.write(to: url)
                let loaded = StateFile.load(T.self, from: url, what: what)
                let note = "\(String(decoding: data, as: UTF8.self)) — seed \(seed), re-run: SEEK_PROPERTY_SEED=\(seed) swift test --package-path app --filter StateFileRobustnessTests"
                if (try? JSONDecoder().decode(T.self, from: data)) == nil {
                    malformed += 1
                    XCTAssertNil(loaded.value, note)
                    XCTAssertTrue(loaded.problem?.contains("malformed") == true, note)
                } else {
                    XCTAssertNil(loaded.problem, note)
                }
                XCTAssertEqual(try Data(contentsOf: url), data, "left as it was — " + note)
            }
        }
        XCTAssertGreaterThan(malformed, 100, "has malformed inputs to check")
    }

    func testHistoryFile() throws {
        try fuzz(SearchHistory.self, valid: #"{"searches": ["tavrin", "saf", "corsten 2016"]}"#, what: "search history")
    }

    func testStateFile() throws {
        try fuzz(ShellState.self, valid: #"{"preview": false}"#, what: "app state")
    }
}
