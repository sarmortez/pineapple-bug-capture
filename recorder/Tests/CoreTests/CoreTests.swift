import Foundation
import Testing
@testable import Core

let matcher = PhraseMatcher(names: ["penguin", "pengwin", "penguin's"])
func words(_ s: String, from t: Double = 0) -> [Word] {
    s.split(separator: " ").enumerated().map { Word(String($1), t + Double($0) * 0.4, t + Double($0) * 0.4 + 0.3) }
}

@Suite struct Phrases {
    @Test(arguments: [("so Penguin bug, the map", Phrase.start(.bug)), ("Penguin bug", .start(.bug)), ("Penguin note.", .start(.note)), ("Penguin notes", .start(.note)), ("a penguin idea:", .start(.idea)), ("okay penguin request.", .start(.request)),
                      ("Penguinbug the", .start(.bug)), ("PENGUIN DONE!", .done), ("Penguin bog.", .start(.bug)), ("Penguin Dawn.", .done), ("Penguin's done", .done), ("Penguin stop.", .done), ("Penguinstock.", .done)])
    func heard(_ c: (String, Phrase)) { #expect(matcher.find(in: words(c.0)).map(\.phrase) == [c.1]) }

    @Test(arguments: ["there is a bug", "my penguin is done", "the request is done", "penguin surgery", "bug penguin", "I have an idea", "take a note", "penguin cannot", "debugging penguin", "please stop", "penguin", ""])
    func notHeard(_ s: String) { #expect(matcher.find(in: words(s)).isEmpty) }

    @Test func theTriggerIsChosen() throws {
        let defaults = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../settings.default.json"))
        let s = try Settings.load(defaults: defaults, personal: nil), m = PhraseMatcher(names: s.triggerNames)
        for ok in ["and Pineapple note, the list", "pine apple note", "Pineapples node", "pineapplenote", "Time Apple note"] { #expect(m.find(in: words(ok)).map(\.phrase) == [.start(.note)]) }
        #expect(m.find(in: words("take note")).isEmpty && m.find(in: words("penguin note")).isEmpty && m.find(in: words("a pineapple on the map")).isEmpty && m.find(in: words("so pine apple done")).first?.at == 0.4)
        let own = try Settings.load(defaults: defaults, personal: Data(#"{"triggerWord":"Blue Tiger"}"#.utf8))
        #expect(PhraseMatcher(names: own.triggerNames).find(in: words("blue tiger done")).map(\.phrase) == [.done])
        for bad in ["", "note", "Bug one", "abc", "one two three", "x-ray", "done deal"] { #expect(PhraseMatcher.problem(with: bad) != nil) }
        for good in ["Pineapple", "Blue Tiger", "Penguin"] { #expect(PhraseMatcher.problem(with: good) == nil) }
    }

    @Test func farApartDoesNotCount() { #expect(matcher.find(in: [Word("penguin", 0, 0.3), Word("bug", 3, 3.3)]).isEmpty) }
    @Test func timeIsTheFirstWord() { #expect(matcher.find(in: words("well Penguin bug", from: 10)).first?.at == 10.4) }

    @Test func draftsCountOnce() {
        var g = PhraseTally()
        let bug = Heard(.start(.bug), at: 10, end: 11), bugLater = Heard(.start(.bug), at: 9, end: 14), done = Heard(.done, at: 13, end: 14)
        let first = g.new(in: [bug], isFinal: false), again = g.new(in: [bugLater], isFinal: false)
        let grown = g.new(in: [bugLater, done], isFinal: false), final = g.new(in: [bug, done], isFinal: true)
        let next = g.new(in: [bug], isFinal: true)
        #expect(first == [bug] && again == [] && grown == [done] && final == [] && next == [bug])
    }
}

@Suite struct Recording {
    func front() -> Situation { var s = Situation(); s.on = true; s.tabInFront = true; s.windowShowsTab = true; return s }

    @Test func offAndWaiting() {
        var r = RecordingRules(tail: 60)
        let ok5 = r.decide(Situation(), now: 0).mode == .off; #expect(ok5)
        var s = Situation(); s.on = true; s.windowShowsTab = true
        let ok6 = r.decide(s, now: 0) == Decision(mode: .waiting, sound: false, picture: false); #expect(ok6)
        let ok7 = r.decide(front(), now: 1) == Decision(mode: .recording, sound: true, picture: true); #expect(ok7)
    }
    @Test func tailIsOneMinute() {
        var r = RecordingRules(tail: 60); _ = r.decide(front(), now: 100)
        var s = front(); s.tabInFront = false
        let ok8 = r.decide(s, now: 159) == Decision(mode: .recording, sound: true, picture: true); #expect(ok8)
        let ok9 = r.decide(s, now: 160).mode == .waiting; #expect(ok9)
        let ok10 = r.decide(s, now: 130).mode == .waiting; #expect(ok10) // a tail that ended does not come back
    }
    @Test func otherTabIsNeverPictured() {
        var r = RecordingRules(tail: 60); _ = r.decide(front(), now: 0)
        var s = front(); s.tabInFront = false; s.windowShowsTab = false
        let ok11 = r.decide(s, now: 5) == Decision(mode: .recording, sound: true, picture: false); #expect(ok11)
    }
    @Test func anotherProjectEndsTheTail() {
        var r = RecordingRules(tail: 60); _ = r.decide(front(), now: 0)
        var s = front(); s.tabInFront = false; s.windowShowsTab = false; s.otherProjectInFront = true; s.momentOpen = true
        let open = r.decide(s, now: 5) == Decision(mode: .recording, sound: true, picture: false); #expect(open)
        s.momentOpen = false; let ended = r.decide(s, now: 6).mode == .waiting; #expect(ended)
        s.otherProjectInFront = false; let stays = r.decide(s, now: 7).mode == .waiting; #expect(stays)
    }
    @Test func openMomentOutlivesTheTail() {
        var r = RecordingRules(tail: 60); _ = r.decide(front(), now: 0)
        var s = front(); s.tabInFront = false; s.momentOpen = true
        let ok12 = r.decide(s, now: 120).sound; #expect(ok12)
        s.momentOpen = false
        let ok13 = !r.decide(s, now: 121).sound; #expect(ok13)
    }
    @Test func meetingsCanBeRecorded() {
        for change in [{ $0.microphoneUsers = ["Zoom"] }, { $0.callApp = "Zoom" }] as [(inout Situation) -> Void] {
            var r = RecordingRules(tail: 60); var s = front(); change(&s); s.throughMeetings = true
            let goesOn = r.decide(s, now: 0).sound; #expect(goesOn)
            s.pausedByUser = true
            let paused = !r.decide(s, now: 1).sound; #expect(paused)
        }
    }
    @Test func choiceEndsWithTheMeeting() {
        var c = MeetingChoice(); c.update(inMeeting: true, now: 0); #expect(!c.active)
        c.choose(now: 0); c.update(inMeeting: true, now: 100); c.update(inMeeting: false, now: 130); #expect(c.active)
        c.update(inMeeting: true, now: 140); c.update(inMeeting: false, now: 199); #expect(c.active)
        c.update(inMeeting: false, now: 200); #expect(!c.active)
        c.update(inMeeting: true, now: 201); #expect(!c.active)
    }
    @Test func pausesWinOverEverything() {
        for change in [{ $0.microphoneUsers = ["Zoom"] }, { $0.callApp = "Zoom" }, { $0.pausedByUser = true }, { $0.problem = "x" }, { $0.asleep = true }] as [(inout Situation) -> Void] {
            var r = RecordingRules(tail: 60); var s = front(); s.momentOpen = true; change(&s)
            let d = r.decide(s, now: 0)
            #expect(!d.sound && !d.picture && d.mode != .recording)
            let ok14 = r.decide(front(), now: 1).sound; #expect(ok14)
        }
    }
}

@Suite struct Moments {
    @Test func startsThirtySecondsBeforeOrAtRecordingStart() {
        var t = MomentTracker(before: 30, longest: 180, silence: 60)
        _ = t.begin(.bug, at: 100, recordingSince: 10, how: "voice"); #expect(t.open?.start == 70)
        _ = t.begin(.bug, at: 100, recordingSince: 90, how: "voice"); #expect(t.open?.start == 90)
        _ = t.begin(.bug, at: 100, recordingSince: nil, how: "voice"); #expect(t.open?.start == 100)
    }
    @Test func closesAfterThreeMinutes() {
        var t = MomentTracker(before: 30, longest: 180, silence: 60)
        _ = t.begin(.bug, at: 100, recordingSince: 0, how: "voice")
        let ok15 = t.closeIfDue(now: 279, lastVoice: 278) == nil; #expect(ok15)
        let ok16 = t.closeIfDue(now: 290, lastVoice: 289)?.end == 280; #expect(ok16)
        #expect(t.open == nil)
    }
    @Test func newStartSavesTheOpenOne() {
        var t = MomentTracker(before: 30, longest: 180, silence: 60)
        _ = t.begin(.bug, at: 100, recordingSince: 0, how: "voice")
        let saved = t.begin(.request, at: 120, recordingSince: 0, how: "voice")
        #expect(saved?.kind == .bug && saved?.end == 120 && t.open?.kind == .request)
    }
    @Test func ideaMayBeLongAndMentionItself() {
        let heard = [Heard(.start(.idea), at: 100, end: 101), Heard(.start(.idea), at: 400, end: 401), Heard(.done, at: 900, end: 901), Heard(.start(.idea), at: 1000, end: 1001)]
        let m = MomentTracker.moments(from: heard, words: [], stretches: [0...3000], before: 30, longest: 1200, silence: 0, how: "voice")
        #expect(m.map(\.markedAt) == [100, 1000] && m.map(\.end) == [901, 2200])
    }

    @Test func silenceEndsAMomentButAPauseDoesNot() {
        var t = MomentTracker(before: 30, longest: 1200, silence: 90)
        _ = t.begin(.note, at: 100, recordingSince: 0, how: "voice")
        let early = t.closeIfDue(now: 250, lastVoice: 170), done = t.closeIfDue(now: 262, lastVoice: 170)
        #expect(early == nil && done?.end == 260)
        _ = t.begin(.note, at: 300, recordingSince: 0, how: "shortcut")   // nothing said at all
        let quiet = t.closeIfDue(now: 391, lastVoice: 170); #expect(quiet?.end == 390)
        // The end-of-day check finds the same end from the words.
        let words = stride(from: 100.0, to: 200, by: 40).map { Word("x", $0, $0 + 1) } + [Word("later", 900, 901)]
        let m = MomentTracker.moments(from: [Heard(.start(.note), at: 100, end: 101), Heard(.done, at: 902, end: 903)], words: words, stretches: [0...1000], before: 30, longest: 1200, silence: 90, how: "found later")
        #expect(m.map(\.end) == [271])
    }
    @Test func projectsAreChecked() {
        let ok = #"{"id":"shop","name":"Shop","addresses":["https://shop.example"],"build":"/x"}"#
        #expect(Project.load(Data(ok.utf8))?.name == "Shop")
        #expect(Project.load(Data(ok.replacingOccurrences(of: "\"shop\",\"name", with: "\"../x\",\"name").utf8)) == nil && Project.load(Data("{}".utf8)) == nil)
        let first = Data(ok.replacingOccurrences(of: #""id":"shop""#, with: #""id":"","removed":5"#).utf8)
        #expect(Project.load(first) == nil && Project.load(first, first: true)?.removed == 5 && Project.load(Data(ok.utf8), first: true) == nil)
    }

    @Test func endOfDay() {
        let heard = [Heard(.start(.bug), at: 100, end: 101), Heard(.done, at: 120, end: 121), Heard(.start(.request), at: 480, end: 481)]
        let m = MomentTracker.moments(from: heard, words: [], stretches: [0...300, 470...500], before: 30, longest: 180, silence: 60, how: "found later")
        #expect(m.map(\.start) == [70, 470] && m.map(\.end) == [121, 500])
    }
}

@Suite struct Files {
    @Test func deletion() {
        let now = 1_800_000_000.0, ms = { (h: Double) in String(Int((now - h * 3600) * 1000)) }
        let old = ms(25), new = ms(23)
        #expect(Retention.expired(["\(old).mov", "\(old).notes.jsonl", "\(new).mov", "settings.json", "2026-12-22_bug", ".DS_Store"], now: now, keepHours: 24) == ["\(old).mov", "\(old).notes.jsonl"])
    }
    @Test func stopHour() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!
        let nine = c.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 9))!
        #expect(Clock.nextStop(after: nine, hour: 4, calendar: c) == c.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 4)))
    }
    @Test func settingsMerge() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../settings.default.json")
        let s = try Settings.load(defaults: Data(contentsOf: root), personal: Data(#"{"tailSeconds": 5}"#.utf8))
        #expect(s.tailSeconds == 5 && s.secondsBeforePhrase == 30 && s.addresses.isEmpty)
        #expect(Shortcut(s.bugShortcut)?.key == "b" && Shortcut("b") == nil && Shortcut("control+option") == nil)
        for w in s.callWindows { _ = try NSRegularExpression(pattern: w.title) }
    }

    @Test func onlyChangesAreSaved() throws {
        let defaults = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../settings.default.json"))
        var s = try Settings.load(defaults: defaults, personal: Data("{}".utf8))
        #expect(try JSONSerialization.jsonObject(with: s.personal(over: defaults)) as? [String: String] == [:])
        s.microphone = "Jabra"; s.tailSeconds = 90; s.ignoredMicrophoneApps = ["us.zoom.xos"]
        let saved = try s.personal(over: defaults)
        #expect((try JSONSerialization.jsonObject(with: saved) as? [String: Any])?.keys.sorted() == ["ignoredMicrophoneApps", "microphone", "tailSeconds"])
        #expect(try Settings.load(defaults: defaults, personal: saved) == s)
        #expect(Shortcut("option+control+b")?.signs == "⌃⌥B")
    }
}

@Suite struct Cleaning {
    @Test func addresses() {
        #expect(Clean.address("https://a.app/en/x?page=12&token=abc&resetCode=99#access_token=zz&tab=2") == "https://a.app/en/x?page=12&token=[removed]&resetCode=[removed]#access_token=[removed]&tab=2")
        #expect(Clean.address("https://u:p@a.app/x") == "https://a.app/x")
        #expect(Clean.address("https://a.app/orders?id=5") == "https://a.app/orders?id=5")
    }
    @Test func texts() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcDEF123"
        #expect(!Clean.text("failed with \(jwt)").contains("eyJ"))
        #expect(!Clean.text("Authorization: Bearer abc.def").contains("abc.def"))
        #expect(!Clean.text("late token=supersecret123 {\"password\": \"hunter2\"}").contains("supersecret") && !Clean.text("{\"password\": \"hunter2\"}").contains("hunter2"))
        #expect(Clean.text("Unexpected token < in JSON") == "Unexpected token < in JSON")
        #expect(Clean.text("GET https://a.app/x?key=1 failed") == "GET https://a.app/x?key=[removed] failed")
        #expect(Clean.text("Cannot read properties of undefined") == "Cannot read properties of undefined")
    }
    @Test func allowed() {
        let a = ["https://shop.example"]
        #expect(Clean.isAllowed("https://shop.example/en", a))
        #expect(!Clean.isAllowed("https://shop.example.evil.com/", a) && !Clean.isAllowed("http://shop.example/", a) && !Clean.isAllowed("", a))
    }
}
