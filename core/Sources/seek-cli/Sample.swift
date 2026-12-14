// `seek-cli sample` and `seek-cli query --sample` — the website's demo index (docs/ARCHITECTURE.md
// §9). The sample is `SyntheticTree.evaluationCorpus(entries:)`: N generated entries plus the named
// entries the relevance cases need, every name invented (docs/TESTING.md "Test data"). `sample`
// prints it as JSON; `query --sample N` answers one query over the same entries through the Engine,
// exactly as the relevance runner does (apps as the app segment, fixed clock, temporary state), so
// the website's matcher can be checked against the real engine on identical data.

import Foundation
import SeekCore

/// The relevance runner's seed (`SyntheticTree.evaluationCorpus`), so the sample is a prefix of its corpus.
let sampleSeed: UInt64 = 12

func sampleCommand(_ args: [String]) -> Int32 {
    var entries = 3000
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--entries":
            i += 1
            guard i < args.count, let n = Int(args[i]), n > 0 else { fail(usage) }
            entries = n
        default: fail(usage)
        }
        i += 1
    }
    let c = SyntheticTree.evaluationCorpus(entries: entries, seed: sampleSeed)
    struct Item: Encodable {
        let kind: String
        let path: String
        let title: String?
        let mtime: Int64
    }
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // One item per line, so a regenerated sample diffs line by line.
    let lines = (0..<c.count).map { k -> String in
        let kind = c.kind(k)
        let item = Item(kind: kind.rawValue, path: c.path(k), title: kind == .app ? c.title(k) : nil, mtime: c.records[k].mtime)
        return String(decoding: (try? enc.encode(item)) ?? Data(), as: UTF8.self)
    }
    print("{\"entries\":\(entries),\"seed\":\(sampleSeed),\"count\":\(c.count),\"items\":[")
    print(lines.joined(separator: ",\n"))
    print("]}")
    return 0
}

/// One search over the sample: through the Engine, or for a scoped query through the file
/// generation with the scope as the index spells it (the sample is not on disk, so the Engine's
/// `F_GETPATH` resolution cannot run — `RelevanceEval.syntheticSurface` does the same).
func sampleSearch(_ q: SearchQuery, entries: Int) -> SearchResponse? {
    let corpus = SyntheticTree.evaluationCorpus(entries: entries, seed: sampleSeed)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-sample-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let engine = RelevanceEval.syntheticEngine(corpus, stateDirectory: dir)
    defer { engine.stop() }
    return RelevanceEval.syntheticSurface(corpus, engine: engine).search(q)
}
