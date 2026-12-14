// `seek-cli index` and `seek-cli query` (docs/ARCHITECTURE.md §9) over the
// snapshot under $SEEK_HOME (§3).

import Foundation
import SeekCore

/// Peak resident memory of this process, bytes (macOS reports ru_maxrss in bytes).
func peakRSS() -> Int {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    return Int(ru.ru_maxrss)
}

/// Current resident size, physical footprint and peak physical footprint, bytes.
/// Footprint is what the OS charges the process (Activity Monitor's "Memory");
/// resident also counts freed pages malloc has marked reusable.
func currentMemory() -> (resident: Int, footprint: Int, peakFootprint: Int) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? (Int(info.resident_size), Int(info.phys_footprint), Int(info.ledger_phys_footprint_peak)) : (0, 0, 0)
}

/// Seconds since this process was created (kernel start time, so dyld and
/// runtime start-up are included).
func secondsSinceProcessStart() -> Double {
    var kp = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return .nan }
    let st = kp.kp_proc.p_starttime
    var now = timeval()
    gettimeofday(&now, nil)
    return Double(now.tv_sec - st.tv_sec) + Double(now.tv_usec - st.tv_usec) / 1e6
}

/// The config under $SEEK_HOME (§7.3), with `--root` replacing its roots.
func configFrom(_ roots: [String]) -> Config {
    var c = Config.load(SeekPaths.config())
    if !roots.isEmpty { c.roots = roots }
    return c
}

func scopeFrom(_ roots: [String]) -> Scope { configFrom(roots).scope() }

func printJSON<T: Encodable>(_ v: T) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    FileHandle.standardOutput.write(((try? enc.encode(v)) ?? Data()) + Data("\n".utf8))
}

func index(_ args: [String]) -> Int32 {
    var rebuild = false
    var json = false
    var roots: [String] = []
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--rebuild": rebuild = true
        case "--json": json = true
        case "--root":
            i += 1
            guard i < args.count else { fail(usage) }
            roots.append(args[i])
        default: fail(usage)
        }
        i += 1
    }
    let t0 = Date()
    let url = SeekPaths.snapshot()
    let store = IndexStore(scope: scopeFrom(roots), snapshotURL: url)
    store.start(watch: true, rebuild: rebuild)
    guard store.waitUntilCaughtUp(timeout: 900) else { fail("index did not finish within 900 s", code: 1) }
    store.stop()
    let wall = Date().timeIntervalSince(t0)
    let st = store.status()
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0

    struct Report: Encodable {
        let roots: [String]
        let mode: String
        let snapshotProblem: String?
        let files: Int
        let directories: Int
        let entries: Int
        let unreadable: [String]
        let wallSeconds: Double
        let peakResidentBytes: Int
        let peakFootprintBytes: Int
        let residentAfterBytes: Int
        let footprintAfterBytes: Int
        let snapshot: String
        let snapshotBytes: Int
    }
    let mode = store.fullWalkCount > 0 ? "full walk" : "refreshed from FSEvents history"
    let r = Report(roots: store.scope.roots, mode: mode, snapshotProblem: st.snapshotProblem, files: st.fileCount,
                   directories: st.directoryCount, entries: st.fileCount + st.directoryCount, unreadable: st.unreadable,
                   wallSeconds: wall, peakResidentBytes: peakRSS(), peakFootprintBytes: currentMemory().peakFootprint,
                   residentAfterBytes: currentMemory().resident,
                   footprintAfterBytes: currentMemory().footprint,
                   snapshot: url.path, snapshotBytes: size)
    if json {
        printJSON(r)
    } else {
        print("roots: " + r.roots.joined(separator: ", "))
        print("mode: \(mode)" + (rebuild ? " (--rebuild)" : st.snapshotProblem.map { " (snapshot not used: \($0))" } ?? ""))
        print("entries: \(r.entries) (\(r.files) files, \(r.directories) directories)")
        print("unreadable directories: \(r.unreadable.count)")
        for u in r.unreadable { print("  \(u)") }
        print(String(format: "wall time: %.2f s", wall))
        print(String(format: "peak memory: resident %.1f MB, footprint %.1f MB; after: resident %.1f MB, footprint %.1f MB",
                     Double(r.peakResidentBytes) / 1e6, Double(r.peakFootprintBytes) / 1e6,
                     Double(r.residentAfterBytes) / 1e6, Double(r.footprintAfterBytes) / 1e6))
        print(String(format: "snapshot: %@ (%.1f MB)", url.path as NSString, Double(size) / 1e6))
    }
    return 0
}

func query(_ args: [String]) -> Int32 {
    var limit = 20
    var json = false
    var timing = false
    var roots: [String] = []
    var scope: String?
    var sample: Int?
    var words: [String] = []
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--limit":
            i += 1
            guard i < args.count, let n = Int(args[i]), n > 0 else { fail(usage) }
            limit = n
        case "--json": json = true
        case "--timing": timing = true
        case "--root":
            i += 1
            guard i < args.count else { fail(usage) }
            roots.append(args[i])
        case "--scope":
            i += 1
            guard i < args.count else { fail(usage) }
            scope = args[i]
        case "--sample":
            i += 1
            guard i < args.count, let n = Int(args[i]), n > 0 else { fail(usage) }
            sample = n
        default: words.append(args[i])
        }
        i += 1
    }
    guard !words.isEmpty || scope != nil else { fail(usage) }
    if let sample {
        // The website's demo index (Sample.swift): no snapshot, no walk, no real apps or state.
        guard let r = sampleSearch(SearchQuery(text: words.joined(separator: " "), limit: limit, scope: scope), entries: sample) else {
            fail("search cancelled", code: 1)
        }
        if json { printJSON(r) } else {
            for (k, h) in r.hits.enumerated() { print("\(k + 1)\t\(h.kind.rawValue)\t\(h.path)") }
            print("matched \(r.totalMatched) in the \(sample)-entry sample")
        }
        return 0
    }
    let engine = Engine(config: configFrom(roots), paths: .current())
    engine.start(watch: false)
    engine.waitForIndex(timeout: 900)
    guard let r = engine.search(SearchQuery(text: words.joined(separator: " "), limit: limit, scope: scope), isCancelled: { false }) else {
        fail("search cancelled", code: 1)
    }
    let answered = secondsSinceProcessStart()
    let mem = currentMemory()
    let es = engine.status()
    let st = (snapshotProblem: engine.indexStatus()?.snapshotProblem, fileCount: es.fileCount + es.appCount,
              directoryCount: es.directoryCount)
    let timingLines = [
        String(format: "launch to first answer: %.1f ms (process start to this line's data)", answered * 1000),
        String(format: "resident: %.1f MB, footprint: %.1f MB, peak footprint: %.1f MB, peak resident: %.1f MB",
               Double(mem.resident) / 1e6, Double(mem.footprint) / 1e6, Double(mem.peakFootprint) / 1e6,
               Double(peakRSS()) / 1e6),
    ]
    if json {
        // stdout is exactly the encoded SearchResponse (§9); timing goes to stderr.
        printJSON(r)
        if timing { FileHandle.standardError.write(Data((timingLines.joined(separator: "\n") + "\n").utf8)) }
    } else {
        for (k, h) in r.hits.enumerated() {
            print("\(k + 1)\t\(h.kind.rawValue)\t\(h.path)" + (h.kind == .app ? "\t(\(h.title))" : ""))
        }
        print("matched \(r.totalMatched) of \(st.fileCount + st.directoryCount) in \(String(format: "%.2f", Double(r.elapsedNanoseconds) / 1e6)) ms"
              + (st.snapshotProblem.map { " (snapshot not used: \($0))" } ?? ""))
        if timing { timingLines.forEach { print($0) } }
    }
    return 0
}
