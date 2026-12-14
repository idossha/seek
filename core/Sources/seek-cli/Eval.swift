// `seek-cli eval` — the relevance evaluation as a command (docs/ARCHITECTURE.md §9, §12).
// Without arguments: the built-in cases on the synthetic corpus, state in a temporary
// directory. `--cases <file>` reads another cases file (same schema). `--real` runs it against
// the user's index instead — the way an owner keeps probes from their own search history
// outside the repository (default file `~/.config/seek/eval-cases.json`, never tracked).
// `--real` records nothing: cases that record activations are skipped with the reason. Its index
// writes a snapshot under SEEK_HOME, so the owner runs it with SEEK_HOME at a scratch directory.
// `--real` redacts its report to case ids, categories and ranks (an agent's transcript or a CI log
// must not carry private paths or queries); `--show-paths` opts back in. `--redact` forces it
// for any cases file, which is how the redaction is tested without a real index.

import Foundation
import SeekCore

let defaultPrivateCases = NSHomeDirectory() + "/.config/seek/eval-cases.json"

func evalCommand(_ args: [String]) -> Int32 {
    var casesPath: String?
    var real = false
    var json = false
    var redactFlag = false
    var showPaths = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--cases":
            i += 1
            guard i < args.count else { fail(usage) }
            casesPath = args[i]
        case "--real": real = true
        case "--json": json = true
        case "--redact": redactFlag = true
        case "--show-paths": showPaths = true
        default: fail(usage)
        }
        i += 1
    }
    if real && casesPath == nil { casesPath = defaultPrivateCases }
    let redact = redactFlag || (real && !showPaths)
    let suite: RelevanceSuite
    do {
        if let casesPath {
            guard FileManager.default.fileExists(atPath: casesPath) else { fail("no cases file at \(casesPath)", code: 2) }
            suite = try RelevanceSuite.load(URL(fileURLWithPath: casesPath))
        } else {
            suite = try RelevanceSuite.builtIn()
        }
    } catch {
        fail("cases \(casesPath ?? "(built-in)"): \(error)", code: 2)
    }

    let report: RelevanceReport
    if real {
        let engine = Engine(config: Config.load(SeekPaths.config()), paths: .current())
        engine.start(watch: false)
        engine.waitForIndex(timeout: 900)
        let st = engine.status()
        report = RelevanceEval.run(suite, mode: "real index, \(st.fileCount + st.directoryCount) entries + \(st.appCount) apps",
                                   home: NSHomeDirectory(),
                                   base: RelevanceEval.Surface(search: { engine.search($0, isCancelled: { false }) }, record: nil),
                                   fresh: nil, redact: redact)
    } else {
        report = RelevanceEval.runSynthetic(suite, redact: redact)
    }
    if json {
        printJSON(report)
    } else {
        print(report.table())
    }
    return report.gateFailures.isEmpty ? 0 : 1
}
