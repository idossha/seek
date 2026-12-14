// Prints how many windows the process <pid> has on screen, by the window server's account
// (CGWindowListCopyWindowInfo), independent of what the app reports about itself.
// Usage: swift scripts/onscreen-windows.swift <pid>. Needs no Screen Recording grant: only
// owner PID and on-screen state are read, never window titles or pixels.
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: onscreen-windows.swift <pid>\n".utf8))
    exit(64)
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
print(windows.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }.count)
