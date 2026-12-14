// Pins the walk's scope (docs/ARCHITECTURE.md §6.1, §6.2, §6.7, §6.9, §6.10) on a
// temp tree this file writes; every expected path is one the test created, and
// whether it must be present follows from the rule named next to it.
// Reproduce: swift test --package-path core --filter WalkTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class WalkTests: XCTestCase {
    func testWalkScope() throws {
        let t = try TempTree("home")
        defer { withExtendedLifetime(t) {} }
        t.file("a.txt")
        t.file("docs/b.pdf")
        t.file(".hidden/visible-inside-hidden.txt")  // hidden directories are descended
        for name in Scope.defaultExcludedNames { t.file("proj/\(name)/inner.txt") }
        t.file(".cargo/registry/crate/lib.rs")
        t.file(".cargo/config.toml")
        t.file("rust/target/CACHEDIR.TAG")
        t.file("rust/target/debug/out.o")
        t.file("other/target/kept.txt")  // no CACHEDIR.TAG: an ordinary directory
        let bundles = ["Foo.app", "Shot.photoslibrary", "Kit.framework", "Res.bundle", "Build.xcarchive", "Upper.APP"]
        for b in bundles { t.file("bundles/\(b)/Contents/Info.plist") }
        t.file("Library/Caches/cache.db")
        t.file("Library/Preferences/p.plist")
        t.file("Library/CloudStorage/Drive-X/cloud.txt")
        t.file("Library/Mobile Documents/com~apple~CloudDocs/icloud.txt")
        t.file("Library/Mobile Documents/com~apple~Other/other.txt")
        try FileManager.default.createSymbolicLink(atPath: t.path("link-to-docs"), withDestinationPath: t.path("docs"))
        try FileManager.default.createSymbolicLink(atPath: t.path("docs/loop"), withDestinationPath: "..")

        let scope = Scope.defaults(home: t.root)
        let g = freshGeneration(scope)
        let all = g.allPaths()
        XCTAssertEqual(all.count, Set(all).count, "every entry exactly once (nested roots walked once)")
        let set = Set(all)
        func has(_ rel: String, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(set.contains(t.path(rel)), "\(rel) must be indexed: \(why)", file: file, line: line)
        }
        func lacks(_ rel: String, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(set.contains(t.path(rel)), "\(rel) must not be indexed: \(why)", file: file, line: line)
        }
        has("", "a root is an entry")
        has("a.txt", "plain file")
        has("docs/b.pdf", "plain file in a directory")
        has(".hidden/visible-inside-hidden.txt", "hidden directories are not excluded")
        for name in Scope.defaultExcludedNames {
            has("proj/\(name)", "an excluded directory is itself an entry (§6.1)")
            lacks("proj/\(name)/inner.txt", "contents of \(name) are skipped (§6.1)")
        }
        has(".cargo/registry", "excluded directory is an entry")
        lacks(".cargo/registry/crate", ".cargo/registry contents are skipped")
        has(".cargo/config.toml", "only .cargo/registry is excluded")
        has("rust/target", "excluded directory is an entry")
        lacks("rust/target/debug", "target with CACHEDIR.TAG is skipped")
        lacks("rust/target/CACHEDIR.TAG", "target with CACHEDIR.TAG is skipped")
        has("other/target/kept.txt", "target without CACHEDIR.TAG is descended")
        for b in bundles {
            has("bundles/\(b)", "a package bundle is one leaf")
            lacks("bundles/\(b)/Contents", "a package bundle's contents are skipped")
        }
        has("Library", "~/Library is an entry")
        lacks("Library/Caches", "~/Library contents are skipped")
        lacks("Library/Preferences/p.plist", "~/Library contents are skipped")
        has("Library/CloudStorage", "~/Library/CloudStorage is a root")
        has("Library/CloudStorage/Drive-X/cloud.txt", "~/Library/CloudStorage/* is in scope")
        has("Library/Mobile Documents/com~apple~CloudDocs/icloud.txt", "iCloud Drive is in scope")
        lacks("Library/Mobile Documents/com~apple~Other/other.txt", "other Mobile Documents containers are not")
        has("link-to-docs", "a symbolic link is an entry (§6.9)")
        lacks("link-to-docs/b.pdf", "a symbolic link is never followed (§6.9)")
        has("docs/loop", "a link cycle is an entry and does not loop")

        let kinds = Dictionary(uniqueKeysWithValues: g.segments.flatMap { s in (0..<s.corpus.count).map { (s.corpus.path($0), s.corpus.kind($0)) } })
        XCTAssertEqual(kinds[t.path("bundles/Foo.app")], .directory)
        XCTAssertEqual(kinds[t.path("link-to-docs")], .file, "a link is a file entry, whatever it points at")
        XCTAssertEqual(kinds[t.path("docs")], .directory)
    }

    func testUnreadableReported() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("locked/secret.txt")
        t.file("locked/deeper/also.txt")
        t.file("open/fine.txt")
        XCTAssertEqual(chmod(t.path("locked"), 0o000), 0)
        defer { chmod(t.path("locked"), 0o755) }
        let s = IndexStore(scope: t.scope, snapshotURL: nil)
        s.start(watch: false)
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 30), "the walk completes")
        let st = s.status()
        XCTAssertEqual(st.state, .ready)
        XCTAssertEqual(st.unreadable, [t.path("locked")])
        let all = Set(s.generation.allPaths())
        XCTAssertTrue(all.contains(t.path("locked")), "the denied directory itself is an entry")
        XCTAssertFalse(all.contains(t.path("locked/secret.txt")))
        XCTAssertTrue(all.contains(t.path("open/fine.txt")), "the walk went on past the denied directory")
    }

    func testDescribeNamesEveryRule() {
        let s = Scope.defaults(home: "/Users/u")
        let text = s.describe()
        for r in s.roots { XCTAssertTrue(text.contains(r), r) }
        for n in Scope.defaultExcludedNames { XCTAssertTrue(text.contains(n), n) }
        XCTAssertTrue(text.contains("/Users/u/Library"))
        XCTAssertTrue(text.contains(".cargo/registry"))
        XCTAssertTrue(text.contains("CACHEDIR.TAG"))
        XCTAssertTrue(text.contains(".photoslibrary"))
        XCTAssertTrue(text.contains("symbolic links"))
        XCTAssertTrue(text.contains("another device"))
    }

    func testNameRulesMatchTheWalk() {
        let s = Scope.defaults(home: "/Users/u")
        let r = Scope.Rules(s)
        XCTAssertTrue(s.nameRulesAdmit("/Users/u/docs/a.pdf", r))
        XCTAssertTrue(s.nameRulesAdmit("/Users/u/p/node_modules", r), "the excluded directory itself is admitted")
        XCTAssertFalse(s.nameRulesAdmit("/Users/u/p/node_modules/x", r))
        XCTAssertFalse(s.nameRulesAdmit("/Users/u/Library/Caches/x", r))
        XCTAssertTrue(s.nameRulesAdmit("/Users/u/Library", r))
        XCTAssertTrue(s.nameRulesAdmit("/Users/u/Library/CloudStorage/D/x.txt", r))
        XCTAssertFalse(s.nameRulesAdmit("/Users/u/X.app/Contents", r))
        XCTAssertFalse(s.nameRulesAdmit("/Users/u/.cargo/registry/a", r))
        XCTAssertFalse(s.nameRulesAdmit("/elsewhere/x", r))
    }
}

final class FirstWalkTests: XCTestCase {
    /// §6.8: while the first walk runs, what has been indexed so far is published
    /// and searchable, before the complete generation replaces it.
    func testPartialGenerationsDuringFirstWalk() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        for d in 0..<40 { for f in 0..<50 { t.file("d\(d)/file_\(f).txt") } }
        let s = IndexStore(scope: t.scope, snapshotURL: nil)
        s.partialFlushEntries = 100
        s.start(watch: false)
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 30))
        let total = 1 + 40 + 40 * 50
        XCTAssertEqual(s.generation.count, total)
        let partial = s.partialGenerationSizes
        XCTAssertFalse(partial.isEmpty, "a partial generation was published")
        XCTAssertTrue(partial.allSatisfy { $0 > 0 && $0 < total }, "partial generations are partial: \(partial)")
    }
}
