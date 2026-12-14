// Deterministic synthetic corpus shaped like a researcher's home directory: a
// paper library, code repositories, dotfiles, Documents/Downloads clutter and
// ~140 applications. Used by `seek-cli bench` (§10 #1) and, with the named
// entries below, by the relevance evaluation suite (§12, `seek-cli eval`).
// Same seed, same entries, same order.
//
// Every name here is invented: the surnames, paper titles, project and app names
// describe no real person, file or machine (docs/TESTING.md "Test data"). Public
// third-party products appear only as generic examples (Safari, Slack, Finder).
//
// Deliberately absent from the generated part (the named entries add them, so
// each relevance case controls its own competitors): the authors Tavrin, Corsten,
// Halberg, Dörrfeld, Ruzanski, Quan, Brask; the apps Safari, Visual Studio Code,
// PolyGlyph; and any FX-Toolbox tree.

import Foundation

/// SplitMix64: tiny, seedable, identical on every platform.
public struct SeededRandom {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in 0..<n.
    public mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    public mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    public mutating func chance(_ percent: Int) -> Bool { int(100) < percent }
}

public enum SyntheticTree {
    public static let home = "/Users/user"
    public static let library = home + "/Research/reference_library"

    /// Appends synthetic entries to `builder` until it holds at least `entries`
    /// entries (directories are emitted once, as their first file is generated).
    public static func build(into builder: inout CorpusBuilder, entries: Int, seed: UInt64) {
        var g = Generator(seed: seed)
        g.apps(into: &builder)
        while builder.count < entries {
            g.next(into: &builder)
        }
    }
}

/// One named entry of the evaluation corpus: a path, its kind and (for apps) the title.
public struct NamedEntry: Sendable {
    public let path: String
    public let kind: ItemKind
    public let title: String?
}

extension SyntheticTree {
    /// The relevance suite's targets and the adversaries that make each case hard, all invented
    /// (§12). Each group names the property it is here for; the case ids are in
    /// `RelevanceSuite.builtInJSON`. Order matters: entry i gets mtime 1_800_000_000 + i, newer
    /// than anything generated, so the mtime tie-break never rescues a target.
    public static let named: [NamedEntry] = {
        let reefs = library + "/Marine-Ecology/Coral-Reefs"
        let flux = library + "/Hydrology/Sediment-Transport"
        let dev = home + "/Projects"
        func f(_ p: String) -> NamedEntry { NamedEntry(path: p, kind: .file, title: nil) }
        func d(_ p: String) -> NamedEntry { NamedEntry(path: p, kind: .directory, title: nil) }
        func a(_ name: String) -> NamedEntry { NamedEntry(path: "/Applications/\(name).app", kind: .app, title: name) }
        return [
            // G1–G3, X4, T-trans: the target, other years by the same author, figures extracted from it,
            // a paper naming the author in its title, a one-letter-off author, and a name the
            // transposed query `tarvin` scatters through mid-word (`Travel`).
            f(paper1),
            f(reefs + "/Tavrin_2016_Spatiotemporal-Structure-Of-Reef-Heat-Stress.pdf"),
            f(reefs + "/Tavrin_2015_Determinants-Of-Coral-Recovery.pdf"),
            f(reefs + "/_all_extracted/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript__p03_fig1.png"),
            f(reefs + "/_all_extracted/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript__p05_fig2.png"),
            f(reefs + "/Pellam_2018_Measurements-Of-Reef-Temperature_Tavrin-Commentary.pdf"),
            f(reefs + "/Tavrim_2019_Reef-Mapping-Study.pdf"),
            f(home + "/Documents/Reviews/Travel_Report_2018.pdf"),
            // G4, T-del: two papers by one author in one year; a one-letter-off author; a paper
            // matching `et al 2026` (8 query characters, fewer than `halberg 2026`'s 11).
            f(flux + "/Halberg_2026_Sediment-Flux-Steering.pdf"),
            f(flux + "/Halberg_2026_Sediment-Flux-Steering_Supplement-1.pdf"),
            f(flux + "/Holberg_2026_Delta-Formation-In-Flumes.pdf"),
            f(flux + "/Etienne_2026_Alpha-Diversity-Review.pdf"),
            f(home + "/Downloads/halberg-cv-2024.pdf"),
            // G5, U-*: an accented author stored precomposed and decomposed, and an unaccented
            // near-namesake elsewhere.
            f(dorrfeldPrecomposed),
            f(dorrfeldDecomposed),
            f(home + "/Documents/Reviews/Dorrfeld_Lab_Visit_Notes.txt"),
            // G6, T-sub: the author `corstan` misspells by one substitution; a namesake at distance 1
            // from the misspelling too; a name `corstan` scatters through by initials (`corst`+`A`+`N`).
            f(reefs + "/Corsten_2016_Integrating-Reef-Survey-And-Remote-Sensing.pdf"),
            f(reefs + "/Corsten_2019_Alpha-Aftereffects-Of-Heatwaves.pdf"),
            f(library + "/Remote-Sensing/Time-Series/Corstin_2020_Seasonal-Variability.pdf"),
            f(library + "/Remote-Sensing/Time-Series/Corstner_2014_Algae-Networks.pdf"),
            // G7–G9, I-*, A-*: the apps, and files whose names start the same way.
            a("Safari"),
            a("Visual Studio Code"),
            a("PolyGlyph"),
            f(home + "/Downloads/safari-bookmarks-export.html"),
            f(home + "/Documents/Safety_Report_2021.pdf"),
            d(home + "/.vscode"),
            f(home + "/.vscode/extensions.json"),
            f(home + "/Documents/vsc_notes.txt"),
            f(library + "/Oceanography/Sampling/Polymer_2019_Microplastics-In-Surface-Waters.pdf"),
            f(dev + "/polygon-clone/src/polygon.py"),
            f(home + "/Downloads/slack-export-2024.zip"),
            // G10: a hyphenated project name, and names that start almost the same.
            d(dev + "/FX-Toolbox"),
            d(dev + "/FX-Toolbox/fx-toolbox"),
            f(dev + "/FX-Toolbox/fx-toolbox/core/mixer.py"),
            f(dev + "/FX-Toolbox/docs/index.md"),
            f(home + "/Documents/Lab/Fx-Tools_list.txt"),
            f(home + "/Downloads/fx_toolkit_old.zip"),
            // G11: files whose names hold both words of the library directory's name.
            f(home + "/Downloads/reference_library_backup_2023.zip"),
            f(home + "/Documents/Reference-Library-Notes.md"),
            // G12, X3, T-ins: the paper, its supplement and figures, and deeper files containing the name.
            f(ruzanskiFolder + "/" + paper12),
            f(ruzanskiFolder + "/Ruzanski_2025_Low-Cost-3D-Printed-Autosampler_Supplement-1.pdf"),
            f(ruzanskiFolder + "/_all_extracted/Ruzanski_2025_Low-Cost-3D-Printed-Autosampler__p05_fig2.png"),
            f(ruzanskiFolder + "/_all_extracted/Ruzanski_2025_Low-Cost-3D-Printed-Autosampler__p07_fig4.png"),
            f(ruzanskiFolder + "/notes/ruzanski_review_comments.md"),
            f(ruzanskiFolder + "/notes/meeting-with-ruzanski/agenda.md"),
            // X1, D-2: author + year against the same paper's supplement and figure.
            f(flux + "/Quan_2024_Focal-Targets-Deep-Ocean-Cores.pdf"),
            f(flux + "/Quan_2024_Focal-Targets-Deep-Ocean-Cores_Supplement-1.pdf"),
            f(flux + "/_all_extracted/Quan_2024_Focal-Targets-Deep-Ocean-Cores__p04_fig3.png"),
            // L-1: a sentence-long note name (over 80 bytes) and a short name with the same word.
            f(home + "/Documents/Notes/2026-03-14-notes-on-renewing-the-field-permit-so-only-the-north-transect-team-can-sample-this-season.md"),
            f(home + "/Documents/Admin/expired-permit-scan.png"),
            // K-1, K-2 (tracked weaknesses, docs/DECISIONS.md): a long session log that contains the
            // query words literally, and a shallow folder named by both words.
            f(home + "/Research/brask-group/Brask_2025_Glacier-Melt-Feedback.pdf"),
            f(home + "/Documents/Notes/2025-11-02 session log - brask et al 2025 draft review and follow-ups for the reading group.md"),
            d(home + "/Documents/2025-06-11 Qualifying Exam - Brask"),
            // X6: one name as an app, a deeper directory and a newer file: kind breaks the near-tie.
            a("Quillnotes"),
            d(home + "/Projects/archive/Quillnotes"),
            f(home + "/Documents/Quillnotes"),
            // G13: a one-letter file name.
            f(home + "/Desktop/s"),
            // SP-*, SH-1/2, LE-1 (§5.4, §5.6, §5.10): the R6/R7 shape — a paper named by the author,
            // the year and two more words, against a shallow folder and notes whose 10–13-word names
            // hold both words (one of them literally `velkner et al 2023`).
            f(library + "/Glaciology/Velkner_2023_Shelf-Collapse.pdf"),
            d(home + "/Documents/2023 Velkner visit - lab tour, talks and the dinner plans"),
            f(home + "/Documents/Notes/2023-05-02 follow-up questions for velkner on the melt model.md"),
            f(home + "/Documents/Notes/reading group - velkner shelf paper discussion 2023 spring.md"),
            f(home + "/Documents/Notes/2023 field season notes with comments from velkner and others.md"),
            f(home + "/Documents/Notes/2023-06-01 velkner et al 2023 draft comments and reading list.md"),
            // SH-3…5: queries whose two-character token is the point (`v2`, `ui`, `go`), each with a
            // near-twin that lacks it.
            f(home + "/Documents/Reports/field_report_v2.pdf"),
            f(home + "/Documents/Reports/field_report.pdf"),
            f(home + "/Documents/Reports/summary_report_v2.docx"),
            d(dev + "/ui-kit"),
            f(home + "/Documents/go-notes.md"),
        ]
    }()

    /// G1's target: the case most other rows are measured around.
    public static let paper1 = library + "/Marine-Ecology/Coral-Reefs/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf"
    public static let paper12 = "Ruzanski_2025_Low-Cost-3D-Printed-Autosampler.pdf"
    static let ruzanskiFolder = library + "/Field-Methods/Instruments"
    /// The same author stored with ö as one scalar and as o + U+0308 (macOS may store either).
    public static let dorrfeldPrecomposed = library + "/Marine-Ecology/Kelp-Forests/D\u{00F6}rrfeld_2010_Endogenous-Kelp-Canopy-Rhythms.pdf"
    public static let dorrfeldDecomposed = library + "/Oceanography/Kelp-Forests/Do\u{0308}rrfeld_2015_Tuning-Out-The-Noise-In-Tide-Records.pdf"

    /// The evaluation corpus (§12): `entries` generated entries from `seed`, then `named`.
    public static func evaluationCorpus(entries: Int = 60_000, seed: UInt64 = 12) -> Corpus {
        var b = CorpusBuilder()
        build(into: &b, entries: entries, seed: seed)
        for (i, e) in named.enumerated() {
            b.append(path: e.path, kind: e.kind, mtime: 1_800_000_000 + Int64(i), title: e.title)
        }
        return b.freeze()
    }
}

private struct Generator {
    var rng: SeededRandom
    var seenDirs: Set<String> = ["/Users", SyntheticTree.home]
    var seenFiles: Set<String> = []
    let projects: [String]
    /// Each project's directory tree, generated on first use: real repositories
    /// put ~10 files in each directory (the reference machine's home: about 8.4
    /// files per directory `[M2Max]`), not one file per directory.
    var projectDirs: [Int: [String]] = [:]

    init(seed: UInt64) {
        rng = SeededRandom(seed: seed)
        var p = namedProjects
        var r = SeededRandom(seed: seed ^ 0xA5A5)
        while p.count < 1500 {
            let name = "\(r.pick(codeWords))-\(r.pick(codeWords))" + (r.chance(30) ? "-\(r.int(9) + 1)" : "")
            if !p.contains(name) { p.append(name) }
        }
        projects = p
    }

    mutating func mtime() -> Int64 { 1_600_000_000 + Int64(rng.int(170_000_000)) }

    mutating func apps(into b: inout CorpusBuilder) {
        for name in systemApps { add(&b, "/System/Applications/\(name).app", .app, title: name) }
        for name in utilityApps { add(&b, "/System/Applications/Utilities/\(name).app", .app, title: name) }
        for name in thirdPartyApps { add(&b, "/Applications/\(name).app", .app, title: name) }
    }

    mutating func next(into b: inout CorpusBuilder) {
        let roll = rng.int(100)
        switch roll {
        case 0..<22: paper(&b)
        case 22..<70: code(&b)
        case 70..<82: dotfile(&b)
        case 82..<95: clutter(&b)
        default: research(&b)
        }
    }

    // MARK: categories

    mutating func paper(_ b: inout CorpusBuilder) {
        let ti = rng.int(topics.count)
        let topic = topics[ti]
        let sub = subtopics[(ti * 7 + rng.int(5)) % subtopics.count]
        let dir = "\(SyntheticTree.library)/\(topic)/\(sub)"
        let words = (0..<(2 + rng.int(4))).map { _ in rng.pick(titleWords) }
        let stem = "\(rng.pick(authors))_\(1995 + rng.int(32))_\(words.joined(separator: "-"))"
        file(&b, "\(dir)/\(stem).pdf")
        if rng.chance(12) { file(&b, "\(dir)/\(stem)_Supplement-1.pdf") }
        if rng.chance(15) {
            for _ in 0..<(2 + rng.int(6)) {
                let page = String(format: "%02d", 1 + rng.int(30))
                file(&b, "\(dir)/_all_extracted/\(stem)__p\(page)_fig\(1 + rng.int(6)).png")
            }
        }
    }

    mutating func code(_ b: inout CorpusBuilder) {
        let pi = rng.int(projects.count)
        // A group level (`~/Projects/lab/…`) keeps the mean path near the reference 83 bytes.
        var path = "\(SyntheticTree.home)/Projects/\(projectGroups[pi % projectGroups.count])/\(projects[pi])"
        if rng.chance(4) {
            file(&b, path + rng.pick([
                "/.vscode/settings.json", "/.github/workflows/ci.yml", "/README.md", "/LICENSE",
                "/.gitignore", "/Package.swift", "/pyproject.toml", "/Cargo.toml", "/package.json",
            ]))
            return
        }
        if projectDirs[pi] == nil {
            var r = SeededRandom(seed: UInt64(pi) &* 0x9E37_79B9 ^ 0x5EED)
            projectDirs[pi] = (0..<(8 + r.int(53))).map { _ in
                (0..<(1 + r.int(3))).map { _ in r.pick(codeDirs) }.joined(separator: "/")
            }
        }
        path += "/" + rng.pick(projectDirs[pi] ?? ["src"])
        let ext = rng.pick(extensions)
        let w1 = rng.pick(codeWords)
        let w2 = rng.pick(codeWords)
        let base: String
        switch rng.int(5) {
        case 0: base = w1
        case 1: base = "\(w1)_\(w2)"
        case 2: base = "\(w1.capitalized)\(w2.capitalized)"
        case 3: base = "\(w1)-\(w2)"
        default: base = "test_\(w1)"
        }
        file(&b, "\(path)/\(base).\(ext)")
    }

    mutating func dotfile(_ b: inout CorpusBuilder) {
        let h = SyntheticTree.home
        switch rng.int(4) {
        case 0:
            let plugin = rng.pick(nvimPlugins)
            file(&b, "\(h)/.local/share/nvim/lazy/\(plugin)/lua/\(plugin)/\(rng.pick(codeDirs))/\(rng.pick(codeWords))_\(rng.pick(codeWords)).lua")
        case 1:
            file(&b, "\(h)/.config/\(rng.pick(configApps))/\(rng.pick(["config.toml", "settings.json", "init.lua", "keymaps.lua", "theme.yaml", "\(rng.pick(codeWords)).conf"]))")
        case 2:
            file(&b, "\(h)/.dotfiles/\(rng.pick(["zsh", "nvim", "tmux", "git", "scripts", "bin"]))/\(rng.pick(codeDirs))/\(rng.pick(codeWords)).\(rng.pick(["sh", "md", "lua", "zsh", "json"]))")
        default:
            file(&b, "\(h)/.local/state/\(rng.pick(configApps))/\(rng.pick(codeWords))-\(rng.int(9999)).\(rng.pick(["log", "db", "json"]))")
        }
    }

    mutating func clutter(_ b: inout CorpusBuilder) {
        let h = SyntheticTree.home
        let place = rng.pick(["Downloads", "Documents", "Desktop", "Documents/\(rng.pick(docFolders))", "Documents/\(rng.pick(docFolders))/\(rng.pick(docFolders))"])
        let y = 2019 + rng.int(8)
        let m = String(format: "%02d", 1 + rng.int(12))
        let d = String(format: "%02d", 1 + rng.int(28))
        let name: String
        switch rng.int(8) {
        case 0: name = "Screenshot \(y)-\(m)-\(d) at \(rng.int(24)).\(String(format: "%02d", rng.int(60))).\(String(format: "%02d", rng.int(60))).png"
        case 1: name = "Document (\(rng.int(40))).pdf"
        case 2: name = "Scan_\(y)-\(m)-\(d).pdf"
        case 3: name = "invoice-\(y)-\(m).pdf"
        case 4: name = "IMG_\(1000 + rng.int(9000)).HEIC"
        case 5: name = "\(rng.pick(titleWords)) \(rng.pick(titleWords)) final v\(1 + rng.int(4)).docx"
        case 6: name = "\(rng.pick(authors))_\(1995 + rng.int(32))_\(rng.pick(titleWords))-\(rng.pick(titleWords)) copy.pdf"
        default: name = "\(rng.pick(codeWords))_\(rng.pick(docFolders).lowercased())_\(y).\(rng.pick(["xlsx", "csv", "zip", "txt", "key"]))"
        }
        file(&b, "\(h)/\(place)/\(name)")
    }

    mutating func research(_ b: inout CorpusBuilder) {
        let h = SyntheticTree.home
        let proj = rng.pick(["fieldwork", "notes", "experiments", "datasets", "figures", "talks", "grants"])
        file(&b, "\(h)/Research/\(proj)/\(rng.pick(codeDirs))/\(rng.pick(titleWords).lowercased())_\(rng.pick(codeWords)).\(rng.pick(extensions))")
    }

    // MARK: emit

    mutating func file(_ b: inout CorpusBuilder, _ path: String) {
        guard seenFiles.insert(path).inserted else { return }
        var dirs: [String] = []
        var p = Substring(path)
        while let slash = p.lastIndex(of: "/"), slash != p.startIndex {
            p = p[..<slash]
            let d = String(p)
            if !seenDirs.insert(d).inserted { break }
            dirs.append(d)
        }
        for d in dirs.reversed() { add(&b, d, .directory, title: nil) }
        add(&b, path, .file, title: nil)
    }

    mutating func add(_ b: inout CorpusBuilder, _ path: String, _ kind: ItemKind, title: String?) {
        b.append(path: path, kind: kind, mtime: mtime(), title: title)
    }
}

// MARK: vocabulary (invented; see the header)

private let topics = [
    "Marine-Ecology", "Soil-Science", "Hydrology", "Atmospheric-Chemistry", "Glaciology", "Plant-Physiology",
    "Population-Genetics", "Remote-Sensing", "Biogeochemistry", "Paleoclimate", "Conservation", "Entomology",
    "Oceanography", "Statistics", "Field-Methods",
]

private let subtopics = [
    "Coral-Reefs", "Kelp-Forests", "Wetlands", "Permafrost", "Sediment-Transport", "Isotopes", "Pollination",
    "Drought", "Canopy", "Microbiomes", "Seabirds", "Migration", "Sea-Ice", "Groundwater", "Reviews",
    "Instruments", "Field-Sites", "Time-Series", "Models", "Sampling",
]

private let authors = [
    "Grossmark", "Hualing", "Esmerholt", "Rampelberg", "Vörösvári", "Thielbeck", "Saturnell", "Dattaro",
    "Bikkerston", "Paulsrud", "Antalek", "Hermsdorf", "Krausgill", "Wang", "Zhang", "Chen", "Li", "Kim", "Lee",
    "Park", "Smith",
    "Johnson", "Garcia", "Martinez", "Brown", "Davis", "Miller", "Wilson", "Moore", "Taylor", "Anderson",
    "Thomas", "Jackson", "White", "Harris", "Martin", "Thompson", "Robinson", "Clark", "Lewis", "Walker", "Hall",
    "Allen", "Young", "King", "Wright", "Scott", "Green", "Baker", "Adams", "Nelson", "Hill", "Campbell",
    "Mitchell", "Roberts", "Carter", "Phillips", "Evans", "Turner", "Torres", "Parker", "Collins", "Edwards",
    "Stewart", "Morris", "Murphy", "Cook", "Rogers", "Morgan", "Peterson", "Cooper", "Reed", "Bailey", "Bell",
    "Gomez", "Kelly", "Howard", "Ward", "Cox", "Diaz", "Richardson", "Wood", "Watson", "Brooks", "Bennett",
    "Gray", "James", "Reyes", "Cruz", "Hughes", "Price", "Myers", "Long", "Foster", "Sanders", "Ross",
    "Morales", "Powell", "Sullivan", "Russell", "Garvin", "Jenkins", "Gutierrez", "Perry", "Butler", "Barnes",
    "Fisher", "Henderson", "Coleman", "Simmons", "Patterson", "Jordan", "Reynolds", "Hamilton", "Graham",
    "Müller", "Schmidt", "Schneider", "Fischer", "Weber", "Becker", "Hoffmann", "Koch", "Richter", "Wolf",
    "Nakamura", "Tanaka", "Suzuki", "Sato", "Rossi", "Russo", "Bianchi", "Dubois", "Moreau", "Laurent",
    "Novak", "Kowalski", "Nowak", "Jensen", "Hansen", "Nielsen", "Andersson", "Johansson", "Karlsson",
]

private let titleWords = [
    "Precise", "Reef", "Bleaching", "Thresholds", "Deep", "Ocean", "Cores", "Coral", "Recovery", "Heat",
    "Stress", "Marine", "Coastal", "Estuary", "Salinity", "Turbidity", "Nutrient", "Flux", "Sediment",
    "Transport", "Delta", "Channel", "Erosion", "Deposition", "Glacier", "Melt", "Sea", "Ice", "Permafrost",
    "Thaw", "Carbon", "Nitrogen", "Phosphorus", "Cycling", "Soil", "Moisture", "Drought", "Rainfall", "Runoff",
    "Groundwater", "Aquifer", "Recharge", "Wetland", "Restoration", "Canopy", "Cover", "Leaf", "Litter",
    "Decomposition", "Pollinator", "Decline", "Seabirds", "Colony", "Foraging", "Migration", "Routes",
    "Plankton", "Bloom", "Phenology", "Kelp", "Grazing", "Urchin", "Predation", "Fisheries", "Bycatch",
    "Population", "Genetics", "Diversity", "Alpha", "Beta", "Species", "Richness", "Abundance", "Occupancy",
    "Survey", "Transect", "Quadrat", "Sampling", "Design", "Remote", "Sensing", "Satellite", "Imagery", "Lidar",
    "Classification", "Mapping", "Time-Series", "Trends", "Seasonal", "Variability", "Climate", "Warming",
    "Scenarios", "Projection", "Uncertainty", "Model", "Simulation", "Calibration", "Validation", "Field",
    "Experiment", "Mesocosm", "Long-Term", "Monitoring", "Network", "Dynamics", "Feedback", "Resilience",
    "Tipping", "Points", "Isotope", "Tracers", "Radiocarbon", "Dating", "Microbial", "Communities",
    "Metagenomics", "Review", "Meta-Analysis", "Framework", "Toolbox", "Pipeline", "Analysis", "Methods",
    "Accepted", "Manuscript", "Preprint", "Data", "Open", "Software", "Hardware", "Low-Cost", "Sensor",
    "Arrays", "Autonomous", "Floats", "Buoy", "Moorings", "High-Resolution", "Global", "Regional",
]

private let namedProjects = [
    "harbor-kit", "fieldlog", "tidepool", "lantern", "quarry", "orbit-notes", "pebble", "driftwood", "mesa-ui",
    "sparrow", "kelpie", "dune-sim", "reef-viz", "sample-tracker", "atlas-maps", "thesis", "sim-runner",
    "mesh-tools", "lab-scripts", "polygon-clone", "website", "notes-app", "dataset-tools", "bench-kit",
]

private let codeWords = [
    "main", "index", "utils", "config", "setup", "model", "view", "controller", "parser", "lexer", "server",
    "client", "handler", "router", "schema", "types", "helpers", "constants", "cli", "app", "engine",
    "matcher", "builder", "cache", "store", "state", "events", "worker", "queue", "scheduler", "logger",
    "metrics", "plot", "figure", "mesh", "solver", "field", "signal", "filter", "spectrum", "series",
    "sample", "station", "subject", "session", "loader", "writer", "reader", "format", "render", "panel",
    "window", "theme", "keymap", "plugin", "registry", "snapshot", "watcher", "walker", "index_builder",
    "auth", "token", "session_store", "migrate", "seed", "fixtures", "bench", "profile", "trace", "diff",
    "merge", "sync", "export", "import", "convert", "resample", "register", "segment", "atlas", "surface",
]

private let projectGroups = ["lab", "work", "forks", "archive", "experiments"]

private let codeDirs = [
    "src", "lib", "tests", "docs", "scripts", "examples", "assets", "config", "internal", "cmd", "pkg", "api",
    "core", "ui", "utils", "models", "data", "notebooks", "benchmarks", "Sources", "Tests", "components",
    "views", "services", "fixtures", "migrations", "templates", "static", "include", "tools",
]

private let extensions = [
    "py", "swift", "rs", "ts", "tsx", "js", "lua", "md", "json", "yaml", "toml", "c", "h", "cpp", "go", "sh",
    "txt", "m", "ipynb", "html", "css",
]

private let nvimPlugins = [
    "telescope.nvim", "nvim-treesitter", "lualine.nvim", "gitsigns.nvim", "nvim-lspconfig", "nvim-cmp",
    "which-key.nvim", "mini.nvim", "oil.nvim", "fzf-lua", "conform.nvim", "trouble.nvim", "noice.nvim",
    "snacks.nvim", "lazy.nvim", "plenary.nvim", "nvim-dap", "neotest", "harpoon", "flash.nvim",
]

private let configApps = [
    "nvim", "ghostty", "tmux", "zsh", "git", "karabiner", "aerospace", "starship", "lazygit", "btop", "yazi",
    "wezterm", "kitty", "fish", "bat", "gh", "helix", "zed", "raycast", "skhd",
]

private let docFolders = [
    "Grants", "Taxes", "Receipts", "Travel", "Papers", "Reviews", "Teaching", "Admin", "Contracts", "Medical",
    "Presentations", "Posters", "Letters", "Archive", "Reimbursements", "Lab", "Personal", "Insurance",
]

private let systemApps = [
    "Mail", "Notes", "Calendar", "Photos", "Music", "Maps", "Messages", "FaceTime", "Preview", "TextEdit",
    "System Settings", "App Store", "Books", "Calculator", "Chess", "Clock", "Contacts", "Dictionary",
    "Font Book", "Freeform", "Home", "Image Capture", "Podcasts", "QuickTime Player", "Reminders",
    "Shortcuts", "Stickies", "Stocks", "TV", "Voice Memos", "Weather", "Automator", "Photo Booth",
    "Mission Control", "Launchpad", "Time Machine", "Find My", "Passwords", "iPhone Mirroring", "Siri",
]

private let utilityApps = [
    "Terminal", "Activity Monitor", "Console", "Disk Utility", "Keychain Access", "Screenshot",
    "Script Editor", "System Information", "VoiceOver Utility", "Bluetooth File Exchange",
    "ColorSync Utility", "Grapher", "Migration Assistant", "AirPort Utility", "Audio MIDI Setup",
    "Boot Camp Assistant", "Digital Color Meter", "Directory Utility",
]

private let thirdPartyApps = [
    "Slack", "Spotify", "zoom.us", "Firefox", "Google Chrome", "Arc", "Obsidian", "Zotero", "Ghostty", "iTerm",
    "WezTerm", "Docker", "Xcode", "Figma", "Discord", "Telegram", "WhatsApp", "Signal", "1Password", "Raycast",
    "Vicinae", "Rectangle", "Fieldnote", "Tidemark", "Quillpad", "Orbiter", "Lumen Atlas", "Stratum 3",
    "ParaView", "Blender", "Inkscape", "GIMP", "Affinity Designer 2", "Microsoft Word", "Microsoft Excel",
    "Microsoft PowerPoint", "Microsoft Outlook", "Microsoft Teams", "OneDrive", "Dropbox", "Google Drive",
    "Transmit", "Cyberduck", "Postman", "TablePlus", "Sublime Text", "Zed", "Cursor", "Nova", "BBEdit",
    "Tower", "Fork", "GitHub Desktop", "Kaleidoscope", "Steam", "VLC", "IINA", "HandBrake", "The Unarchiver",
    "Keka", "AppCleaner", "Amphetamine", "Bartender 5", "CleanShot X", "Fantastical", "Things3", "Todoist",
    "Bear", "Craft", "Notion", "Linear", "Mimestream", "Spark Desktop", "Hammerspoon", "Karabiner-Elements",
    "BetterTouchTool", "Little Snitch", "Tailscale", "Parallels Desktop", "UTM",
]
