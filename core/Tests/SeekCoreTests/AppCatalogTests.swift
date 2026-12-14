// Pins the app catalog (docs/ARCHITECTURE.md §7.1) on a temp tree of fake
// bundles this file writes: plain, display name ≠ file name, localised by
// `InfoPlist.strings` and by `InfoPlist.loctable`, nested one and two levels
// (`Utilities/`), too deep (three levels), inside another bundle, with no
// Info.plist and with a broken one. Every expected name is a string written
// here. FSEvents rescans are pinned in EngineTests.
// Reproduce: swift test --package-path core --filter AppCatalogTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class AppCatalogTests: XCTestCase {
    func testCatalogEnumeratesFakeBundles() throws {
        let t = try TempTree()
        writeAppTree(t)
        let apps = AppCatalog.scan([t.path("Apps")], languages: ["de"])
        let byFile = Dictionary(uniqueKeysWithValues: apps.map { (($0.path as NSString).lastPathComponent, $0) })

        XCTAssertEqual(Set(byFile.keys), ["Safari.app", "Code.app", "Calculator.app", "Preview.app", "Terminal.app",
                                          "Deep Tool.app", "Host.app", "NoPlist.app", "Broken.app"],
                       "two levels into plain directories; never into a bundle; not three levels")
        XCTAssertEqual(byFile["Safari.app"]?.bundleID, "com.apple.Safari")
        XCTAssertEqual(byFile["Safari.app"]?.path, t.path("Apps/Safari.app"))
        XCTAssertTrue(byFile["Code.app"]!.names.contains("Visual Studio Code"))
        XCTAssertTrue(byFile["Code.app"]!.names.contains("Code"))
        XCTAssertTrue(byFile["Calculator.app"]!.names.contains("Rechner"), "InfoPlist.strings for the preferred language")
        XCTAssertTrue(byFile["Calculator.app"]!.names.contains("Calculator"))
        XCTAssertTrue(byFile["Preview.app"]!.names.contains("Vorschau"), "InfoPlist.loctable for the preferred language")
        XCTAssertEqual(byFile["NoPlist.app"]?.names, ["NoPlist"])
        XCTAssertNil(byFile["NoPlist.app"]?.bundleID)
        XCTAssertEqual(byFile["Broken.app"]?.names, ["Broken"])
        for a in apps {
            XCTAssertEqual(a.title, a.names.first)
            XCTAssertFalse(a.title.lowercased().hasSuffix(".app"), a.title)
        }

        // English preference picks the English strings, and never a German name.
        let en = AppCatalog.scan([t.path("Apps")], languages: ["en"])
        XCTAssertFalse(en.first { $0.path.hasSuffix("Calculator.app") }!.names.contains("Rechner"))
    }

    func testSingleBundleEntryAndMissingDirectories() throws {
        let t = try TempTree()
        writeAppTree(t)
        let apps = AppCatalog.scan([t.path("nope"), t.path("Apps/Safari.app"), t.path("Apps/Safari.app")], languages: ["en"])
        XCTAssertEqual(apps.map(\.path), [t.path("Apps/Safari.app")], "a listed bundle is one app, listed once")
    }
}
