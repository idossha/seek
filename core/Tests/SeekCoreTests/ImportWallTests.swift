// Pins §2: no Swift file under core/ imports a UI framework. Reads the sources
// off disk (a lint rule can be disabled inline; this test cannot).
// Reproduce: swift test --package-path core --filter ImportWallTests. 2026-12-13.

import XCTest

final class ImportWallTests: XCTestCase {
    func testImportWall() throws {
        let core = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(core.lastPathComponent, "core")
        // Built from parts so this file does not match itself.
        let frameworks = ["App" + "Kit", "Swift" + "UI", "Co" + "coa"].joined(separator: "|")
        let pattern = try NSRegularExpression(
            pattern: "^\\s*(@[A-Za-z_]+\\s+)*im" + "port\\s+(class\\s+|struct\\s+|enum\\s+|func\\s+)?(\(frameworks))\\b",
            options: [.anchorsMatchLines])

        var checked = 0
        var offenders: [String] = []
        let walker = FileManager.default.enumerator(at: core, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            if url.pathComponents.contains(".build") { walker?.skipDescendants(); continue }
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            checked += 1
            if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                offenders.append(url.path)
            }
        }
        XCTAssertGreaterThan(checked, 5, "has sources to check")
        XCTAssertEqual(offenders, [])

        // The pattern itself catches what it must.
        for bad in ["im" + "port App" + "Kit", "@preconcurrency im" + "port Swift" + "UI", "  im" + "port class Co" + "coa.NSView"] {
            XCTAssertNotNil(pattern.firstMatch(in: bad, range: NSRange(bad.startIndex..., in: bad)), bad)
        }
    }
}
