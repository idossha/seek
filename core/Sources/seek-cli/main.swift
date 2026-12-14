// seek-cli — headless driver for SeekCore (docs/ARCHITECTURE.md §9).
// `bench` (M1); `index`, `query` and `bench --real/--delta` (M2); `doctor`, and `query` through the Engine (M3);
// `import vicinae` (M4); `eval` (the relevance evaluation, §12).

import Foundation
import SeekCore

func fail(_ message: String, code: Int32 = 64) -> Never {
    FileHandle.standardError.write(Data("seek-cli: \(message)\n".utf8))
    exit(code)
}

let usage = """
usage: seek-cli bench [--entries N] [--seed S] [--reps R] [--real] [--delta N] [--engine] [--save-snapshot] [--json] [--verbose] [--only q1,q2,...]
  Search latency against docs/ARCHITECTURE.md §10 #1; exits 1 when the bar is missed. Synthetic corpus,
  or with --real the snapshot under $SEEK_HOME; --delta N tombstones N entries and searches them with an
  N-entry delta segment (§6.6). --save-snapshot writes the synthetic corpus as $SEEK_HOME's snapshot for
  the default scope, so `query --timing` measures §10 #2/#7 at the reference size. Measure only in a
  release build. --only replaces the query set. --engine searches through the Engine: the corpus's apps
  as the app segment and 2,000 frecent files (written under $SEEK_HOME/bench-frecent) scored directly.
       seek-cli index [--rebuild] [--root <dir>]... [--json]
  Builds (or, from a valid snapshot, refreshes via FSEvents history) the snapshot; prints counts,
  unreadable directories, wall time and peak resident memory (§6, §10 #3).
       seek-cli query <text> [--limit N] [--scope <dir>] [--root <dir>]... [--sample N] [--json] [--timing]
  One search through the Engine: files from the snapshot (walks first when there is none), apps, and
  frecency. --scope searches inside a directory; with empty text ("") it lists the directory (§5.9). --json prints the encoded SearchResponse. --timing prints process start to answer and
  resident memory (§10 #2, #7); with --json it goes to stderr. --sample N answers from the N-entry
  synthetic sample instead (what `seek-cli sample` prints): no snapshot, no real apps, no state.
       seek-cli sample [--entries N]
  Prints the synthetic sample index as JSON (default 3,000 generated entries plus the named entries
  of the relevance cases, every name invented) — the website's demo index (§9).
       seek-cli doctor
  Effective scope, unreadable directories, snapshot age and validity, config and frecency problems,
  app count, FSEvents. Reads only.
       seek-cli import vicinae [--file <metadata.json>] [--dry-run]
  Seeds frecency from Vicinae's usage file (default ~/.local/share/vicinae/metadata.json): its
  applications: entries, matched to installed apps by bundle id. Merges, never lowering a count;
  reads the Vicinae file only. Refuses while Seek is running.
       seek-cli eval [--cases <file>] [--real] [--redact | --show-paths] [--json]
  The relevance evaluation (§12): every case's rank, per-category top-1 / top-3 / MRR; exits 1 when a
  gate case fails. Built-in cases on the synthetic corpus by default; --cases reads another file;
  --real runs it against your index (default file ~/.config/seek/eval-cases.json), reading only, and
  redacts the report to case ids, categories and ranks; --show-paths prints queries and paths;
  --redact redacts any run.
"""

/// Query set for §10 #1: every length 1–20, hits, misses, multi-token,
/// typo-tier (`grosmark`, `seabrds`, `transprt`) and dropped-token (`hualing et al 2021`).
/// Words come from the synthetic vocabulary (`Synthetic.swift`).
var benchQueries = [
    "s", "a", "m", "t", "p", "d", "c", "x", "r", "g",
    "sa", "pd", "ma", "te", "re", "co", "gr", "vs", "fi", "zz",
    "saf", "vsc", "pdf", "gro", "con", "map", "ice", "zzq", "lua", "gis",
    "hual", "sedi", "main", "conf", "poly", "kelp", "reef", "qxzv", "slac", "spot",
    "hualing", "grosmark", "plankton", "readme", "seabrds", "settings", "zzzzqqqq", "antalek", "turbidity",
    "salinity",
    "grossmark 2019", "2019 grossmark", "coral bleaching", "reference lib", "matcher swift",
    "hualing et al 2021", "nutrient flux", "sediment transpo", "qxjvkwzqxjvkwz", "remote sensing",
    "sediment transprt", "deep ocean cores", "lua telescope", "settings json zed",
]

struct Bucket {
    let name: String
    let range: ClosedRange<Int>
    var samples: [Double] = []
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return .nan }
    let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
    return sorted[max(0, min(sorted.count - 1, rank - 1))]
}

func bench(_ args: [String]) -> Int32 {
    var entries = 1_200_000
    var seed: UInt64 = 2026_12_13
    var reps = 10
    var json = false
    var verbose = false
    var custom = false
    var real = false
    var save = false
    var delta = 0
    var engineMode = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--entries":
            i += 1
            guard i < args.count, let n = Int(args[i]), n > 0 else { fail(usage) }
            entries = n
        case "--seed":
            i += 1
            guard i < args.count, let s = UInt64(args[i]) else { fail(usage) }
            seed = s
        case "--reps":
            i += 1
            guard i < args.count, let r = Int(args[i]), r > 0 else { fail(usage) }
            reps = r
        case "--json": json = true
        case "--real": real = true
        case "--save-snapshot": save = true
        case "--delta":
            i += 1
            guard i < args.count, let n = Int(args[i]), n >= 0 else { fail(usage) }
            delta = n
        case "--verbose": verbose = true
        case "--engine": engineMode = true
        case "--only":
            i += 1
            guard i < args.count else { fail(usage) }
            benchQueries = args[i].components(separatedBy: ",")
            custom = true
        default: fail(usage)
        }
        i += 1
    }

    let t0 = Date()
    let corpus: Corpus
    if real {
        switch Snapshot.load(SeekPaths.snapshot()) {
        case .success(let s): corpus = s.corpus
        case .failure(let e): fail("no usable snapshot at \(SeekPaths.snapshot().path): \(e.reason)", code: 1)
        }
    } else {
        var builder = CorpusBuilder(reservingCapacity: entries)
        SyntheticTree.build(into: &builder, entries: entries, seed: seed)
        corpus = builder.freeze()
    }
    if save {
        guard ProcessInfo.processInfo.environment["SEEK_HOME"] != nil else { fail("--save-snapshot needs SEEK_HOME (never the real cache)") }
        let meta = SnapshotMeta(scope: Scope.defaults().normalized(), lastFullScan: Date(), eventId: 0, volumeUUID: nil, unreadable: [])
        do { try Snapshot.write(corpus, meta: meta, to: SeekPaths.snapshot()) } catch { fail("snapshot write failed: \(error)", code: 1) }
        print("wrote \(SeekPaths.snapshot().path)")
    }
    // A realistic delta (§6.6): N base entries dead, N new entries in a second segment.
    var segments = [Segment(corpus: corpus)]
    if delta > 0 {
        var rng = SeededRandom(seed: seed ^ 0xDE17A)
        var dead = Set<Int32>()
        while dead.count < min(delta, corpus.count) { dead.insert(Int32(rng.int(corpus.count))) }
        var db = CorpusBuilder(reservingCapacity: delta)
        SyntheticTree.build(into: &db, entries: delta, seed: seed ^ 0x5EED)
        segments = [Segment(corpus: corpus, live: (0..<Int32(corpus.count)).filter { !dead.contains($0) }), Segment(corpus: db.freeze())]
    }
    var gen = Generation(segments: segments)
    var engine: Engine?
    if engineMode {
        // The Engine scores the corpus's apps as its app segment, so the file segment excludes them.
        gen = Generation(segments: [Segment(corpus: corpus, live: (0..<Int32(corpus.count)).filter { corpus.kind(Int($0)) != .app })])
        engine = benchEngine(corpus: corpus, seed: seed, files: gen)
    }
    let search: (SearchQuery) -> SearchResponse? = { q in
        engine.map { $0.search(q, isCancelled: { false }) } ?? gen.search(q)
    }
    let buildSeconds = Date().timeIntervalSince(t0)
    let meanPath = Double(corpus.records.reduce(0) { $0 + Int($1.pathLength) }) / Double(max(1, corpus.count))

    var buckets = [
        Bucket(name: "1", range: 1...1), Bucket(name: "2", range: 2...2), Bucket(name: "3", range: 3...3),
        Bucket(name: "4", range: 4...4), Bucket(name: "5-8", range: 5...8), Bucket(name: "9-20", range: 9...20),
    ]
    var matched: [String: Int] = [:]
    for q in benchQueries {
        guard let b = buckets.firstIndex(where: { $0.range.contains(q.count) }) else { fail("query length \(q.count) out of 1–20") }
        _ = search(SearchQuery(text: q))  // warm-up, not recorded
        for _ in 0..<reps {
            let s = DispatchTime.now().uptimeNanoseconds
            guard let r = search(SearchQuery(text: q)) else { fail("search returned nil", code: 1) }
            buckets[b].samples.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6)
            matched[q] = r.totalMatched
        }
        if verbose {
            let mine = buckets[b].samples.suffix(reps).sorted()
            FileHandle.standardError.write(Data(String(format: "%-22@ p50 %6.2f ms  matched %d\n", "\"\(q)\"" as NSString, percentile(mine, 50), matched[q] ?? 0).utf8))
        }
    }

    struct Row: Codable {
        let bucket: String
        let queries: Int
        let samples: Int
        let p50: Double
        let p95: Double
        let max: Double
        let pass: Bool
    }
    func row(_ name: String, _ samples: [Double], _ queries: Int) -> Row {
        let s = samples.sorted()
        let p50 = percentile(s, 50)
        let p95 = percentile(s, 95)
        return Row(bucket: name, queries: queries, samples: s.count, p50: p50, p95: p95, max: s.last ?? .nan,
                   pass: p50 <= 8 && p95 <= 25)
    }
    var rows = buckets.map { b in row(b.name, b.samples, benchQueries.filter { b.range.contains($0.count) }.count) }
    rows.append(row("all", buckets.flatMap(\.samples), benchQueries.count))
    // §5.9: the same queries inside a folder — the home directory (every entry is a
    // candidate: the largest narrowed set) and the paper library — through the
    // matcher with the scope as the index spells it (the Engine's resolution is one
    // `open` + `F_GETPATH`). Skipped with --real, whose paths are not the synthetic tree's.
    if !real {
        for (name, dir) in [("in ~", SyntheticTree.home), ("in lib", SyntheticTree.library)] {
            var samples: [Double] = []
            for q in benchQueries {
                let sq = SearchQuery(text: q, scope: dir)
                _ = gen.search(sq)
                for _ in 0..<reps {
                    let s = DispatchTime.now().uptimeNanoseconds
                    guard gen.search(sq) != nil else { fail("search returned nil", code: 1) }
                    samples.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6)
                }
            }
            rows.append(row(name, samples, benchQueries.count))
        }
    }
    let pass = rows.allSatisfy(\.pass)

    if json {
        struct Report: Codable {
            let entries: Int
            let seed: UInt64
            let meanPathBytes: Double
            let buildSeconds: Double
            let reps: Int
            let bar: String
            let customQuerySet: Bool
            let rows: [Row]
            let pass: Bool
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? enc.encode(Report(entries: gen.count, seed: seed, meanPathBytes: meanPath,
                                           buildSeconds: buildSeconds, reps: reps,
                                           bar: "p50 <= 8 ms, p95 <= 25 ms (§10 #1)", customQuerySet: custom,
                                           rows: rows, pass: pass))) ?? Data()
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    } else {
        print(String(format: "corpus: %d entries (%d distinct parent directories), mean path %.1f bytes, %@ in %.2f s (%@)",
                     corpus.count, corpus.parents.count, meanPath, (real ? "loaded" : "built") as NSString, buildSeconds,
                     (real ? "real snapshot" : "seed \(seed)") as NSString))
        if delta > 0 { print("delta: \(delta) base entries dead, \(delta) entries in a delta segment; searched as one generation of \(gen.count)") }
        if custom { print("custom query set (--only): not the §10 #1 gate") }
        if let engine {
            print("through the Engine: \(engine.status().appCount) apps as the app segment, \(Frecency.load(SeekPaths.frecency()).entries.count) frecent paths scored directly (§5.6)")
        }
        print("bar (§10 #1): p50 <= 8 ms, p95 <= 25 ms for every query length 1-20")
        print("length   queries  samples   p50 ms   p95 ms   max ms  verdict")
        for r in rows {
            print(String(format: "%@ %7d  %7d  %7.2f  %7.2f  %7.2f  %@", r.bucket.padding(toLength: 8, withPad: " ", startingAt: 0) as NSString, r.queries, r.samples,
                         r.p50, r.p95, r.max, (r.pass ? "ok" : "MISSED") as NSString))
        }
        print(pass ? "PASS" : "FAIL: §10 #1 missed")
    }
    return pass ? 0 : 1
}

/// An Engine over `files` (or nothing yet) with the corpus's apps and 2,000 frecent
/// files named like the corpus's own, written under $SEEK_HOME (never the real state).
func benchEngine(corpus: Corpus, seed: UInt64, files: Generation? = nil) -> Engine? {
    guard let home = ProcessInfo.processInfo.environment["SEEK_HOME"], !home.isEmpty else {
        fail("--engine needs SEEK_HOME (it writes a frecency file and 2,000 small files there)")
    }
    guard let files else { return nil }
    let apps = (0..<corpus.count).filter { corpus.kind($0) == .app }.map {
        AppEntry(path: corpus.path($0), title: corpus.title($0), mtime: corpus.records[$0].mtime)
    }
    let dir = home + "/bench-frecent"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var rng = SeededRandom(seed: seed ^ 0xF4EC)
    var names = Set<String>()
    while names.count < 2000 {
        let i = rng.int(corpus.count)
        if corpus.kind(i) == .file { names.insert((corpus.path(i) as NSString).lastPathComponent) }
    }
    let now = Date()
    var entries: [String: Frecency.Entry] = [:]
    for n in names.sorted() {
        let p = dir + "/" + n
        if !FileManager.default.fileExists(atPath: p) { FileManager.default.createFile(atPath: p, contents: nil) }
        let q = String(n.lowercased().prefix(1 + rng.int(4)))
        entries[p] = Frecency.Entry(count: 1 + rng.int(5), lastUsed: now.timeIntervalSince1970 - Double(rng.int(60 * 86400)),
                                    queries: [q: 1])
    }
    do { try Frecency(entries: entries).save(SeekPaths.frecency()) } catch { fail("frecency write failed: \(error)", code: 1) }
    let e = Engine(paths: .current(), apps: apps, files: files, clock: { now })
    e.start(watch: false)
    return e
}

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first {
case "bench": exit(bench(Array(argv.dropFirst())))
case "index": exit(index(Array(argv.dropFirst())))
case "query": exit(query(Array(argv.dropFirst())))
case "doctor": exit(doctor(Array(argv.dropFirst())))
case "import": exit(importCommand(Array(argv.dropFirst())))
case "eval": exit(evalCommand(Array(argv.dropFirst())))
case "sample": exit(sampleCommand(Array(argv.dropFirst())))
default: fail(usage)
}
