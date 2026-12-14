import Foundation
import SeekAPI

/// The panel's state and every action on it, with no AppKit. Views render `hits` and
/// `selectedIndex` and forward input here; they compute, sort and filter nothing
/// (docs/ARCHITECTURE.md §8.1).
@MainActor
public final class SearchController {
    public let engine: SearchEngine
    public let opener: Opener
    public let limit: Int
    /// §8.18: the terminal and editor argv templates, and where Open With ▸ gets its applications.
    public let templates: LaunchTemplates
    public let apps: AppChooser
    /// §8.18: the ⌘K action menu for the selected row; nil when closed.
    public private(set) var menu: ActionMenu?

    public private(set) var query = ""
    /// Exactly the last accepted `SearchResponse.hits`, in order.
    public private(set) var hits: [SearchHit] = []
    public private(set) var selectedIndex: Int?
    /// The query `hits` answer (nil before the first answer and after `clear`).
    public private(set) var answered: SearchQuery?
    /// The outstanding search; awaiting it waits for the list to reflect `query`.
    public private(set) var latest: Task<Void, Never>?
    public var onUpdate: (() -> Void)?

    /// §8.15: the folders Tab entered, innermost last; every search runs inside the last one.
    public private(set) var scopes: [String] = []
    /// §8.17: the searches acted on, persisted in `historyFile`.
    public private(set) var history: SearchHistory
    public private(set) var historyProblem: String?
    /// Non-nil while ↑ / ↓ walk the history.
    public private(set) var recall: HistoryRecall?
    let historyFile: URL?

    private var generation = 0

    public init(engine: SearchEngine, opener: Opener, limit: Int = 50, historyFile: URL? = nil,
                templates: LaunchTemplates = .defaults(ghosttyInstalled: false), apps: AppChooser = FixtureAppChooser()) {
        self.engine = engine
        self.opener = opener
        self.limit = limit
        self.templates = templates
        self.apps = apps
        self.historyFile = historyFile
        let loaded = StateFile.load(SearchHistory.self, from: historyFile, what: "search history")
        history = loaded.value ?? SearchHistory()
        historyProblem = loaded.problem
    }

    public var selectedHit: SearchHit? { selectedIndex.map { hits[$0] } }
    public var scope: String? { scopes.last }
    public var inHistory: Bool { recall != nil }
    /// §8.16: the hits are the engine's recents — they answer empty text with no scope.
    public var showsRecents: Bool {
        guard let answered, !hits.isEmpty else { return false }
        return answered.scope == nil && answered.text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Typed (or set by `--ctl query`) text: leaves history mode keeping the text (§8.17), then searches.
    public func setQuery(_ text: String) {
        recall = nil
        run(text)
    }

    /// §8.5: cancels the outstanding search and starts another off the main thread. The generation
    /// check is the guarantee — cancellation alone is not, because an engine may answer anyway.
    /// History recall and scope changes come through here too, so they are never blocking either.
    private func run(_ text: String) {
        latest?.cancel()
        generation += 1
        let mine = generation
        query = text
        let request = SearchQuery(text: text, limit: limit, scope: scope)
        let engine = self.engine
        latest = Task.detached(priority: .userInitiated) { [weak self] in
            let response = await engine.search(request)
            await self?.accept(response, generation: mine)
        }
    }

    private func accept(_ response: SearchResponse?, generation answered: Int) {
        guard answered == generation, let response else { return }
        hits = response.hits
        self.answered = response.query
        selectedIndex = hits.isEmpty ? nil : 0  // §8.4: first row selected after every update
        onUpdate?()
    }

    /// Moves the selection; leaves history mode keeping the recalled text (§8.17).
    public func move(by delta: Int) {
        recall = nil
        guard !hits.isEmpty else { return }
        selectedIndex = min(max((selectedIndex ?? 0) + delta, 0), hits.count - 1)
        onUpdate?()
    }

    public func select(_ index: Int) {
        guard hits.indices.contains(index) else { return }
        recall = nil
        selectedIndex = index
        onUpdate?()
    }

    // MARK: ↑ / ↓ and history (§8.17)

    /// ↑: older in history mode; at the first row (or with no rows) enters it; otherwise moves up.
    public func up() {
        if var r = recall {
            let text = r.older()
            recall = r
            return run(text)
        }
        guard (selectedIndex ?? 0) == 0 else { return move(by: -1) }
        guard let r = HistoryRecall(entries: history.searches, draft: query) else { return }
        recall = r
        run(r.text)
    }

    /// ↓: newer in history mode, and past the newest the draft returns; otherwise moves down.
    public func down() {
        guard var r = recall else { return move(by: 1) }
        if let text = r.newer() {
            recall = r
            run(text)
        } else {
            recall = nil
            run(r.draft)
        }
    }

    public func clearHistory() {
        recall = nil
        history.clear()
        historyProblem = StateFile.save(history, to: historyFile, what: "search history")
    }

    // MARK: Folder scope (§8.15)

    /// Tab: a directory row scopes to it, a file row to its folder, an app row does nothing.
    /// Returns whether the scope changed.
    @discardableResult
    public func scopeIn() -> Bool {
        guard let hit = selectedHit else { return false }
        switch hit.kind {
        case .directory: enter(scope: hit.path)
        case .file: enter(scope: (hit.path as NSString).deletingLastPathComponent)
        case .app: return false
        }
        return true
    }

    /// Pushes `folder` (unless it already is the scope), clears the text and lists the folder.
    public func enter(scope folder: String) {
        recall = nil
        if folder != scope { scopes.append(folder) }
        run("")
    }

    /// Shift-Tab: pops one level; the last pop returns to the unscoped search with empty text.
    @discardableResult
    public func scopeOut() -> Bool {
        guard !scopes.isEmpty else { return false }
        recall = nil
        scopes.removeLast()
        run("")
        return true
    }

    /// Backspace: in an empty field pops one scope level; otherwise it is the field's (false).
    public func deleteBackward() -> Bool {
        query.isEmpty ? scopeOut() : false
    }

    // MARK: Acting

    /// §8.6: the activation is recorded on the engine before the opener runs. Returns the path acted on.
    /// §8.17: the text it was found with joins the history.
    @discardableResult
    public func activate(_ action: KeyAction, dryRun: Bool = false) -> String? {
        guard let hit = selectedHit else { return nil }
        if dryRun { return hit.path }
        guard [.open, .reveal, .copyPath].contains(action) else { return nil }
        record(hit)
        switch action {
        case .open: opener.open(path: hit.path)
        case .reveal: opener.reveal(path: hit.path)
        case .copyPath: opener.copyPath(hit.path)
        default: return nil
        }
        return hit.path
    }

    /// §8.6, §8.17: what every activation records — frecency on the engine, then the text it was found
    /// with in the history — before anything is performed. ↩, the action menu and a drop share it.
    public func record(_ hit: SearchHit) {
        engine.recordActivation(hit, query: query)
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            history.record(query)
            historyProblem = StateFile.save(history, to: historyFile, what: "search history")
        }
        recall = nil
    }

    // MARK: Action menu (§8.18)

    /// ⌘K: opens the menu for the selected row, or closes it. Returns whether it is open.
    @discardableResult
    public func toggleMenu() -> Bool {
        if menu != nil {
            menu = nil
        } else if let hit = selectedHit {
            recall = nil
            menu = ActionMenu(hit: hit)
        }
        return menu != nil
    }

    public func closeMenu() { menu = nil }
    /// Esc: back out of Open With ▸, else close the menu (the panel stays).
    public func menuBack() { if menu?.pop() != true { menu = nil } }
    public func menuMove(by delta: Int) { menu?.move(by: delta) }
    public func setMenuFilter(_ text: String) { menu?.setFilter(text) }
    public func menuDeleteBackward() { if let f = menu?.filter, !f.isEmpty { menu?.setFilter(String(f.dropLast())) } }
    public func selectMenuItem(_ index: Int) {
        guard let m = menu, m.items.indices.contains(index) else { return }
        menu?.move(by: index - (m.selected ?? 0))
    }

    /// What `item` does to `hit`, without doing it.
    public func plan(_ item: ActionItem, for hit: SearchHit) -> ActionPlan {
        let path = hit.path
        let dir = hit.kind == .directory ? path : (path as NSString).deletingLastPathComponent
        switch item.action {
        case .open: return .open(path)
        case .reveal: return .reveal(path)
        case .openWithMenu: return .submenu(ActionList.openWith(apps.applications(toOpen: path)))
        case .openWith(let app): return .openWith(path: path, app: app.path)
        case .terminal: return .launch(LaunchTemplates.substitute(templates.terminal, dir: dir, file: path))
        case .editor: return .launch(LaunchTemplates.substitute(templates.editor, dir: dir, file: path))
        case .copyPath: return .copy(path)
        case .copyTildePath: return .copy(DisplayText.abbreviate(path))
        case .copyName: return .copy((path as NSString).lastPathComponent)
        case .copyBundleID: return .copy(hit.bundleID ?? "")
        case .scopeIn: return .scope(dir)
        }
    }

    /// ↩ in the menu. A submenu opens; Search in Folder / Inside is Tab (nothing recorded); anything
    /// else is recorded exactly as ↩ records (`record`), the menu closes and the opener performs it.
    /// Returns the plan (nil with no item), and whether the panel should hide (not for a copy, a
    /// submenu or a scope). A dry run returns the plan and changes nothing.
    @discardableResult
    public func runMenuItem(dryRun: Bool = false) -> (item: ActionItem, plan: ActionPlan, hides: Bool)? {
        guard let m = menu, let item = m.selectedItem else { return nil }
        let plan = plan(item, for: m.hit)
        if dryRun { return (item, plan, false) }
        switch plan {
        case .submenu(let level):
            menu?.push(level)
            return (item, plan, false)
        case .scope(let folder):
            menu = nil
            enter(scope: folder)
            return (item, plan, false)
        default: break
        }
        record(m.hit)
        menu = nil
        switch plan {
        case .open(let p): opener.open(path: p)
        case .reveal(let p): opener.reveal(path: p)
        case .openWith(let p, let app): opener.open(path: p, withApplication: app)
        case .launch(let argv): opener.launch(argv)
        case .copy(let text): item.action == .copyPath ? opener.copyPath(text) : opener.copy(text)
        case .submenu, .scope: break
        }
        return (item, plan, !item.action.isCopy)
    }

    /// Runs the current text again (the empty box's recents may have changed since the last answer).
    public func refresh() { run(query) }

    /// §8.4: hiding clears the query, the scope (§8.15) and history mode (§8.17).
    public func clear() {
        menu = nil
        scopes = []
        setQuery("")
        hits = []
        answered = nil
        selectedIndex = nil
        onUpdate?()
    }
}
