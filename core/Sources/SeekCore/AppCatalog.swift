// The app catalog (docs/ARCHITECTURE.md §7.1): applications found by listing
// the app directories — not Spotlight — two levels into non-bundle
// subdirectories. Each bundle is matched on every name a user may know it by:
// the name Finder shows (localised), the localised and plain CFBundleDisplayName
// and CFBundleName, and the file name.
//
// Info.plist and InfoPlist.strings / InfoPlist.loctable are parsed directly with
// PropertyListSerialization rather than through `Bundle(path:)`, which caches a
// bundle per path for the life of the process and so would answer a rescan with
// the version that was installed at the first look.

import Foundation

public struct AppEntry: Sendable, Equatable, Codable {
    /// The bundle path.
    public var path: String
    /// What the row shows: the name Finder shows, without `.app`.
    public var title: String
    /// Every distinct name the app is matched on, `title` first.
    public var names: [String]
    public var bundleID: String?
    public var mtime: Int64

    public init(path: String, title: String, names: [String]? = nil, bundleID: String? = nil, mtime: Int64 = 0) {
        self.path = path
        self.title = title
        self.names = names ?? [title]
        self.bundleID = bundleID
        self.mtime = mtime
    }
}

public enum AppCatalog {
    /// §7.1's directories. A path ending in `.app` is a single bundle.
    public static let defaultDirectories = [
        "/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
        "/System/Applications/Utilities", "/System/Library/CoreServices/Applications",
        "/System/Library/CoreServices/Finder.app",
    ]

    /// Every app under `directories`, one per bundle path, sorted by path.
    public static func scan(_ directories: [String], languages: [String] = Locale.preferredLanguages) -> [AppEntry] {
        var bundles: [String] = []
        var seen = Set<String>()
        func add(_ p: String) { if seen.insert(p).inserted { bundles.append(p) } }
        func list(_ dir: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for n in names.sorted() where !n.hasPrefix(".") {
                let p = dir + "/" + n
                var isDir: ObjCBool = false
                // `fileExists` follows a link, so a linked app counts; the path stays the link's.
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
                let ext = (n as NSString).pathExtension.lowercased()
                if ext == "app" {
                    add(p)
                } else if depth < 2 && (ext.isEmpty || !Scope.defaultBundleExtensions.contains(ext)) {
                    list(p, depth: depth + 1)
                }
            }
        }
        for d in directories {
            if d.lowercased().hasSuffix(".app") {
                if FileManager.default.fileExists(atPath: d) { add(d) }
            } else {
                list(d, depth: 0)
            }
        }
        var out = [AppEntry?](repeating: nil, count: bundles.count)
        out.withUnsafeMutableBufferPointer { ob in
            // Invariant: iteration i writes only ob[i].
            DispatchQueue.concurrentPerform(iterations: bundles.count) { i in
                ob[i] = entry(bundles[i], languages: languages)
            }
        }
        return out.compactMap { $0 }.sorted { $0.path < $1.path }
    }

    /// One bundle. A missing or broken Info.plist still yields an entry named by its file.
    static func entry(_ path: String, languages: [String]) -> AppEntry? {
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard !fileName.isEmpty else { return nil }
        let contents = path + "/Contents"
        let info = plist(contents + "/Info.plist") as? [String: Any] ?? [:]
        let local = localizedInfo(contents + "/Resources", languages: languages)
        var finder = FileManager.default.displayName(atPath: path)
        if finder.lowercased().hasSuffix(".app") { finder = String(finder.dropLast(4)) }
        let candidates: [String?] = [
            finder, local["CFBundleDisplayName"], local["CFBundleName"],
            info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String, fileName,
        ]
        var names: [String] = []
        var folded = Set<String>()
        for case let n? in candidates {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.utf8.count <= 1023,
                  folded.insert(t.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted
            else { continue }
            names.append(t)
        }
        if names.isEmpty { names = [fileName] }
        var st = stat()
        let mtime = lstat(path, &st) == 0 ? Int64(st.st_mtimespec.tv_sec) : 0
        return AppEntry(path: path, title: names[0], names: names, bundleID: info["CFBundleIdentifier"] as? String,
                        mtime: mtime)
    }

    private static func plist(_ path: String) -> Any? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return try? PropertyListSerialization.propertyList(from: d, format: nil)
    }

    /// InfoPlist keys for the user's preferred language: `<lang>.lproj/InfoPlist.strings`
    /// (text or binary plist) or `InfoPlist.loctable` (a plist of language → keys).
    static func localizedInfo(_ resources: String, languages: [String]) -> [String: String] {
        if let table = plist(resources + "/InfoPlist.loctable") as? [String: Any] {
            let langs = Array(table.keys)
            if let best = Bundle.preferredLocalizations(from: langs, forPreferences: languages).first,
               let d = table[best] as? [String: String] {
                return d
            }
        }
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: resources) else { return [:] }
        let langs = items.filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
            .filter { FileManager.default.fileExists(atPath: resources + "/\($0).lproj/InfoPlist.strings") }
        guard !langs.isEmpty,
              let best = Bundle.preferredLocalizations(from: langs, forPreferences: languages).first else { return [:] }
        return plist(resources + "/\(best).lproj/InfoPlist.strings") as? [String: String] ?? [:]
    }

    /// The directories to watch for §7.1 rescans: the listed ones that exist and are not bundles.
    static func watchable(_ directories: [String]) -> [String] {
        directories.filter { !$0.lowercased().hasSuffix(".app") && FileManager.default.fileExists(atPath: $0) }
    }
}
