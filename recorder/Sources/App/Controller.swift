import AppKit
import AVFoundation
import Core

/// One project: its web app, and the folder where its recordings, moments and report stay apart from the others.
final class Workspace {
    var project: Project
    let home: Home, clips: Clips, night: Night, recheck: Recheck, window: ReportWindow
    init(_ p: Project, _ h: Home, settings: Settings, script: URL, openProject: @escaping (String) -> Void) {
        project = p; home = h; h.prepare()
        clips = Clips(home: h); night = Night(home: h); window = ReportWindow(night: night, home: h, name: p.name) { openProject(p.id) }
        recheck = Recheck(home: h, settings: settings, clips: clips, script: script)
    }
}

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let home: Home, test: TestPlan?, defaults: Data
    private let recheckScript: URL
    private(set) var spaces: [Workspace] = [], removed: [Project] = []
    private var active = 0   // the current project: only its tabs are recorded
    private var foreign: (window: CGWindowID?, project: Int)?, offered: [String: Double] = [:]   // another project's tab in front
    private var projectWindows: [String: ProjectWindow] = [:]
    private(set) var settings: Settings
    private let writer: PieceWriter, capture = WindowCapture(), live: LivePhrases, bridge: Bridge, badge: Badge, keys = HotKeys()
    private var source: SoundSource?
    private var rules: RecordingRules, tracker: MomentTracker, now = Situation()
    private var mode = Mode.off, recordingSince: Double?, warnings: [String] = []
    private var voice = VoiceDetector(); private let voiceLock = NSLock()
    private var calls: [(app: String, title: NSRegularExpression)] = []
    private var status: NSStatusItem!, ticker: Timer?, stopAt: Date?, ticks = 0
    private var frontWindow: (connection: Int, window: Int)?, map: [String: CGWindowID] = [:], fastUntil = 0.0, pictureWasOn = false
    private var shortcutsOK = true, checking = false, checkWaiting = false, saving = 0
    private var awake: NSObjectProtocol?, choice = MeetingChoice()
    private lazy var settingsWindow = SettingsWindow(controller: self)
    private var space: Workspace { spaces[active] }
    var currentProject: String { space.project.id }
    /// Nothing can be recorded before the person has named a web app.
    var hasProject: Bool { !space.project.addresses.isEmpty }

    private struct Saved: Codable { var on: Bool; var stopAt: Double }

    init(home: Home, settings: Settings, test: TestPlan?, resources: URL, defaults: Data) {
        self.defaults = defaults; self.home = home; self.settings = settings; self.test = test
        badge = Badge(memory: home.run.appendingPathComponent("sign-place.json"))
        recheckScript = resources.appendingPathComponent("transcribe.py")
        let all = home.projects(settings), kept = all.filter { $0.project.removed == nil }, now = kept.first { $0.project.id == settings.currentProject } ?? kept.first ?? all[0]
        writer = PieceWriter(folder: now.home.pieces, longest: settings.pieceSeconds)
        live = LivePhrases(language: settings.language, names: settings.triggerNames)
        rules = RecordingRules(tail: settings.tailSeconds)
        tracker = MomentTracker(before: settings.secondsBeforePhrase, longest: settings.maxMomentSeconds, silence: settings.silenceSeconds)
        bridge = Bridge(allowed: now.project.addresses, installedBuild: Self.addonBuild(home))
        super.init()
        spaces = (kept.isEmpty ? [all[0]] : kept).map { workspace($0.project, $0.home) }
        removed = all.map(\.project).filter { $0.removed != nil }
        active = spaces.firstIndex { $0.project.id == now.project.id } ?? 0
    }
    private static func addonBuild(_ h: Home) -> String? { try? String(contentsOf: h.extensionCopy.appendingPathComponent("build.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
    private func workspace(_ p: Project, _ h: Home) -> Workspace { Workspace(p, h, settings: settings, script: recheckScript) { [weak self] id in self?.openProject(id) } }

    // MARK: Projects

    /// From now on only this project's tabs are recorded, in its own folder.
    func use(_ id: String) {
        guard let i = spaces.firstIndex(where: { $0.project.id == id }) else { return }
        if i != active { leave(); active = i; enter() }
        if settings.currentProject != id { var s = settings; s.currentProject = id; apply(s) }
    }
    private func leave() {
        if tracker.open != nil { finishMoment(at: wallNow(), early: true) }
        soundOff()
    }
    private func enter() {
        writer.move(to: space.home.pieces); bridge.use(space.project.addresses); rules.forget()
        now.tabInFront = false; now.windowShowsTab = false; frontWindow = nil; foreign = nil
        Log.write("project \(active + 1)")
        browserChanged()
        if now.on { sayWhatHappens() }
    }

    /// Reads the projects again after one was added, changed, removed or brought back.
    func reloadProjects() {
        let all = home.projects(settings), old = spaces, was = space
        var live = all.filter { $0.project.removed == nil }; if live.isEmpty { live = [all[0]] }
        if !live.contains(where: { $0.project.id == was.project.id }) { leave() }
        let addresses = was.project.addresses
        spaces = live.map { p in
            guard let w = old.first(where: { $0.project.id == p.project.id }) else { return workspace(p.project, p.home) }
            w.project = p.project; return w
        }
        removed = all.map(\.project).filter { $0.removed != nil }
        bridge.installed(Self.addonBuild(home))
        if let i = spaces.firstIndex(where: { $0 === was }) {
            active = i; foreign = nil
            if was.project.addresses != addresses { bridge.use(was.project.addresses) }
            browserChanged()
        } else { active = 0; enter(); var s = settings; s.currentProject = space.project.id; apply(s) }
    }

    /// Removes a project, or brings it back. Returns what went wrong.
    func change(_ id: String, remove: Bool) -> String? {
        if remove { spaces.first { $0.project.id == id }?.night.stop() }
        let r = Script(home).run("projects.py", [remove ? "remove" : "restore", id.isEmpty ? "first" : id])
        reloadProjects()
        return r.ok ? nil : Script.text(r.out)
    }

    /// Set-ups that were begun and never used.
    var unfinished: [(id: String, name: String)] {
        let all = home.base.appendingPathComponent("setup"), known = Set((spaces.map(\.project) + removed).map(\.id) + ["first"])
        return ((try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? []).sorted().filter { !known.contains($0) }.compactMap { n in
            (try? Data(contentsOf: all.appendingPathComponent("\(n)/draft/project.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.map { (n, $0["name"] as? String ?? n) }
        }
    }
    /// The project's page and its conversation with Claude; nil adds a new one.
    func openProject(_ id: String?) {
        guard test == nil else { return }
        let key = id.map { $0.isEmpty ? "first" : $0 }, w = projectWindows[key ?? "new"] ?? ProjectWindow(self)
        projectWindows[key ?? "new"] = w
        w.onClose = { [weak self] in self?.projectWindows[key ?? "new"] = nil }
        w.show(key)
    }
    var canSetUp: Bool { FileManager.default.fileExists(atPath: home.base.appendingPathComponent("report/setup.py").path) }

    private func offerSwitch() {
        guard let f = foreign else { return }
        let other = spaces[f.project].project
        offered[other.id] = wallNow()
        badge.show(.offer("Recording is for \(space.project.name)", button: "Switch to \(other.name)") { [weak self] in self?.use(other.id) }, seconds: 10)
    }

    // MARK: Start-up

    func applicationDidFinishLaunching(_ n: Notification) {
        calls = settings.callWindows.compactMap { c in (try? NSRegularExpression(pattern: c.title)).map { (c.app, $0) } }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; status.menu = menu
        do { try bridge.listen(at: home.socket) } catch { warn("the add-on connection cannot be opened") }
        bridge.onChange = { [weak self] in self?.browserChanged() }
        bridge.onLoad = { [weak self] c, w in self?.pageLoads(c, w) }
        bridge.onNote = { [writer] d in writer.note(d) }
        bridge.onHello = { [home] in try? Data().write(to: home.run.appendingPathComponent("addon-seen")) }   // install.sh then knows the first set-up is done
        if test != nil { bridge.onTest = { [weak self] d in self?.testCommand(d) } }
        badge.invisible = test?.noBadge == true
        live.onHeard = { [weak self] h in self?.heard(h) }
        capture.onFrame = { [writer] pb, t in writer.picture(pb, at: t) }
        writer.takeVoice = { [weak self] in guard let self else { return [] }; self.voiceLock.lock(); defer { self.voiceLock.unlock() }; return self.voice.takeRanges() }
        badge.place = { [weak self] in guard let self else { return nil }; return (self.badge.offering ? self.foreign?.window : self.windowID).flatMap(Windows.one)?.bounds }
        badge.inFront = { [weak self] in self?.now.tabInFront ?? false }
        badge.canvas.onNote = { [writer] n in if let d = try? JSONSerialization.data(withJSONObject: n) { writer.note(d) } }
        listenForShortcuts(true)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.now.asleep = true; self?.evaluate() }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.now.asleep = false; Log.write("woke"); self?.evaluate() }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.browserChanged() }
        if let d = try? Data(contentsOf: home.state), let s = try? JSONDecoder().decode(Saved.self, from: d), s.on {
            if s.stopAt > wallNow() { Log.write("carrying on after a restart"); start(until: Date(timeIntervalSince1970: s.stopAt)); sayWhatHappens() } else { save(on: false); check() }
        }
        draw()
    }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        if tracker.open != nil { finishMoment(at: wallNow(), quick: true) }
        now.on = false; ticker?.invalidate()   // state.json still says "on": after a restart of the Mac it carries on
        soundOff()
        writer.stop { DispatchQueue.main.async { self.quitWhenSaved(app, tries: 100) } }
        return .terminateLater
    }
    private func quitWhenSaved(_ app: NSApplication, tries: Int) {
        if saving == 0 || tries == 0 { app.reply(toApplicationShouldTerminate: true) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.quitWhenSaved(app, tries: tries - 1) } }
    }

    // MARK: Start, stop, pause

    @objc func startStop() {
        if now.on { stop(); return }
        guard hasProject else { if canSetUp { openProject(nil) } else { openSettings() }; return }
        start(until: Clock.nextStop(after: Date(), hour: settings.stopHour))
        sayWhatHappens()
        if now.problem != nil || !bridge.connected { openSettings() }   // something only the person can put right
    }

    /// Start must never look as if nothing happened: a small sign says whether it records, waits or is paused, and why.
    private func sayWhatHappens() {
        lookForOthers(); evaluate()
        guard now.problem == nil else { return }
        let fresh = space.night.counts().new
        badge.show(.message(sentence() + (fresh > 0 ? ". The report has \(fresh) new" : "")), seconds: 5)
    }

    // MARK: Settings

    func listenForShortcuts(_ on: Bool) {
        guard test == nil else { return }
        keys.removeAll(); shortcutsOK = true
        guard on else { return }
        shortcutsOK = keys.add(settings.noteShortcut) { [weak self] in self?.shortcut(.note) }
        shortcutsOK = keys.add(settings.bugShortcut) { [weak self] in self?.shortcut(.bug) } && shortcutsOK
        shortcutsOK = keys.add(settings.requestShortcut) { [weak self] in self?.shortcut(.request) } && shortcutsOK
        shortcutsOK = keys.add(settings.ideaShortcut) { [weak self] in self?.shortcut(.idea) } && shortcutsOK
        draw()
    }

    /// Saves and uses changed settings at once; nothing has to be restarted.
    func apply(_ s: Settings) {
        guard s != settings else { return }
        let old = settings
        settings = s; spaces.forEach { $0.recheck.settings = s }
        rules.tail = s.tailSeconds; tracker.before = s.secondsBeforePhrase; tracker.longest = s.maxMomentSeconds; tracker.silence = s.silenceSeconds
        do { try s.personal(over: defaults).write(to: home.settings, options: .atomic) } catch { warn("the settings could not be saved") }
        if s.noteShortcut != old.noteShortcut || s.bugShortcut != old.bugShortcut || s.requestShortcut != old.requestShortcut || s.ideaShortcut != old.ideaShortcut { listenForShortcuts(true) }
        if s.triggerWord != old.triggerWord { live.listen(for: s.triggerNames) }
        if s.stopHour != old.stopHour, now.on { stopAt = Clock.nextStop(after: Date(), hour: s.stopHour); save(on: true) }
        if s.microphone != old.microphone, recordingSince != nil { reopenSound() }
        if now.on { lookForOthers(); evaluate() } else { draw() }
    }

    struct Line { var name: String, text: String, good: Bool?, fix: (title: String, url: URL)? = nil }

    /// What the settings window shows at the top: everything recording depends on.
    func lines() -> [Line] {
        func privacy(_ p: String) -> (String, URL) { ("Open System Settings", URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) }
        let screen = CGPreflightScreenCaptureAccess(), mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let shown = bridge.states.values.contains { $0.windows.values.contains { isCurrent($0.address) } }
        let others = OtherApps.usingMicrophone(ignoring: settings.ignoredMicrophoneApps)
        let call = OtherApps.openCall(watchedCalls)
        return [
            Line(name: "Browser", text: bridge.connected ? "Google Chrome, add-on connected" : "The Chrome add-on is not connected", good: bridge.connected, fix: bridge.connected ? nil : ("Show the add-on folder", home.extensionCopy)),
            Line(name: hasProject ? "\(space.project.name) tab" : "Project", text: !hasProject ? "None yet" : shown ? "Open in Chrome" : "No Chrome window shows it now", good: shown ? true : nil),
            Line(name: "Other apps", text: others.first.map { "\($0) is using the microphone, \(goesThroughMeetings ? "recording goes on" : "so recording pauses")" } ?? call.map { "A \($0) call is open, \(goesThroughMeetings ? "recording goes on" : "so recording pauses")" } ?? "None is using the microphone", good: others.isEmpty && call == nil ? true : nil),
            Line(name: "Screen Recording", text: screen ? "Allowed" : "Not allowed yet", good: screen, fix: screen ? nil : privacy("Privacy_ScreenCapture")),
            Line(name: "Microphone", text: mic == .authorized ? "Allowed" : mic == .notDetermined ? "The Mac asks when you press Start" : "Not allowed", good: mic == .authorized ? true : mic == .notDetermined ? nil : false, fix: [.denied, .restricted].contains(mic) ? privacy("Privacy_Microphone") : nil),
        ]
    }
    var isOn: Bool { now.on }
    var isPausedByPerson: Bool { now.pausedByUser }
    private var watchedCalls: [(app: String, title: NSRegularExpression)] { calls.filter { c in !settings.ignoredMicrophoneApps.contains { !$0.isEmpty && c.app.hasPrefix($0) } } }

    func start(until: Date) {
        if test == nil {
            if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.evaluate() } } }
        }
        now.on = true; now.pausedByUser = false; choice.clear(); stopAt = until; save(on: true)
        spaces.forEach { $0.home.deleteExpired(keepHours: settings.keepUnmarkedHours) }
        Log.write("start")
        // Without this macOS slows the timers of an app that has no window. The Mac may still go to sleep.
        if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Listening for spoken bugs") }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.2; RunLoop.main.add(t, forMode: .common); ticker?.invalidate(); ticker = t
        browserChanged()   // the tab may already be in front; the add-on only reports changes
        tick()
    }

    func stop() {
        now.on = false; stopAt = nil; ticker?.invalidate(); ticker = nil; save(on: false)
        Log.write("stop")
        if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        evaluate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.check() }
    }

    @objc func pauseResume() { now.pausedByUser.toggle(); evaluate() }

    /// Paused by a meeting: record anyway until this meeting ends.
    @objc func recordAnyway() {
        guard now.on else { return }
        choice.choose(now: wallNow()); now.pausedByUser = false
        Log.write("records during this meeting")
        browserChanged(); sayWhatHappens()
    }
    var isPausedByMeeting: Bool { if case .paused = mode { !now.pausedByUser && isPausedByOthers } else { false } }

    private func save(on: Bool) { try? JSONEncoder().encode(Saved(on: on, stopAt: stopAt?.timeIntervalSince1970 ?? 0)).write(to: home.state) }

    // MARK: Deciding

    private func tick() {
        ticks += 1
        if let stopAt, Date() >= stopAt { Log.write("stopped by itself"); stop(); return }
        voiceLock.lock(); let spoke = voice.lastVoice; voiceLock.unlock()
        if let m = tracker.closeIfDue(now: wallNow(), lastVoice: spoke) { saveMoment(m) }
        if ticks % 3 == 0 { capture.checkAlive() }
        if ticks % 30 == 1 { now.problem = problem() }
        if now.problem != nil { now.problem = problem() }
        if now.tabInFront || mode == .recording || choice.active || isPausedByOthers { lookForOthers(calls: ticks % 2 == 0) }
        evaluate()
    }

    private var goesThroughMeetings: Bool { !settings.pauseDuringMeetings || choice.active }
    private var isPausedByOthers: Bool { !goesThroughMeetings && now.inMeeting }

    private func problem() -> String? {
        if !CGPreflightScreenCaptureAccess() { return "allow Screen Recording in System Settings, Privacy & Security" }
        if test?.sound == nil, test?.noSound != true, [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) { return "allow the Microphone in System Settings, Privacy & Security" }
        if home.freeGB < settings.minFreeGB { return "less than \(Int(settings.minFreeGB)) GB of disk space is free" }
        return writer.failed
    }

    private func lookForOthers(calls look: Bool = true) {
        if test?.ignoreOtherMicrophones == true { return }
        now.microphoneUsers = OtherApps.usingMicrophone(ignoring: settings.ignoredMicrophoneApps)
        if look { now.callApp = OtherApps.openCall(watchedCalls) }
        choice.update(inMeeting: now.inMeeting, now: wallNow())
    }

    private func browserChanged() {
        guard now.on else { draw(); return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let browserFront = settings.browsers.contains(front)
        var found: (Int, Int)?, other: (window: CGWindowID?, project: Int)?
        for (c, s) in bridge.states {
            guard let w = s.current, let b = s.windows[w], !b.address.isEmpty, (s.focused && browserFront) || test?.assumeFront == true else { continue }
            if isCurrent(b.address) { found = (c, w) } else if let i = spaces.firstIndex(where: { Clean.isAllowed(b.address, $0.project.addresses) }) { other = (findWindow(b), i) }
        }
        if found != nil { other = nil }
        let arrived = other != nil && other?.project != foreign?.project
        foreign = other; now.otherProjectInFront = other != nil
        if badge.offering, other == nil { badge.hide() }
        // Offered when such a tab comes to the front, and then not again for five minutes.
        if arrived, let o = other, tracker.open == nil, !now.pausedByUser, !isPausedByOthers, wallNow() - (offered[spaces[o.project].project.id] ?? 0) > 300 { offerSwitch() }
        let was = now.tabInFront
        now.tabInFront = found != nil
        if let found {
            if frontWindow.map({ $0 != found }) ?? true { fastUntil = wallNow() + 10 }
            frontWindow = found
            let key = "\(found.0)/\(found.1)"
            if map[key].flatMap(Windows.one) == nil { map[key] = findWindow(bridge.states[found.0]!.windows[found.1]!) }
            if !was { lookForOthers() }
        }
        let shows = frontWindow.flatMap { bridge.states[$0.connection]?.windows[$0.window].map { isCurrent($0.address) } } ?? false
        if shows && !now.windowShowsTab { fastUntil = wallNow() + 10 }
        now.windowShowsTab = shows
        if was != now.tabInFront { badge.refresh() }
        evaluate()
    }

    private func isCurrent(_ address: String) -> Bool { Clean.isAllowed(address, space.project.addresses) }

    private func pageLoads(_ c: Int, _ w: Int) {
        guard now.on, frontWindow.map({ $0 == (c, w) }) ?? true else { return }
        badge.canvas.clear()   // it was drawn on the page that has just gone
        fastUntil = wallNow() + 10
        evaluate()
    }

    private var windowID: CGWindowID? { frontWindow.flatMap { map["\($0.connection)/\($0.window)"] } }

    /// The Chrome window with the reported position; among equals, the frontmost.
    private func findWindow(_ b: BrowserWindow) -> CGWindowID? {
        let mine = Windows.all(onScreen: true).filter { w in
            w.layer == 0 && w.bounds.width > 200 && w.bounds.height > 150 && settings.browsers.contains(NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier ?? "")
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 8 && abs(a.minY - b.minY) < 8 && abs(a.width - b.width) < 8 && abs(a.height - b.height) < 8 }
        return (mine.first { near($0.bounds, b.bounds) } ?? (test?.assumeFront == true ? nil : mine.first))?.id
    }

    private func evaluate() {
        now.momentOpen = tracker.open != nil; now.throughMeetings = goesThroughMeetings
        let d = rules.decide(now, now: wallNow())
        if d.sound { soundOn() } else if recordingSince != nil {
            if tracker.open != nil { finishMoment(at: wallNow()) }
            soundOff(); writer.stop()
        }
        if d.picture, let id = windowID, let w = Windows.one(id), w.bounds.width > 50 {
            let rate = wallNow() < fastUntil ? settings.picturesPerSecondAfterLoad : settings.picturesPerSecond
            capture.want(.init(window: id, width: min(Int(w.bounds.width), 8192) & ~1, height: min(Int(w.bounds.height), 8192) & ~1, rate: rate), fresh: !pictureWasOn && recordingSince != nil)
            pictureWasOn = true
        } else {
            if d.picture, let f = frontWindow, let b = bridge.states[f.connection]?.windows[f.window] { map["\(f.connection)/\(f.window)"] = findWindow(b) }
            capture.want(nil)
            if pictureWasOn { writer.pictureOff(); pictureWasOn = false }
        }
        bridge.setRecording(d.sound)
        if d.mode != mode { Log.write("mode \(Self.word(d.mode))"); mode = d.mode }
        watch()
        draw()
    }

    // MARK: Sound

    private func soundOn() {
        guard recordingSince == nil else { return }
        do {
            let s: SoundSource = try test?.sound.map { try FileSound(URL(fileURLWithPath: $0)) } ?? Microphone(wanted: settings.microphone)
            voiceLock.lock(); voice = VoiceDetector(); voiceLock.unlock()
            s.onSound = { [weak self] b, t in
                guard let self else { return }
                self.voiceLock.lock(); let v = self.voice.hears(b, at: wall(t)); self.voiceLock.unlock()
                self.writer.sound(b, at: t)
                self.live.feed(b, at: t, voice: v)
            }
            try s.start()
            source = s; recordingSince = wallNow(); live.start(); warnings = []
        } catch { warn((error as? Problem)?.text ?? "the microphone cannot be opened") }
    }

    private func soundOff() {
        guard recordingSince != nil else { return }
        source?.stop(); source = nil; recordingSince = nil
        capture.want(nil); pictureWasOn = false
        live.stop()
    }

    private func watch() {
        guard let since = recordingSince else { return }
        voiceLock.lock(); let sound = voice.lastNonZero; voiceLock.unlock()
        let silent = wallNow() - max(since, sound) > 15
        warnings.removeAll { $0.hasPrefix("no sound") }
        if silent {
            warn("no sound from \(source?.name ?? "the microphone")")
            // A microphone that vanished (lid closed, device unplugged): open the best one again.
            if ticks % 15 == 0 { reopenSound() }
        }
    }

    private func reopenSound() {
        let keep = recordingSince
        source?.stop(); source = nil; recordingSince = nil; live.stop()
        soundOn()
        if source != nil { recordingSince = keep }
    }

    private func warn(_ s: String) { if !warnings.contains(s) { warnings.append(s); Log.write("warning: \(s)") } }

    // MARK: Moments

    private func heard(_ h: Heard) {
        Log.write(String(format: "heard %@ after %.2f s", "\(h.phrase)", wallNow() - h.end))
        guard recordingSince != nil else { return }
        let name: String = switch h.phrase { case .start(let k): k.rawValue; case .done: "done" }
        if test?.deafTo?.contains(name) == true { return }
        switch h.phrase {
        case .start(let k): begin(k, at: h.at, how: "voice")
        case .done: if let m = tracker.open, h.at > m.markedAt { finishMoment(at: h.end + 0.3) }
        }
    }

    func shortcut(_ k: Kind) {
        if tracker.open != nil { finishMoment(at: wallNow()); return }
        if isPausedByOthers || now.pausedByUser { badge.show(.message("Not recording. " + sentence()), seconds: 3); return }
        if now.on, now.problem == nil, foreign != nil { offerSwitch(); return }
        guard now.on, now.problem == nil else { badge.show(.message("Recorder is off"), seconds: 2); return }
        if recordingSince == nil { lookForOthers(); if isPausedByOthers { evaluate(); badge.show(.message("Not recording. " + sentence()), seconds: 3); return } }
        begin(k, at: wallNow(), how: "shortcut")
        evaluate()
    }

    private func begin(_ k: Kind, at t: Double, how: String) {
        if tracker.goesOn(k) { return }
        if let m = tracker.begin(k, at: t, recordingSince: recordingSince, how: how) { saveMoment(m, quiet: true) }
        badge.show(.marking(k, since: Date(timeIntervalSince1970: t)))
        draw()
    }

    private func finishMoment(at t: Double, quick: Bool = false, early: Bool = false) { if let m = tracker.close(at: t) { saveMoment(m, quick: quick, early: early) } }

    private func saveMoment(_ m: Moment, quick: Bool = false, quiet: Bool = false, early: Bool = false) {
        saving += 1
        // `early`: listening starts anew at once and forgets the unfinished words.
        let clips = space.clips, said = early ? live.words(from: m.start, to: m.end!) : nil
        if !quiet { badge.show(.message("Saved\(spaces.count > 1 ? " in \(space.project.name)" : ""), \(count().total + saving) today"), seconds: 2) }
        // A short wait lets the last words arrive and the file reach the end of the moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 0 : 1.5)) { [self] in
            writer.cut { [self] in
                Task { [self] in
                    _ = await clips.save(m, words: said ?? self.live.words(from: m.start, to: m.end!))
                    DispatchQueue.main.async { self.saving -= 1; self.draw() }
                }
            }
        }
    }

    func count() -> (total: Int, later: Int) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let today = f.string(from: Date().addingTimeInterval(-Double(settings.stopHour) * 3600))
        var seen = Set<Double>()   // one moment may have become several items
        let all = spaces.flatMap { $0.clips.saved() }.filter { seen.insert($0.moment.markedAt).inserted }.filter { f.string(from: Date(timeIntervalSince1970: $0.moment.markedAt - Double(settings.stopHour) * 3600)) == today }
        return (all.count, all.filter { $0.moment.how == "found later" }.count)
    }

    // MARK: End-of-day check

    private func check() {
        guard !checking, !now.on, spaces[0].recheck.installed || spaces[0].night.installed else { return }
        guard Recheck.onMains else {
            checkWaiting = true; draw()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.check() }
            return
        }
        checkWaiting = false; checking = true; draw()
        Task.detached(priority: .utility) { [self] in
            for s in spaces where s.recheck.installed { do { let n = try await s.recheck.run(); Log.write("end-of-day check found \(n.map(String.init) ?? "nothing to check")") }
            catch { Log.write("end-of-day check failed"); await MainActor.run { self.warn("the end-of-day check failed") } } }
            await MainActor.run { self.checking = false; if self.settings.reportAfterStop, self.test == nil { self.spaces.forEach { $0.night.start() } }; self.draw() }
        }
    }

    // MARK: Menu

    static func word(_ m: Mode) -> String {
        switch m { case .off: "off"; case .waiting: "waiting"; case .recording: "recording"; case .paused: "paused"; case .blocked: "blocked" }
    }

    func sentence() -> String {
        if !hasProject { return "No project yet. Add the web app you want to record" }
        return switch mode {
        case .off: checking ? "Off. Checking today's sound for missed phrases" : checkWaiting ? "Off. The check for missed phrases waits for mains power" : "Off"
        case .waiting: if let f = foreign { "On for \(space.project.name). The tab in front belongs to \(spaces[f.project].project.name)" } else { "On. Records when the \(space.project.name) tab is in front" }
        case .recording: (tracker.open == nil ? "Recording" : "Recording a \(tracker.open!.kind.rawValue)") + (now.inMeeting ? ", also during this meeting" : "")
        case .paused(let w): "Paused: \(w)"
        case .blocked(let w): "Not recording: \(w)"
        }
    }

    private var trouble: [String] {
        var t = warnings
        if now.on, !bridge.connected { t.append("the Chrome add-on is not connected") }
        if !shortcutsOK { t.append("a shortcut is already used by another app") }
        return t
    }

    private var drawn = ""
    private func draw() {
        let bad = !trouble.isEmpty && now.on || { if case .blocked = mode { true } else { false } }()
        let look = bad ? "warning" : Self.word(mode)
        if look != drawn, let b = status?.button {
            drawn = look
            b.image = look == "warning"
                ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
                : Pineapple.image(look)
            b.setAccessibilityLabel("Pineapple Bug Capture, \(look)")
        }
        status?.button?.toolTip = sentence()
        if test != nil {
            let s: [String: Any] = ["mode": Self.word(mode), "sentence": sentence(), "trouble": trouble, "open": tracker.open?.kind.rawValue ?? "", "saving": saving, "checking": checking, "t": wallNow(), "pid": getpid()]
            try? JSONSerialization.data(withJSONObject: s).write(to: home.status, options: .atomic)
        }
    }

    /// What waits in a project that is not the current one, for its line in the list of projects.
    private func news(_ s: Workspace) -> String {
        if s.night.running != nil { return " (studying)" }
        let n = s.night.counts().waiting
        return n > 0 ? " (\(n) new)" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func line(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func item(_ s: String, _ a: Selector, _ tag: Int = 0) { let i = NSMenuItem(title: s, action: a, keyEquivalent: ""); i.target = self; i.tag = tag; menu.addItem(i) }
        line(sentence())
        for t in trouble { line("⚠︎ " + t.prefix(1).uppercased() + t.dropFirst()) }
        let c = count()
        line("Today: \(c.total - c.later) marked live, \(c.later) found later")
        if !spaces[0].recheck.installed { line("The check for missed phrases is not installed") }
        menu.addItem(.separator())
        item(now.on ? "Stop for today" : "Start", #selector(startStop))
        if isPausedByMeeting { item("Record anyway", #selector(recordAnyway)) }
        if now.on { item(now.pausedByUser ? "Resume" : "Pause", #selector(pauseResume)) }
        menu.addItem(.separator())
        let which = NSMenuItem(title: "Project: \(hasProject ? space.project.name : "none yet")", action: nil, keyEquivalent: ""), choices = NSMenu(); choices.autoenablesItems = false
        for (i, s) in spaces.enumerated() where hasProject { let m = NSMenuItem(title: s.project.name + (i == active ? "" : news(s)), action: #selector(chooseProject), keyEquivalent: ""); m.target = self; m.tag = i; m.state = i == active ? .on : .off; choices.addItem(m) }
        if hasProject { choices.addItem(.separator()) }
        for (t, a) in (hasProject ? [("How \(space.project.name) works…", #selector(openCurrentProject))] : []) + [("Add a project…", #selector(addProject))] { let m = NSMenuItem(title: t, action: a, keyEquivalent: ""); m.target = self; m.isEnabled = canSetUp; choices.addItem(m) }
        which.submenu = choices; menu.addItem(which)
        menu.addItem(.separator())
        // Only the current project's report. What waits in the others stands beside their names in the list above.
        let night = space.night
        if night.hasReport {
            let c = night.counts(), busy = night.running
            if let busy { line("Report: " + busy.sentence) }
            let open = [c.waiting > 0 ? "\(c.waiting) new" : nil, c.unresolved > 0 ? "\(c.unresolved) unresolved" : nil].compactMap { $0 }
            item(open.isEmpty ? "Report…" : "Report (\(open.joined(separator: ", ")))…", #selector(openReport))
            if busy != nil { item("Stop the report work", #selector(stopNight)) } else if c.study > 0, night.installed { item("Study \(c.study) moment\(c.study == 1 ? "" : "s") now", #selector(startNight)) }
            menu.addItem(.separator())
        }
        item("Open saved moments", #selector(openMoments)); item("Settings…", #selector(openSettings))
        menu.addItem(.separator())
        item("Quit", #selector(quit))
    }

    @objc func openReport() { space.window.show() }
    @objc private func startNight() { space.night.start() }
    @objc private func stopNight() { space.night.stop() }
    @objc private func chooseProject(_ i: NSMenuItem) { use(spaces[i.tag].project.id) }
    @objc private func openCurrentProject() { openProject(space.project.id) }
    @objc private func addProject() { openProject(nil) }
    @objc private func openMoments() { NSWorkspace.shared.open(space.home.moments) }
    @objc func openSettings() { if test == nil { settingsWindow.show() } }
    @objc private func quit() { NSApp.terminate(nil) }

    private func testCommand(_ d: String) {
        switch d {
        case "start": start(until: Date().addingTimeInterval(86400))
        case "start like a person": start(until: Date().addingTimeInterval(86400)); sayWhatHappens(); Pictures.save(badge.picture, to: home.run.appendingPathComponent("badge.png"))
        case "settings": settingsWindow.picture(to: home.run)
        case "switch": badge.answered()
        case "sign": Pictures.save(badge.picture, to: home.run.appendingPathComponent("sign.png"))
        case let d where d.hasPrefix("use "): use(String(d.dropFirst(4)))
        case let d where d.hasPrefix("remove "): _ = change(String(d.dropFirst(7)), remove: true)
        case let d where d.hasPrefix("trigger "): var s = settings; s.triggerWord = String(d.dropFirst(8)); apply(s)
        case "reload projects": reloadProjects()
        case let d where d.hasPrefix("project"): let id = d.dropFirst(8); ProjectWindow.picture(self, id.isEmpty ? nil : String(id), to: home.run.appendingPathComponent("project.png"))
        case "menu":   // the menu's lines, those of the list of projects indented
            let m = NSMenu(); menuNeedsUpdate(m)
            try? m.items.flatMap { [$0.title] + ($0.submenu?.items.map { "  " + $0.title } ?? []) }.joined(separator: "\n").write(to: home.run.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        case "report": space.window.check(to: home.run)
        case let d where d.hasPrefix("ignore "): var s = settings; s.ignoredMicrophoneApps = [String(d.dropFirst(7))]; apply(s)
        case "do not ignore": var s = settings; s.ignoredMicrophoneApps = []; apply(s)
        case "stop": stop()
        case "note": shortcut(.note)
        case "bug": shortcut(.bug)
        case "request": shortcut(.request)
        case "idea": shortcut(.idea)
        case "draw", "erase", "pen off", "drag": badge.rehearse(d, to: home.run)
        case "pause": pauseResume()
        case "record anyway": recordAnyway()
        case "pause during meetings", "do not pause during meetings": var s = settings; s.pauseDuringMeetings = !d.hasPrefix("do not"); apply(s)
        case "sleep": now.asleep = true; evaluate()
        case "wake": now.asleep = false; evaluate()
        case "quit": RunLoop.main.perform { self.quit() }
        default: break
        }
    }
}
