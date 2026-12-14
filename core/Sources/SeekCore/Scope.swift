// What the index covers (docs/ARCHITECTURE.md §6.1, §6.9, §6.10). A value type:
// M3 fills it from the config file; the walk (§6.2) and the watcher (§6.6) take it
// as a parameter and decide every "descend or not" from it, so "not found" is
// always explainable from a printed rule (`Scope.describe()`).

import Foundation

public struct Scope: Sendable, Equatable, Codable {
    /// Directories walked. Each root is itself an entry. A root inside another
    /// root is walked on its own and skipped by the outer walk.
    public var roots: [String]
    /// Absolute directories whose contents are skipped (the directory is an entry).
    public var excludedPaths: [String]
    /// Directory names whose contents are skipped wherever they occur.
    public var excludedNames: [String]
    /// Relative paths (`.cargo/registry`): a directory whose path ends in `/<suffix>`
    /// has its contents skipped.
    public var excludedSuffixes: [String]
    /// Directory names skipped only when they contain a `CACHEDIR.TAG` file.
    public var cacheDirTagNames: [String]
    /// Extensions (lowercase, no dot) of package bundles, indexed as one leaf.
    public var bundleExtensions: [String]

    public init(
        roots: [String], excludedPaths: [String] = [], excludedNames: [String] = Scope.defaultExcludedNames,
        excludedSuffixes: [String] = [".cargo/registry"], cacheDirTagNames: [String] = ["target"],
        bundleExtensions: [String] = Scope.defaultBundleExtensions
    ) {
        self.roots = roots
        self.excludedPaths = excludedPaths
        self.excludedNames = excludedNames
        self.excludedSuffixes = excludedSuffixes
        self.cacheDirTagNames = cacheDirTagNames
        self.bundleExtensions = bundleExtensions
    }

    public static let defaultExcludedNames = [
        ".Trash", "node_modules", ".git", ".build", ".venv", "venv", "__pycache__", ".cache", "DerivedData",
        "site-packages", ".tox", "Pods", ".npm", ".rustup",
    ]

    /// Package-bundle extensions (§6.1). A fixed, printed list rather than a
    /// LaunchServices lookup: a lookup per directory costs the walk, and its answer
    /// depends on which apps are installed — a scope nobody can print.
    public static let defaultBundleExtensions = [
        "app", "appex", "bundle", "framework", "kext", "plugin", "photoslibrary", "musiclibrary", "tvlibrary",
        "xcarchive", "xcodeproj", "xcworkspace", "playground", "rtfd", "pages", "numbers", "key", "logicx",
        "band", "fcpbundle", "imovielibrary", "sparsebundle", "dSYM", "mlmodelc", "qlgenerator", "mdimporter",
        "prefPane", "saver", "wdgt", "lproj", "nib", "storyboardc", "scptd", "workflow", "action",
    ].map { $0.lowercased() }

    /// The contract's default scope for `home` (§6.1): the home directory, minus
    /// `~/Library` except iCloud Drive and `~/Library/CloudStorage/*`, which are
    /// roots of their own (inside an excluded directory, so walked once).
    public static func defaults(home: String = NSHomeDirectory()) -> Scope {
        Scope(
            roots: [home, home + "/Library/Mobile Documents/com~apple~CloudDocs", home + "/Library/CloudStorage"],
            excludedPaths: [home + "/Library"])
    }

    /// The scope with every root resolved to the path the kernel reports for it
    /// (symlinks, `..` and letter case resolved via `F_GETPATH`, so FSEvents paths
    /// compare byte for byte), duplicates removed, missing roots dropped. A root
    /// that exists but cannot be opened (TCC or POSIX denial) keeps its configured
    /// spelling, so the walk records it as unreadable (§6.7) instead of it
    /// vanishing from the scope.
    public func normalized() -> Scope {
        var s = self
        var seen = Set<[UInt8]>()
        s.roots = roots.compactMap(Scope.normalizedRoot).filter { seen.insert(Array($0.utf8)).inserted }
        return s
    }

    /// The kernel spelling of root `p`; `p` itself when it exists but is denied;
    /// nil only when it is missing or not a directory.
    static func normalizedRoot(_ p: String) -> String? {
        if let k = kernelPath(p) { return k }
        let e = errno
        if e == ENOENT || e == ENOTDIR { return nil }
        var st = stat()
        if lstat(p, &st) == 0 { return st.st_mode & S_IFMT == S_IFDIR ? p : nil }
        return errno == ENOENT || errno == ENOTDIR ? nil : p
    }

    /// `kernelPath` for drivers (doctor): nil when `p` is not an existing directory.
    public static func kernelPathPublic(_ p: String) -> String? { kernelPath(p) }

    /// The path the kernel reports for an existing directory, or nil.
    static func kernelPath(_ p: String) -> String? {
        let fd = open(p, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buf) == 0 else { return nil }
        return String(cString: buf)
    }

    /// Human-readable effective scope, one rule per line (M3's `seek-cli doctor`).
    public func describe() -> String {
        var out = ["roots (each is an entry; walked to the bottom, never onto another device unless a root — §6.10):"]
        out += roots.map { "  \($0)" }
        out.append("contents skipped (the directory itself is an entry — §6.1):")
        out += excludedPaths.map { "  path \($0)" }
        out.append("  any directory named: " + excludedNames.joined(separator: " "))
        out += excludedSuffixes.map { "  any directory ending in /\($0)" }
        out += cacheDirTagNames.map { "  a directory named \($0) that contains CACHEDIR.TAG" }
        out.append("  package bundles (one leaf), by extension: " + bundleExtensions.map { ".\($0)" }.joined(separator: " "))
        out.append("  a mount point of another device inside a root (§6.10)")
        out.append("symbolic links: indexed as file entries, never followed (§6.9)")
        return out.joined(separator: "\n")
    }

    // MARK: decisions

    /// Precomputed byte sets for the walk's hot path.
    struct Rules: Sendable {
        let roots: Set<[UInt8]>
        let paths: Set<[UInt8]>
        let names: Set<[UInt8]>
        let suffixes: [[UInt8]]
        let tagNames: Set<[UInt8]>
        let bundles: Set<[UInt8]>

        init(_ s: Scope) {
            roots = Set(s.roots.map { Array($0.utf8) })
            paths = Set(s.excludedPaths.map { Array($0.utf8) })
            names = Set(s.excludedNames.map { Array($0.utf8) })
            suffixes = s.excludedSuffixes.map { Array(("/" + $0).utf8) }
            tagNames = Set(s.cacheDirTagNames.map { Array($0.utf8) })
            bundles = Set(s.bundleExtensions.map { Array($0.lowercased().utf8) })
        }

        /// Whether the contents of directory `path` (last component `name`) are
        /// skipped by a name or path rule. The CACHEDIR.TAG rule is `needsTagCheck`.
        func skipsContents(path: ArraySlice<UInt8>, name: ArraySlice<UInt8>) -> Bool {
            let n = Array(name)
            if names.contains(n) { return true }
            let p = Array(path)
            if paths.contains(p) { return true }
            for s in suffixes where p.count >= s.count && p.suffix(s.count).elementsEqual(s) { return true }
            if let dot = n.lastIndex(of: 0x2E), dot > 0 {
                let ext = n[(dot + 1)...].map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }
                if bundles.contains(ext) { return true }
            }
            return false
        }

        func needsTagCheck(_ name: ArraySlice<UInt8>) -> Bool { tagNames.contains(Array(name)) }
    }

    /// Whether `path` is `ancestor` or below it, by bytes. `/` covers every absolute path.
    static func covers(_ ancestor: String, _ path: String) -> Bool {
        let a = ancestor.utf8, p = path.utf8
        guard p.starts(with: a) else { return false }
        return p.count == a.count || a.last == 0x2F || p[p.index(p.startIndex, offsetBy: a.count)] == 0x2F
    }

    /// The root that governs `path`: the deepest root equal to or above it.
    func governingRoot(_ path: String) -> String? {
        var best: String?
        for r in roots where Scope.covers(r, path) {
            if best == nil || r.count > best!.count { best = r }
        }
        return best
    }

    /// Whether `path` is inside the scope by the rules that need no filesystem
    /// access: under a root, and no directory between that root (inclusive) and
    /// `path` (exclusive) is excluded by name, path, suffix or bundle extension.
    /// The cheap filter that drops events from `~/Library/Caches` (§6.6).
    func nameRulesAdmit(_ path: String, _ rules: Rules) -> Bool {
        guard let root = governingRoot(path) else { return false }
        let p = Array(path.utf8)
        // Ancestors strictly below the root (a root is always descended): each
        // component that is followed by another one.
        var end = root == "/" ? 0 : root.utf8.count
        while end < p.count {
            let start = end + 1
            var e = start
            while e < p.count && p[e] != 0x2F { e += 1 }
            if e >= p.count { break }
            if rules.skipsContents(path: p[0..<e], name: p[start..<e]) { return false }
            end = e
        }
        return true
    }

    /// §5.9: whether `dir` lies under a root but the walk skips its contents — an
    /// exclusion by name, path or suffix, a package bundle, or a CACHEDIR.TAG
    /// directory, at `dir` or above it — so a search scoped to it is answered from disk.
    func skipsContents(of dir: String) -> Bool {
        let probe = dir == "/" ? "/x" : dir + "/x"
        let rules = Rules(self)
        guard governingRoot(probe) != nil else { return false }
        if !nameRulesAdmit(probe, rules) { return true }
        return tagCandidates(probe, rules).contains { FileManager.default.fileExists(atPath: $0 + "/CACHEDIR.TAG") }
    }

    /// Ancestors of `path` (below its root) that the CACHEDIR.TAG rule may exclude.
    func tagCandidates(_ path: String, _ rules: Rules) -> [String] {
        guard let root = governingRoot(path), rules.tagNames.count > 0 else { return [] }
        var out: [String] = []
        var cur = (path as NSString).deletingLastPathComponent
        while cur.count > root.count {
            if rules.needsTagCheck(ArraySlice((cur as NSString).lastPathComponent.utf8)) { out.append(cur) }
            cur = (cur as NSString).deletingLastPathComponent
        }
        return out
    }
}
