// SeekTestSupport — the one place core tests get their fixtures (docs/TESTING.md "Shared
// test support"): temp trees with SEEK_HOME pointed at a temp directory, a fresh full walk and
// the comparison against it, fake app bundles, the fixed clock, seeded generators that print
// their seed, and the shared evaluation corpus and Engine. The invented vocabulary itself is
// `SyntheticTree` in SeekCore (seek-cli needs it too); no test file carries its own copy.
// Uses only SeekCore's public API, so it builds in every configuration. 2026-12-14.

import Foundation
import XCTest
import SeekCore

/// A temporary directory tree, resolved to its kernel path (`/private/var/…`),
/// with `SEEK_HOME` set to a sibling temp directory for the test's lifetime.
public final class TempTree {
    public let root: String
    public let seekHome: String
    private let previousSeekHome: String?

    /// A process-wide fallback SEEK_HOME, so even a tree released early can never
    /// let a test reach the real `~/Library/Caches/Seek` (AGENTS.md rule 3).
    public static let fallbackHome: String = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("seek-tests-home-\(getpid())").path
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        setenv("SEEK_HOME", d, 1)
        return d
    }()

    public init(_ name: String = "tree") throws {
        _ = TempTree.fallbackHome
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("seek-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("home"), withIntermediateDirectories: true)
        guard let r = Scope.kernelPathPublic(base.appendingPathComponent(name).path),
              let h = Scope.kernelPathPublic(base.appendingPathComponent("home").path) else { throw CocoaError(.fileNoSuchFile) }
        root = r
        seekHome = h
        previousSeekHome = ProcessInfo.processInfo.environment["SEEK_HOME"]
        setenv("SEEK_HOME", seekHome, 1)
    }

    deinit {
        // Restore permissions a test may have removed, then delete everything.
        if let e = FileManager.default.enumerator(atPath: root) {
            while let p = e.nextObject() as? String { chmod(root + "/" + p, 0o755) }
        }
        try? FileManager.default.removeItem(atPath: (root as NSString).deletingLastPathComponent)
        if let p = previousSeekHome { setenv("SEEK_HOME", p, 1) } else { unsetenv("SEEK_HOME") }
    }

    public func path(_ rel: String) -> String { rel.isEmpty ? root : root + "/" + rel }

    public func dir(_ rel: String) {
        try? FileManager.default.createDirectory(atPath: path(rel), withIntermediateDirectories: true)
    }

    public func file(_ rel: String, mtime: Int? = nil) {
        dir((rel as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: path(rel), contents: Data("x".utf8))
        if let mtime { setMtime(rel, mtime) }
    }

    public func setMtime(_ rel: String, _ t: Int) {
        var times = [timeval(tv_sec: t, tv_usec: 0), timeval(tv_sec: t, tv_usec: 0)]
        lutimes(path(rel), &times)
    }

    public var scope: Scope { Scope(roots: [root]) }
}

/// A store that has finished a full walk of `scope`, with no watcher and no snapshot.
public func freshGeneration(_ scope: Scope) -> Generation {
    let s = IndexStore(scope: scope, snapshotURL: nil)
    s.start(watch: false)
    XCTAssertTrue(s.waitUntilCaughtUp(timeout: 60))
    return s.generation
}

/// Every hit (path, title, titleMatches, score, kind) and totalMatched must be
/// identical: the §5.7 total order makes "same index, same query" one answer.
public func assertSameAnswers(_ a: Generation, _ b: Generation, _ queries: [String], _ context: String,
                       file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, "\(context): entry counts", file: file, line: line)
    XCTAssertEqual(a.directoryCount, b.directoryCount, "\(context): directory counts", file: file, line: line)
    // The entries themselves (path, kind, mtime): what every rank and tie-break reads.
    let ea = entries(a), eb = entries(b)
    if ea != eb {
        XCTFail("\(context): entries differ; only incremental: \(ea.subtracting(eb).sorted().prefix(5)); only fresh: \(eb.subtracting(ea).sorted().prefix(5))",
                file: file, line: line)
        return
    }
    for q in queries {
        let ra = a.search(SearchQuery(text: q, limit: 30))
        let rb = b.search(SearchQuery(text: q, limit: 30))
        XCTAssertEqual(ra?.hits, rb?.hits, "\(context): hits for \"\(q)\"", file: file, line: line)
        XCTAssertEqual(ra?.totalMatched, rb?.totalMatched, "\(context): totalMatched for \"\(q)\"", file: file, line: line)
        if ra?.hits != rb?.hits { return }  // one diff is enough to debug
    }
}

public func entries(_ g: Generation) -> Set<String> {
    Set(g.segments.flatMap { s in
        (s.live.map { $0.map(Int.init) } ?? Array(0..<s.corpus.count)).map { i in
            "\(s.corpus.path(i)) \(s.corpus.kind(i)) \(s.corpus.records[i].mtime)"
        }
    })
}

public func paths(_ g: Generation, _ q: String, limit: Int = 50) -> [String] {
    g.search(SearchQuery(text: q, limit: limit))?.hits.map(\.path) ?? []
}

/// Polls `condition` until it holds or `seconds` pass; returns the elapsed time,
/// or nil on timeout. No fixed sleeps (§12 `testWatcherReflectsChanges`).
public func within(_ seconds: Double, _ condition: () -> Bool) -> Double? {
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds {
        if condition() { return Date().timeIntervalSince(t0) }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return condition() ? Date().timeIntervalSince(t0) : nil
}

// MARK: fake app bundles (§7.1)

/// Writes a fake `.app` bundle under `t`.
public func fakeApp(_ t: TempTree, _ rel: String, info: [String: Any]? = [:], rawInfo: String? = nil,
             strings: [String: [String: String]] = [:], loctable: [String: [String: String]]? = nil) {
    t.dir(rel + "/Contents/MacOS")
    if let rawInfo {
        FileManager.default.createFile(atPath: t.path(rel + "/Contents/Info.plist"), contents: Data(rawInfo.utf8))
    } else if let info, let d = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0) {
        FileManager.default.createFile(atPath: t.path(rel + "/Contents/Info.plist"), contents: d)
    }
    for (lang, kv) in strings {
        t.dir(rel + "/Contents/Resources/\(lang).lproj")
        // Old-style text strings file, as Xcode writes it.
        let text = kv.map { "\"\($0.key)\" = \"\($0.value)\";" }.joined(separator: "\n")
        FileManager.default.createFile(atPath: t.path(rel + "/Contents/Resources/\(lang).lproj/InfoPlist.strings"),
                                       contents: Data(text.utf16BigEndianWithBOM))
    }
    if let loctable, let d = try? PropertyListSerialization.data(fromPropertyList: loctable, format: .binary, options: 0) {
        t.dir(rel + "/Contents/Resources")
        FileManager.default.createFile(atPath: t.path(rel + "/Contents/Resources/InfoPlist.loctable"), contents: d)
    }
}

extension String {
    public var utf16BigEndianWithBOM: [UInt8] {
        var out: [UInt8] = [0xFE, 0xFF]
        for u in utf16 { out += [UInt8(u >> 8), UInt8(u & 0xFF)] }
        return out
    }
}

/// The fixture tree shared by the catalog and engine tests.
public func writeAppTree(_ t: TempTree) {
    fakeApp(t, "Apps/Safari.app", info: ["CFBundleName": "Safari", "CFBundleIdentifier": "com.apple.Safari"])
    fakeApp(t, "Apps/Code.app", info: ["CFBundleName": "Code", "CFBundleDisplayName": "Visual Studio Code",
                                       "CFBundleIdentifier": "com.microsoft.VSCode"])
    fakeApp(t, "Apps/Calculator.app", info: ["CFBundleName": "Calculator", "CFBundleIdentifier": "com.apple.calculator"],
            strings: ["de": ["CFBundleDisplayName": "Rechner"], "en": ["CFBundleDisplayName": "Calculator"]])
    fakeApp(t, "Apps/Preview.app", info: ["CFBundleName": "Preview"],
            loctable: ["de": ["CFBundleDisplayName": "Vorschau"], "en": ["CFBundleDisplayName": "Preview"]])
    fakeApp(t, "Apps/Utilities/Terminal.app", info: ["CFBundleName": "Terminal"])
    fakeApp(t, "Apps/Vendor/Suite/Deep Tool.app", info: ["CFBundleName": "Deep Tool"])
    fakeApp(t, "Apps/A/B/C/Too Deep.app", info: ["CFBundleName": "Too Deep"])
    fakeApp(t, "Apps/Host.app", info: ["CFBundleName": "Host"])
    fakeApp(t, "Apps/Host.app/Contents/Helpers/Inner Helper.app", info: ["CFBundleName": "Inner Helper"])
    fakeApp(t, "Apps/Kit.framework/Embedded.app", info: ["CFBundleName": "Embedded"])
    fakeApp(t, "Apps/NoPlist.app", info: nil)
    fakeApp(t, "Apps/Broken.app", rawInfo: "<?xml version=\"1.0\"?><plist><dict><key>CFBundleName</key>")
    t.file("Apps/readme.txt")
}

// MARK: clock, seeds, shared fixtures

/// The fixed "now" every engine under test uses (frecency ages, §5.6). Never the wall clock.
public let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

/// Seeds for property and robustness tests. `SEEK_PROPERTY_SEED=<n>` replaces the defaults with
/// one seed, so a failure printed as "seed n" re-runs exactly.
public func propertySeeds(_ defaults: [UInt64]) -> [UInt64] {
    if let s = ProcessInfo.processInfo.environment["SEEK_PROPERTY_SEED"], let n = UInt64(s) { return [n] }
    return defaults
}

/// The line every seeded failure carries.
public func seedNote(_ seed: UInt64, _ test: String) -> String {
    "seed \(seed) — re-run: SEEK_PROPERTY_SEED=\(seed) swift test --package-path core --filter \(test)"
}

/// The evaluation corpus (§12) and an Engine over it, built once per test process. State lives
/// in a temp directory; the Engine has no frecency history.
public enum EvaluationFixture {
    public static let corpus: Corpus = SyntheticTree.evaluationCorpus()
    public static let engine: Engine = RelevanceEval.syntheticEngine(
        corpus, stateDirectory: URL(fileURLWithPath: TempTree.fallbackHome).appendingPathComponent("evaluation-\(UUID().uuidString)"))

    public static func search(_ text: String, limit: Int = 50) -> SearchResponse? {
        engine.search(SearchQuery(text: text, limit: limit), isCancelled: { false })
    }
}
