// Shared helpers for the app's offscreen tests (docs/TESTING.md, "UI offscreen"): the one way a
// test renders the panel (the real `--render` argument path, read back from the files it writes)
// and reads colours from it. Nothing here orders a window onto a screen. 2026-12-14.

import AppKit
import SeekShell
import XCTest

public enum RenderHarness {
    /// Runs `Seek --render panel --state <json>` into `dir` and decodes both outputs from disk.
    public static func render(_ state: String, in dir: URL,
                              file: StaticString = #filePath, line: UInt = #line) async throws -> (Renderer.Layout, NSBitmapImageRep) {
        let png = dir.appendingPathComponent("p.png").path, json = dir.appendingPathComponent("p.json").path
        let code = await Renderer.run(["Seek", "--render", "panel", "--state", state, "--out", png, "--layout", json])
        XCTAssertEqual(code, 0, "render exit code", file: file, line: line)
        let layout = try JSONDecoder().decode(Renderer.Layout.self, from: Data(contentsOf: URL(fileURLWithPath: json)))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: png))), file: file, line: line)
        return (layout, rep)
    }

    /// `#RRGGBB[AA]` → 8-bit channels (alpha ignored).
    public static func rgb(_ hex: String) -> [Int] {
        let v = Int(hex.dropFirst().prefix(6), radix: 16) ?? -1
        return [(v >> 16) & 255, (v >> 8) & 255, v & 255]
    }

    /// The raw sRGB bytes at point (x, y) of a render drawn at `scale`; no colour-space conversion.
    public static func pixel(_ rep: NSBitmapImageRep, x: Double, y: Double, scale: Double) -> [Int] {
        var px = [Int](repeating: 0, count: 4)
        rep.getPixel(&px, atX: Int(x * scale), y: Int(y * scale))
        return Array(px.prefix(3))
    }
}
