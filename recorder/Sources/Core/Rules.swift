import Foundation

public enum Mode: Equatable {
    case off, waiting, recording
    case paused(String)
    case blocked(String)
}

public struct Situation {
    public var on = false
    public var pausedByUser = false
    /// Names of other apps using the microphone, or holding a call window open.
    public var microphoneUsers: [String] = []
    public var callApp: String?
    /// Record even though somebody else is on the microphone: by setting, or by the person's choice for this meeting.
    public var throughMeetings = false
    public var inMeeting: Bool { !microphoneUsers.isEmpty || callApp != nil }
    /// A reason recording is impossible right now (permission, disk).
    public var problem: String?
    public var asleep = false
    /// The browser is the front app and its active tab belongs to the project in use.
    public var tabInFront = false
    /// The tab in front belongs to another project: it is not recorded, not even for the minute after leaving.
    public var otherProjectInFront = false
    /// The last such window still shows a tab of that project (it may be behind another app).
    public var windowShowsTab = false
    public var momentOpen = false
    public init() {}
}

/// "Record this meeting anyway". It ends with the meeting, so the next one pauses again.
/// A short silence on the microphone (muted in a browser call) is not the end.
public struct MeetingChoice {
    public static let grace = 60.0
    var lastSeen: Double?
    public init() {}
    public var active: Bool { lastSeen != nil }
    public mutating func choose(now: Double) { lastSeen = now }
    public mutating func clear() { lastSeen = nil }
    public mutating func update(inMeeting: Bool, now: Double) {
        guard let l = lastSeen else { return }
        if inMeeting { lastSeen = now } else if now - l >= Self.grace { lastSeen = nil }
    }
}

public struct Decision: Equatable {
    public var mode: Mode, sound: Bool, picture: Bool
}

/// When to record. Knows nothing about the Mac.
public struct RecordingRules {
    public var tail: Double
    var lastFront: Double?
    public init(tail: Double) { self.tail = tail }
    /// Another project is in use: the minute after leaving does not carry over.
    public mutating func forget() { lastFront = nil }

    public mutating func decide(_ s: Situation, now: Double) -> Decision {
        func still(_ m: Mode) -> Decision { lastFront = nil; return Decision(mode: m, sound: false, picture: false) }
        guard s.on else { return still(.off) }
        if let p = s.problem { return still(.blocked(p)) }
        if s.asleep { return still(.waiting) }
        if s.pausedByUser { return still(.paused("you pressed Pause")) }
        if !s.throughMeetings, let app = s.microphoneUsers.first { return still(.paused("\(app) is using the microphone")) }
        if !s.throughMeetings, let app = s.callApp { return still(.paused("a \(app) call is open")) }
        if s.tabInFront { lastFront = now } else if s.otherProjectInFront { lastFront = nil }
        let inTail = lastFront.map { now - $0 < tail } ?? false
        guard inTail || s.momentOpen else { return still(.waiting) }
        return Decision(mode: .recording, sound: true, picture: s.windowShowsTab)
    }
}

public struct Moment: Codable, Equatable {
    public var kind: Kind
    public var start: Double, markedAt: Double
    public var end: Double?
    public var how: String   // voice | shortcut | found later
    public init(kind: Kind, start: Double, markedAt: Double, end: Double? = nil, how: String) {
        self.kind = kind; self.start = start; self.markedAt = markedAt; self.end = end; self.how = how
    }
}

public struct MomentTracker {
    /// `silence`: a moment ends by itself after this many seconds without a voice (0 = never).
    public var before: Double, longest: Double, silence: Double
    public private(set) var open: Moment?
    public init(before: Double, longest: Double, silence: Double) { self.before = before; self.longest = longest; self.silence = silence }

    /// "Pineapple idea" said again while thinking aloud belongs to the idea that is open.
    public func goesOn(_ k: Kind) -> Bool { k == .idea && open?.kind == .idea }

    /// Returns the moment that had to be closed to make room, if any.
    public mutating func begin(_ kind: Kind, at t: Double, recordingSince: Double?, how: String) -> Moment? {
        let closed = close(at: t)
        open = Moment(kind: kind, start: max(t - before, min(recordingSince ?? t, t)), markedAt: t, how: how)
        return closed
    }

    public mutating func close(at t: Double) -> Moment? {
        guard var m = open else { return nil }
        m.end = min(max(t, m.markedAt), m.markedAt + longest)
        open = nil
        return m
    }

    /// Closes a moment that nobody ended: too long, or silent for too long.
    public mutating func closeIfDue(now: Double, lastVoice: Double) -> Moment? {
        guard let m = open else { return nil }
        var end = m.markedAt + longest
        if silence > 0 { end = min(end, max(lastVoice, m.markedAt) + silence) }
        return now >= end ? close(at: end) : nil
    }

    /// The same rules over a finished transcript (the end-of-day check).
    /// `stretches` are the unbroken recording periods; a moment never crosses one.
    public static func moments(from heard: [Heard], words: [Word], stretches: [ClosedRange<Double>], before: Double, longest: Double, silence: Double, how: String) -> [Moment] {
        var out: [Moment] = []
        for stretch in stretches.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            var t = MomentTracker(before: before, longest: longest, silence: silence)
            let said = words.filter { stretch.contains($0.start) }.sorted { $0.start < $1.start }
            func due(until now: Double) {
                guard var last = t.open?.markedAt else { return }
                for w in said where w.start > last && w.start <= now {
                    if let m = t.closeIfDue(now: w.start, lastVoice: last) { out.append(m); return }
                    last = max(last, w.end)
                }
                if let m = t.closeIfDue(now: now, lastVoice: last) { out.append(m) }
            }
            for h in heard.sorted(by: { $0.at < $1.at }) where stretch.contains(h.at) {
                due(until: h.at)
                switch h.phrase {
                case .start(let k) where t.goesOn(k): break
                case .start(let k): if let m = t.begin(k, at: h.at, recordingSince: stretch.lowerBound, how: how) { out.append(m) }
                case .done: if let m = t.close(at: h.end) { out.append(m) }
                }
            }
            due(until: stretch.upperBound)
            if let m = t.close(at: stretch.upperBound) { out.append(m) }
        }
        return out
    }
}

public enum Clock {
    /// The next time the clock shows `hour`:00 after `date`.
    public static func nextStop(after date: Date, hour: Int, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: 0, second: 0), matchingPolicy: .nextTime)!
    }
}

public enum Retention {
    /// Recording files are named "<start in ms>.<ext>" or "<start in ms>.notes.jsonl". Anything else is left alone.
    public static func expired(_ names: [String], now: Double, keepHours: Double) -> [String] {
        names.filter { name in
            guard let ms = Double(name.prefix(while: { $0 != "." })), ms > 1e12 else { return false }
            return now - ms / 1000 > keepHours * 3600
        }
    }
}
