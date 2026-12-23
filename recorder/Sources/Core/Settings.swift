import Foundation

public struct CallWindow: Codable, Equatable, Sendable { public var app: String; public var title: String }

public struct Settings: Codable, Equatable, Sendable {
    /// A simple project without a set-up. Others have a folder of their own: projects/<id>/project.json. No address = none.
    public var projectName: String
    /// The project in use: only its tabs are recorded. Empty = the first one.
    public var currentProject: String
    /// Said before "note" and "done". The same for every project.
    public var triggerWord: String
    public var triggerSpellings: [String: [String]]
    public var addresses: [String]
    public var browsers: [String]
    /// Empty = the built-in microphone, or the best non-Bluetooth one when the lid is closed.
    public var microphone: String
    public var noteShortcut: String
    public var bugShortcut: String
    public var requestShortcut: String
    public var ideaShortcut: String
    /// Pause while another app uses the microphone or a call window is open.
    public var pauseDuringMeetings: Bool
    public var ignoredMicrophoneApps: [String]
    public var callWindows: [CallWindow]
    public var language: String
    public var picturesPerSecond: Int
    public var picturesPerSecondAfterLoad: Int
    public var secondsBeforePhrase: Double
    public var tailSeconds: Double
    public var maxMomentSeconds: Double
    /// A moment ends by itself after this long without a voice. 0 = never.
    public var silenceSeconds: Double
    public var pieceSeconds: Double
    public var keepUnmarkedHours: Double
    public var stopHour: Int
    public var minFreeGB: Double
    public var recheckModel: String
    /// Study the marked moments and write the report after Stop.
    public var reportAfterStop: Bool
    public var reportModel: String

    public var triggerNames: [String] { PhraseMatcher.spellings(of: triggerWord, in: triggerSpellings) }

    /// The shipped defaults with the person's own settings.json laid over them, key by key.
    public static func load(defaults: Data, personal: Data?) throws -> Settings {
        var merged = try JSONSerialization.jsonObject(with: defaults) as? [String: Any] ?? [:]
        if let personal, let own = try JSONSerialization.jsonObject(with: personal) as? [String: Any] {
            merged.merge(own) { _, mine in mine }
        }
        return try JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    /// What to write to the person's own settings.json: only what differs from the shipped defaults,
    /// so that a later change of a default still reaches everybody who never touched it.
    public func personal(over defaults: Data) throws -> Data {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings.load(defaults: defaults, personal: nil))) as? [String: Any] ?? [:]
        let mine = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
        let changed = mine.filter { k, v in !((base[k] as? NSObject)?.isEqual(v) ?? false) }
        return try JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

public struct Shortcut: Equatable {
    public var key: Character
    public var control = false, option = false, command = false, shift = false

    public init?(_ text: String) {
        var found: Character?
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "control", "ctrl": control = true
            case "option", "alt": option = true
            case "command", "cmd": command = true
            case "shift": shift = true
            default:
                guard part.count == 1, found == nil else { return nil }
                found = part.first
            }
        }
        guard let found, control || option || command else { return nil }
        key = found
    }

    /// The signs a Mac menu uses, for example ⌃⌥B.
    public var signs: String { (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key.uppercased() }
}

/// A web app the recorder serves. The recordings, moments and report of one never mix with those of another.
public struct Project: Codable, Equatable, Sendable {
    public var id: String, name: String, addresses: [String]
    /// When it was removed. It is deleted for good 30 days later.
    public var removed: Double?
    public init(id: String, name: String, addresses: [String], removed: Double? = nil) { self.id = id; self.name = name; self.addresses = addresses; self.removed = removed }

    /// `first`: the project in the tool's own folder, which has no id.
    public static func load(_ d: Data, first: Bool = false) -> Project? {
        guard let p = try? JSONDecoder().decode(Project.self, from: d), first ? p.id.isEmpty : p.id.range(of: "^[a-z0-9-]{1,30}$", options: .regularExpression) != nil, !p.name.isEmpty, !p.addresses.isEmpty else { return nil }
        return p
    }
}
