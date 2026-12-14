// SeekCore — the engine behind SeekAPI (docs/ARCHITECTURE.md §2): the matcher
// (Matcher, Corpus, Fold), the index (IndexStore, Generation, Walker, Watcher,
// Snapshot, Scope), the app catalog, frecency, the config, and `Engine`, which
// implements `SearchEngine`. Re-exports SeekAPI so a driver imports one module.

@_exported import SeekAPI
