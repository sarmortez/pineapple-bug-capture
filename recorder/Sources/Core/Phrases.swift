import Foundation

/// What was said. A note is the usual one; the others are only a hint for the study, which sorts by what was explained.
public enum Kind: String, Codable, CaseIterable {
    case note, bug, request, idea
    public var name: String { rawValue.capitalized }
}
public enum Phrase: Equatable { case start(Kind), done }

public struct Word: Codable, Equatable {
    public var text: String, start: Double, end: Double
    public init(_ text: String, _ start: Double, _ end: Double) { self.text = text; self.start = start; self.end = end }
}

public struct Heard: Equatable {
    public var phrase: Phrase, at: Double, end: Double
    public init(_ phrase: Phrase, at: Double, end: Double) { self.phrase = phrase; self.at = at; self.end = end }
}

public struct PhraseMatcher {
    let names: Set<String>
    static let notes: Set<String> = ["note", "notes", "noted", "node"]
    static let bugs: Set<String> = ["bug", "bugs", "bugg", "bog", "bud", "bag"]
    static let requests: Set<String> = ["request", "requests"]
    static let ideas: Set<String> = ["idea", "ideas"]
    static let dones: Set<String> = ["done", "dawn", "don", "dun", "dunn", "gunn", "stop", "stopped", "stock"]

    public init(names: [String]) { self.names = Set(names.map(Self.plain)) }

    static func plain(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Every way the recogniser may write the trigger word. A word of the person's own counts as it is spelled.
    public static func spellings(of trigger: String, in table: [String: [String]]) -> [String] { [trigger] + (table[plain(trigger)] ?? []) }

    /// Why a word cannot be the trigger, or nil.
    public static func problem(with trigger: String) -> String? {
        let words = trigger.split(separator: " "), p = plain(trigger)
        if words.isEmpty || words.count > 2 || trigger.contains(where: { !$0.isLetter && $0 != " " }) { return "Use one or two words, letters only." }
        if p.count < 5 { return "Use a longer word: short ones are misheard." }
        let own = PhraseMatcher(names: [String]())
        if words.contains(where: { own.phrase(plain(String($0))) != nil }) { return "Note, bug, request, idea, done and stop come after the word, so they cannot be part of it." }
        return nil
    }

    /// Finds "<name> note|bug|request|idea|done|stop" as neighbouring words (at most 1.5 s apart), or run together ("brainbug").
    /// The name itself may be written as two words ("snap shot").
    public func find(in words: [Word]) -> [Heard] {
        var out: [Heard] = []
        let clean = words.map { (Self.plain($0.text), $0) }.filter { !$0.0.isEmpty }
        for (i, (text, word)) in clean.enumerated() {
            if let p = phrase(text), i > 0, names.contains(clean[i - 1].0), word.start - clean[i - 1].1.end < 1.5 {
                out.append(Heard(p, at: clean[i - 1].1.start, end: word.end))
            } else if let p = phrase(text), i > 1, names.contains(clean[i - 2].0 + clean[i - 1].0), word.start - clean[i - 1].1.end < 1.5, clean[i - 1].1.start - clean[i - 2].1.end < 1 {
                out.append(Heard(p, at: clean[i - 2].1.start, end: word.end))
            } else if let name = names.first(where: { text.hasPrefix($0) && phrase(String(text.dropFirst($0.count))) != nil }) {
                out.append(Heard(phrase(String(text.dropFirst(name.count)))!, at: word.start, end: word.end))
            }
        }
        return out
    }

    func phrase(_ w: String) -> Phrase? {
        if Self.notes.contains(w) { return .start(.note) }
        if Self.bugs.contains(w) { return .start(.bug) }
        if Self.requests.contains(w) { return .start(.request) }
        if Self.ideas.contains(w) { return .start(.idea) }
        if Self.dones.contains(w) { return .done }
        return nil
    }
}

/// Live recognition reports the same words several times (drafts, then the final text), and only the final text
/// carries usable times. Lets each spoken phrase through once, by its place in the utterance.
public struct PhraseTally {
    var passed: [Phrase] = []
    public init() {}
    public mutating func new(in found: [Heard], isFinal: Bool) -> [Heard] {
        defer { if isFinal { passed = [] } }
        guard found.count > passed.count else { return [] }
        let fresh = Array(found[passed.count...])
        passed += fresh.map(\.phrase)
        return fresh
    }
}
