import Foundation

/// The searches the owner acted on (docs/ARCHITECTURE.md §8.17): the field's text at the moment a
/// hit was opened, revealed or copied, most recent first, a repeat moved to the front, at most
/// `cap`. Its file is the only place query text is ever stored (§8.11 stands for the log).
public struct SearchHistory: Equatable, Codable {
    public static let cap = 200
    public private(set) var searches: [String]

    public init(_ searches: [String] = []) { self.searches = Array(searches.prefix(SearchHistory.cap)) }

    public mutating func record(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        searches.removeAll { $0 == text }
        searches.insert(text, at: 0)
        if searches.count > SearchHistory.cap { searches.removeLast(searches.count - SearchHistory.cap) }
    }

    public mutating func clear() { searches = [] }
}

/// Shell-style recall on ↑ / ↓ (§8.17) as a pure state machine. It exists only while the owner is
/// in history mode: created by the first ↑ (with the text that was in the field as the draft),
/// dropped by anything but ↑ / ↓ and by ↓ past the newest entry.
public struct HistoryRecall: Equatable {
    /// Most recent first, as they were when history mode began.
    public let entries: [String]
    /// What the field held when ↑ entered history mode; ↓ past the newest restores it.
    public let draft: String
    public private(set) var cursor = 0

    /// Nil when there is nothing to recall: ↑ then does nothing.
    public init?(entries: [String], draft: String) {
        guard !entries.isEmpty else { return nil }
        self.entries = entries
        self.draft = draft
    }

    public var text: String { entries[cursor] }

    /// The next older entry; stays on the oldest.
    public mutating func older() -> String {
        cursor = min(cursor + 1, entries.count - 1)
        return text
    }

    /// The next newer entry, or nil past the newest — the caller restores `draft` and leaves.
    public mutating func newer() -> String? {
        guard cursor > 0 else { return nil }
        cursor -= 1
        return text
    }
}

/// The shell's small JSON state files (§3): absent is the default and no problem; unreadable or
/// malformed is the default plus a reported problem, and the file is left as it is until the next
/// write replaces it — the same tolerance as the engine's frecency file (§7.2).
enum StateFile {
    static func load<T: Decodable>(_ type: T.Type, from url: URL?, what: String) -> (value: T?, problem: String?) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return (nil, nil) }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return (nil, "\(what) \(url.path) is unreadable; it is empty this session")
        }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else {
            return (nil, "\(what) \(url.path) is malformed; it is empty this session")
        }
        return (value, nil)
    }

    /// Atomic (temp file + rename), owner-only. Returns the problem, or nil when written (or no file).
    static func save<T: Encodable>(_ value: T, to url: URL?, what: String) -> String? {
        guard let url else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(value).write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return nil
        } catch {
            return "\(what) \(url.path) could not be written: \(error.localizedDescription)"
        }
    }
}

/// `state.json` (§3, §8.14): the shell's own preferences. Unknown keys are ignored; an absent key
/// takes its default.
struct ShellState: Codable {
    /// The preview pane, toggled with ⌘Y; on by default.
    var preview: Bool?
}
