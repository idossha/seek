import AppKit
import QuickLookThumbnailing
import SeekAPI
import UniformTypeIdentifiers

/// What the preview pane shows about an item besides the hit itself, learned without reading the
/// item's contents (docs/ARCHITECTURE.md §8.14).
public struct FileFacts: Equatable {
    public var size: Int64?
    public var modified: Date?
    /// A cloud placeholder whose data is not on disk (`SF_DATALESS`): it gets no thumbnail, so
    /// previewing never starts a download.
    public var dataless = false
    /// An app's `CFBundleShortVersionString`.
    public var version: String?

    public init(size: Int64? = nil, modified: Date? = nil, dataless: Bool = false, version: String? = nil) {
        (self.size, self.modified, self.dataless, self.version) = (size, modified, dataless, version)
    }
}

/// Where the pane's facts and thumbnails come from (§8.14). The app uses Quick Look; `--render`
/// and the tests use `FixturePreviewSource`, so they never call Quick Look or touch the disk.
public protocol PreviewSource: AnyObject {
    /// Cheap and synchronous: one `lstat` (and an app's Info.plist), never the item's contents.
    func facts(for hit: SearchHit) -> FileFacts
    /// Calls `completion` on the main thread with the thumbnail, or nil when there is none.
    /// Returns the action that cancels the request.
    func thumbnail(for path: String, size: CGSize, scale: CGFloat,
                   completion: @escaping @MainActor (NSImage?) -> Void) -> () -> Void
}

/// The system's thumbnailer (QuickLookThumbnailing, part of macOS): it reads the file, off the main
/// thread, in its own service; Seek never does.
public final class QuickLookPreviewSource: PreviewSource {
    public init() {}

    public func facts(for hit: SearchHit) -> FileFacts {
        var facts = FileFacts()
        var st = stat()
        if lstat(hit.path, &st) == 0 {
            facts.size = Int64(st.st_size)
            facts.modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            facts.dataless = st.st_flags & 0x4000_0000 != 0  // SF_DATALESS, <sys/stat.h>
        }
        if hit.kind == .app {
            facts.version = NSDictionary(contentsOfFile: hit.path + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
        }
        return facts
    }

    public func thumbnail(for path: String, size: CGSize, scale: CGFloat,
                          completion: @escaping @MainActor (NSImage?) -> Void) -> () -> Void {
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path), size: size, scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation?.nsImage
            DispatchQueue.main.async { completion(image) }
        }
        return { QLThumbnailGenerator.shared.cancel(request) }
    }
}

/// Deterministic facts and a solid-colour thumbnail of a known size, optionally late (§8.14 tests).
public final class FixturePreviewSource: PreviewSource {
    /// sRGB #339966; tests read it back from the rendered PNG.
    public static let color = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1)
    public static let imageSize = CGSize(width: 120, height: 160)
    public static let size: Int64 = 2_400_000
    public static let modified = Date(timeIntervalSince1970: 1_800_000_000)
    public static let version = "1.0"

    /// Seconds before a thumbnail arrives; 0 answers synchronously.
    public var delay: TimeInterval
    /// Paths reported as cloud placeholders.
    public var dataless: Set<String>
    /// Every thumbnail requested, in order (main thread only).
    public private(set) var requests: [String] = []

    public init(delay: TimeInterval = 0, dataless: Set<String> = []) {
        self.delay = delay
        self.dataless = dataless
    }

    public func facts(for hit: SearchHit) -> FileFacts {
        FileFacts(size: hit.kind == .file ? Self.size : nil, modified: hit.kind == .app ? nil : Self.modified,
                  dataless: dataless.contains(hit.path), version: hit.kind == .app ? Self.version : nil)
    }

    public func thumbnail(for path: String, size: CGSize, scale: CGFloat,
                          completion: @escaping @MainActor (NSImage?) -> Void) -> () -> Void {
        requests.append(path)
        let image = NSImage(size: Self.imageSize, flipped: false) { rect in
            Self.color.setFill()
            rect.fill()
            return true
        }
        guard delay > 0 else {
            MainActor.assumeIsolated { completion(image) }
            return {}
        }
        let work = DispatchWorkItem { MainActor.assumeIsolated { completion(image) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return { work.cancel() }
    }
}

/// A small least-recently-used cache of thumbnails, keyed by path and modification time.
struct LRU<Value> {
    let capacity: Int
    private var order: [String] = []
    private var values: [String: Value] = [:]

    init(capacity: Int) { self.capacity = capacity }

    mutating func get(_ key: String) -> Value? {
        guard let value = values[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    mutating func set(_ key: String, _ value: Value) {
        values[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > capacity { values[order.removeFirst()] = nil }
    }

    var count: Int { values.count }
}

/// §8.19: what a drag of an item out of the panel reports to; `PanelController` is the one.
@MainActor
public protocol DragOutSink: AnyObject {
    func dragBegan(_ hit: SearchHit) -> NSPasteboardWriting
    func dragEnded(dropped: Bool)
}

/// The preview's image, which drags its item out like a row does (§8.19). A click without movement
/// does nothing; the drag starts once the pointer has moved 3 pt with the button down.
@MainActor
final class DragImageView: NSImageView, NSDraggingSource {
    weak var drag: DragOutSink?
    var hit: SearchHit?
    private var downAt: NSPoint?

    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { downAt = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, let hit, let drag, hypot(event.locationInWindow.x - start.x,
                                                           event.locationInWindow.y - start.y) >= 3 else { return }
        downAt = nil
        let item = NSDraggingItem(pasteboardWriter: drag.dragBegan(hit))
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        drag?.dragEnded(dropped: !operation.isEmpty)
    }
}

/// The preview pane right of the list (§8.14). Text comes from the hit and `PreviewSource.facts` at
/// once; the thumbnail (files) and the folder listing (directories, a scoped empty-text search
/// through the engine) start only after the selection has rested for `restDelay`, are cancelled
/// when it moves on, and never block typing or selection.
@MainActor
final class PreviewPane: FlippedView {
    static let inset: CGFloat = 16
    static var thumbnailBox: CGSize { CGSize(width: PanelMetrics.previewWidth - 2 * inset, height: 180) }
    static let childLimit = 12

    let image = DragImageView()
    let name = NSTextField(labelWithString: "")
    let details = NSTextField(labelWithString: "")
    let children = NSTextField(labelWithString: "")
    let source: PreviewSource
    let engine: SearchEngine
    let icons: IconCache?
    let fonts: Fonts
    let restDelay: TimeInterval
    let theme: Theme

    private(set) var hit: SearchHit?
    private(set) var detailLines: [String] = []
    private(set) var childNames: [String] = []
    /// True when `image` shows the item's thumbnail rather than its icon.
    private(set) var showsThumbnail = false
    /// The pending folder listing, for tests and `--render` to await.
    private(set) var listing: Task<Void, Never>?
    private var rest: Task<Void, Never>?
    private var cancelThumbnail: (() -> Void)?
    private var cache = LRU<NSImage>(capacity: 24)

    init(source: PreviewSource, engine: SearchEngine, icons: IconCache?, fonts: Fonts, restDelay: TimeInterval,
         theme: Theme = Theme(name: .system)) {
        self.theme = theme
        self.source = source
        self.engine = engine
        self.icons = icons
        self.fonts = fonts
        self.restDelay = restDelay
        super.init(frame: .zero)
        image.imageScaling = .scaleProportionallyUpOrDown
        addSubview(image)
        name.font = fonts.bold(PanelMetrics.titleFontSize)
        name.textColor = theme[.text]
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byCharWrapping  // `Author_Year_Title.pdf` has no spaces to wrap at
        name.cell?.truncatesLastVisibleLine = true
        name.cell?.wraps = true
        for label in [details, children] {
            label.font = fonts.regular(PanelMetrics.detailFontSize)
            label.textColor = theme[.secondaryText]
            label.lineBreakMode = .byTruncatingMiddle
            label.cell?.wraps = false
            label.maximumNumberOfLines = 0
        }
        for label in [name, details, children] { addSubview(label) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows `hit` (nil clears). A repeat of the shown hit changes nothing.
    func show(_ hit: SearchHit?) {
        guard hit?.path != self.hit?.path else { return }
        rest?.cancel()
        listing?.cancel()
        cancelThumbnail?()
        (rest, listing, cancelThumbnail) = (nil, nil, nil)
        self.hit = hit
        image.hit = hit
        showsThumbnail = false
        childNames = []
        guard let hit else { return apply() }
        let facts = source.facts(for: hit)
        let folder = DisplayText.parent(of: hit.path)
        switch hit.kind {
        case .file:
            let size = facts.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let date = (facts.modified ?? hit.modified).map(DisplayText.date)
            detailLines = [DisplayText.fileKind(hit.title), [size, date].compactMap { $0 }.joined(separator: " · "), folder]
        case .directory:
            detailLines = ["Folder", folder]
        case .app:
            detailLines = ["Application", facts.version.map { "Version \($0)" }, hit.bundleID, folder].compactMap { $0 }
        }
        let key = "\(hit.path)|\(facts.modified?.timeIntervalSince1970 ?? 0)"
        if hit.kind == .file, let cached = cache.get(key) {
            image.image = cached
            showsThumbnail = true
        } else {
            image.image = icons?.icon(for: hit) { [weak self] icon in
                MainActor.assumeIsolated {
                    if let self, self.hit?.path == hit.path, !self.showsThumbnail { self.image.image = icon }
                }
            } ?? IconCache.placeholder(hit.kind)
        }
        apply()
        let wantsThumbnail = hit.kind == .file && !facts.dataless && !showsThumbnail
        guard wantsThumbnail || hit.kind == .directory else { return }
        guard restDelay > 0 else { return load(hit, key: key, thumbnail: wantsThumbnail) }
        rest = Task { [weak self, restDelay] in
            try? await Task.sleep(nanoseconds: UInt64(restDelay * 1e9))
            guard !Task.isCancelled else { return }
            self?.load(hit, key: key, thumbnail: wantsThumbnail)
        }
    }

    private func load(_ hit: SearchHit, key: String, thumbnail: Bool) {
        if thumbnail {
            let scale = window?.backingScaleFactor ?? 2
            cancelThumbnail = source.thumbnail(for: hit.path, size: Self.thumbnailBox, scale: scale) { [weak self] image in
                guard let self, let image, self.hit?.path == hit.path else { return }
                self.cache.set(key, image)
                self.image.image = image
                self.showsThumbnail = true
            }
        }
        guard hit.kind == .directory else { return }
        let engine = self.engine
        let folder = DisplayText.parent(of: hit.path)
        listing = Task { [weak self] in
            let response = await engine.search(SearchQuery(text: "", limit: Self.childLimit, scope: hit.path))
            guard let self, let response, !Task.isCancelled, self.hit?.path == hit.path else { return }
            let n = response.totalMatched
            self.detailLines = ["Folder", n == 1 ? "1 item" : "\(n.formatted()) items", folder]
            self.childNames = response.hits.map(\.title)
            self.apply()
        }
    }

    private func apply() {
        name.stringValue = hit?.title ?? ""
        details.stringValue = detailLines.joined(separator: "\n")
        children.stringValue = childNames.joined(separator: "\n")
        if hit == nil { (detailLines, image.image) = ([], nil) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    var imageBox: CGSize {
        switch hit?.kind {
        case .file?: return Self.thumbnailBox
        case .app?: return CGSize(width: 96, height: 96)
        default: return CGSize(width: 64, height: 64)
        }
    }

    override func layout() {
        super.layout()
        let inset = Self.inset, w = bounds.width - 2 * inset, box = imageBox
        let line = ceil(fonts.regular(PanelMetrics.detailFontSize).boundingRectForFont.height)
        var y: CGFloat = 14
        image.frame = NSRect(x: inset + (w - box.width) / 2, y: y, width: box.width, height: box.height)
        y += box.height + 12
        name.frame = NSRect(x: inset, y: y, width: w, height: 36)
        y += 36 + 4
        details.frame = NSRect(x: inset, y: y, width: w, height: CGFloat(detailLines.count) * line)
        y += details.frame.height + 10
        children.frame = NSRect(x: inset, y: y, width: w, height: min(CGFloat(childNames.count) * line, max(bounds.height - y - 8, 0)))
    }
}
