// Renders Seek's mark (app/Resources/icon.svg, docs/ARCHITECTURE.md §8.23) into the PNGs of a
// macOS iconset. Usage: swift scripts/icon.swift <icon.svg> <out.iconset>   (called by scripts/icon.sh)
//
// AppKit reads the SVG itself, so the bundle needs no third-party rasteriser (§14). Each size is
// drawn into its own sRGB bitmap at that pixel size (no resampling of a larger render), offscreen:
// no window is created. After drawing it reads five pixels back from the largest render — a
// transparent corner, the tile, the field, the lens and the caret — and exits 1 when one is not the colour
// the scheme names, so a renderer that drops the gradient, the stroke or the alpha cannot ship a
// wrong icon silently.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: icon.swift <icon.svg> <out.iconset>\n".data(using: .utf8)!)
    exit(2)
}
let svg = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2])
guard let image = NSImage(contentsOf: svg), image.isValid else {
    FileHandle.standardError.write("icon: cannot read \(svg.path)\n".data(using: .utf8)!)
    exit(1)
}
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

// name → pixel size, the set `iconutil` expects
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
var largest: NSBitmapImageRep?
for (name, pixels) in sizes {
    let rep = render(pixels)
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
    if pixels == 1024 { largest = rep }
}

/// The pixel at (x, y) of the 1024 render, y from the top as in the SVG, as 0–255 RGBA.
func pixel(_ x: Int, _ y: Int) -> [Int] {
    let c = largest!.colorAt(x: x, y: y)!
    return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { Int(($0 * 255).rounded()) }
}
let probes: [(String, Int, Int, [Int])] = [
    ("corner is transparent", 20, 20, [0, 0, 0, 0]),
    ("tile, a quarter down, between the two stops", 512, 306, [0x91, 0x13, 0x1D, 255]),
    ("field is paper", 660, 512, [0xFF, 0xF7, 0xF2, 255]),
    ("lens is oxblood", 348, 504, [0x5C, 0x0A, 0x12, 255]),
    ("caret is crimson", 443, 512, [0xA3, 0x16, 0x21, 255]),
]
var failed = false
for (what, x, y, want) in probes {
    let got = pixel(x, y)
    let ok = zip(got, want).allSatisfy { abs($0 - $1) <= 3 }
    print("icon: \(ok ? "ok" : "WRONG") \(what): \(got) (want \(want))")
    if !ok { failed = true }
}
exit(failed ? 1 : 0)
