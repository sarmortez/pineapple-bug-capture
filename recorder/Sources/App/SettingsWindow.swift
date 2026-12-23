import AppKit
import AVFoundation
import Core
import SwiftUI

/// The settings window: what recording depends on right now, then the choices. Changes apply at once.
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let controller: Controller
    private var window: NSWindow?, model: SettingsModel?, timer: Timer?

    init(controller: Controller) { self.controller = controller }

    func show() {
        if window == nil {
            let m = SettingsModel(controller)
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: m)))
            w.title = "Pineapple Bug Capture"; w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 560, height: 680)); w.center(); w.isReleasedWhenClosed = false; w.delegate = self
            window = w; model = m
            Menus.install()
        }
        model?.refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.model?.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) { timer?.invalidate(); timer = nil; model?.capturing = nil }

    /// Scripted checks only: draws the window to files without showing it.
    func picture(to folder: URL) {
        for (name, advanced, look) in [("settings", false, NSAppearance.Name.aqua), ("settings-advanced", true, .darkAqua)] {
            let m = SettingsModel(controller); m.advanced = advanced
            let v = NSHostingView(rootView: SettingsView(model: m).background(Color(nsColor: .windowBackgroundColor)))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: advanced ? 1600 : 1080), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: look); w.contentView = v; v.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { Pictures.save(v, to: folder.appendingPathComponent(name + ".png")); w.contentView = nil }
        }
    }
}

enum Pictures {
    static func save(_ v: NSView, to url: URL) {
        v.layoutSubtreeIfNeeded()
        guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: url)
    }
}

final class SettingsModel: ObservableObject {
    private let controller: Controller
    @Published var s: Core.Settings { didSet { if s != oldValue { controller.apply(s) } } }
    @Published var lines: [Controller.Line] = []
    @Published var sentence = ""
    @Published var on = false
    @Published var paused = false
    @Published var meeting = false
    @Published var advanced = false
    @Published var microphones: [String] = []
    /// Which shortcut is waiting for keys. While one is, the old shortcuts are off, so pressing them does not mark a moment.
    @Published var capturing: Kind? { didSet { if (capturing == nil) != (oldValue == nil) { controller.listenForShortcuts(capturing == nil); listen(capturing != nil) } } }
    @Published var shortcutHint: String?
    private var monitor: Any?

    @Published var projects: [Project] = []
    @Published var removed: [Project] = []
    @Published var unfinished: [String] = []
    @Published var projectTrouble: String?
    @Published var ownWord = ""
    @Published var wordTrouble: String?
    /// Asked twice: which project is about to be removed.
    @Published var removing: Project?
    var canSetUp: Bool { controller.canSetUp }
    static let suggested = ["Pineapple", "Snapshot", "Penguin", "Notebook", "Bookmark"]
    var words: [String] { Self.suggested + (Self.suggested.contains(s.triggerWord) ? [] : [s.triggerWord]) }

    init(_ c: Controller) { controller = c; s = c.settings; refresh() }

    func useOwnWord() {
        let w = ownWord.split(separator: " ").joined(separator: " ")
        wordTrouble = PhraseMatcher.problem(with: w)
        if wordTrouble == nil { s.triggerWord = w.prefix(1).uppercased() + w.dropFirst(); ownWord = "" }
    }
    func use(_ p: Project) { controller.use(p.id); refresh() }
    func open(_ id: String?) { controller.openProject(id) }
    func change(_ p: Project, remove: Bool) { projectTrouble = controller.change(p.id, remove: remove); refresh() }
    func isCurrent(_ p: Project) -> Bool { controller.currentProject == p.id }

    func refresh() {
        if projects != controller.spaces.map(\.project) { projects = controller.spaces.map(\.project) }
        if removed != controller.removed { removed = controller.removed }
        let half = controller.unfinished.map(\.id); if half != unfinished { unfinished = half }
        if s != controller.settings { s = controller.settings }   // changed from the menu
        lines = controller.lines(); sentence = controller.sentence(); on = controller.isOn; paused = controller.isPausedByPerson; meeting = controller.isPausedByMeeting
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices.map(\.localizedName)
        let all = Array(Set(found + (s.microphone.isEmpty ? [] : [s.microphone]))).sorted()
        if all != microphones { microphones = all }
    }

    func startStop() { controller.startStop(); refresh() }
    func recordAnyway() { controller.recordAnyway(); refresh() }
    func pauseResume() { controller.pauseResume(); refresh() }

    private func listen(_ on: Bool) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard on else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.take(e); return nil }
    }

    private func take(_ e: NSEvent) {
        guard let kind = capturing else { return }
        if e.keyCode == 53 { shortcutHint = nil; capturing = nil; return }   // Escape
        let f = e.modifierFlags
        let parts = [f.contains(.control) ? "control" : nil, f.contains(.option) ? "option" : nil, f.contains(.shift) ? "shift" : nil, f.contains(.command) ? "command" : nil].compactMap { $0 }
        guard let key = HotKeys.codes.first(where: { $0.value == Int(e.keyCode) })?.key, let new = Shortcut((parts + [String(key)]).joined(separator: "+")) else {
            shortcutHint = "Use Control, Option or Command with a letter or a number."; return
        }
        guard !Kind.allCases.contains(where: { $0 != kind && Shortcut(s[keyPath: Self.path($0)]) == new }) else { shortcutHint = "That is already another shortcut."; return }
        let text = (parts + [String(key)]).joined(separator: "+")
        s[keyPath: Self.path(kind)] = text
        shortcutHint = nil; capturing = nil
    }

    static func path(_ k: Kind) -> WritableKeyPath<Core.Settings, String> { switch k { case .note: \.noteShortcut; case .bug: \.bugShortcut; case .request: \.requestShortcut; case .idea: \.ideaShortcut } }

    static func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
    }
    var addable: [(id: String, name: String)] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { a in a.bundleIdentifier.map { ($0, a.localizedName ?? $0) } }
            .filter { a in !s.ignoredMicrophoneApps.contains(a.0) }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(model.sentence).font(.headline)
                    Spacer()
                    if model.meeting { Button("Record anyway") { model.recordAnyway() }.fixedSize() }
                    if model.on { Button(model.paused ? "Resume" : "Pause") { model.pauseResume() } }
                    Button(model.on ? "Stop for today" : "Start") { model.startStop() }
                }
                ForEach(model.lines, id: \.name) { l in
                    LabeledContent(l.name) {
                        HStack(spacing: 6) {
                            if let f = l.fix { Button(f.title) { NSWorkspace.shared.open(f.url) } }
                            Text(l.text).multilineTextAlignment(.trailing)
                            Image(systemName: l.good == true ? "checkmark.circle.fill" : l.good == false ? "exclamationmark.triangle.fill" : "minus.circle")
                                .foregroundStyle(l.good == true ? .green : l.good == false ? .orange : .secondary)
                        }
                    }
                }
            } footer: {
                note("It records the current project in Google Chrome, in the Chrome profile that has the add-on. Any Chrome window counts.")
            }

            Section {
                ForEach(model.projects.filter { !$0.addresses.isEmpty }, id: \.id) { p in
                    HStack {
                        Button { model.use(p) } label: { Image(systemName: model.isCurrent(p) ? "largecircle.fill.circle" : "circle").foregroundStyle(model.isCurrent(p) ? Color.accentColor : .secondary) }
                            .buttonStyle(.plain).accessibilityLabel("Make \(p.name) the current project")
                        VStack(alignment: .leading, spacing: 1) { Text(p.name); Text(p.addresses.map { $0.replacingOccurrences(of: "https://", with: "") }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("How it works…") { model.open(p.id) }.disabled(!model.canSetUp)
                        if model.projects.count > 1 { Button("Remove") { model.removing = p } }
                    }
                }
                ForEach(model.unfinished, id: \.self) { id in LabeledContent("\(id), being set up") { Button("Continue…") { model.open(id) } } }
                ForEach(model.removed, id: \.id) { p in
                    LabeledContent("\(p.name), deleted for good on \(Date(timeIntervalSince1970: (p.removed ?? 0) + 30 * 86400).formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_US"))))") { Button("Bring back") { model.change(p, remove: false) } }.foregroundStyle(.secondary)
                }
                Button("Add a project…") { model.open(nil) }.disabled(!model.canSetUp)
            } header: { Text("Current project") } footer: {
                note(model.projectTrouble ?? (model.canSetUp ? "Only the current project is recorded. Each has its own recordings, report and rules. “How it works” shows its page, where you can ask Claude to change it." : "Adding or changing a project here needs Claude Code on this Mac. Without it, run install.sh with --project."))
            }
            .confirmationDialog("Remove \(model.removing?.name ?? "")?", isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } }), presenting: model.removing) { p in
                Button("Remove", role: .destructive) { model.change(p, remove: true) }
            } message: { _ in Text("Its recordings, report and set-up are kept for 30 days, and you can bring it back here until then. Your code and the web app are not touched.") }

            Section {
                Picker("Trigger word", selection: $model.s.triggerWord) { ForEach(model.words, id: \.self) { Text($0).tag($0) } }
                LabeledContent("Your own word") { HStack {
                    TextField("", text: $model.ownWord, prompt: Text("One or two words")).labelsHidden().frame(width: 170).onSubmit { model.useOwnWord() }
                    Button("Use") { model.useOwnWord() }.disabled(model.ownWord.isEmpty)
                } }
            } header: { Text("What you say") } footer: {
                note(model.wordTrouble ?? "Say “\(model.s.triggerWord) note”, explain what you noticed, and say “\(model.s.triggerWord) done”. Take a word that you hardly use. The Mac was tried with the words in the list; try your own once before you rely on it.")
            }

            Section {
                Toggle("Study the moments after Stop", isOn: $model.s.reportAfterStop)
            } header: { Text("Report") } footer: {
                note("When you press Stop and the Mac is on mains power, Claude studies each marked moment and writes the report. It uses your Claude plan. Off: start it from the menu when you want it.")
            }

            Section("Sound") {
                Picker("Microphone", selection: $model.s.microphone) {
                    Text("Automatic (built-in)").tag("")
                    ForEach(model.microphones, id: \.self) { Text($0).tag($0) }
                }
            }

            Section {
                shortcut(Kind.note.name, .note, model.s.noteShortcut)
            } header: { Text("Shortcuts") } footer: {
                note(model.shortcutHint ?? "Press it again to finish, or say “\(model.s.triggerWord) done” or “\(model.s.triggerWord) stop”.")
            }

            Section {
                Toggle("Pause during meetings", isOn: $model.s.pauseDuringMeetings)
            } header: { Text("Meetings") } footer: {
                note(model.s.pauseDuringMeetings
                    ? "Pauses while another app uses the microphone, or a Zoom, Teams, Webex or FaceTime call is open. To record one meeting, for example a demo, choose “Record anyway” in the menu. The next meeting pauses again."
                    : "It records in every meeting while the tab is in front. Other people's voices can be recorded: tell them.")
            }

            if model.s.pauseDuringMeetings { Section {
                ForEach(model.s.ignoredMicrophoneApps, id: \.self) { id in
                    LabeledContent(SettingsModel.appName(id)) { Button("Remove") { model.s.ignoredMicrophoneApps.removeAll { $0 == id } } }
                }
                Menu("Add an app") {
                    ForEach(model.addable, id: \.id) { a in Button(a.name) { model.s.ignoredMicrophoneApps.append(a.id) } }
                }.fixedSize()
            } header: { Text("Never pause for these apps") } footer: {
                note("If you add a call app, your calls can be recorded: tell the other people.")
            } }

            Section {
                DisclosureGroup("Advanced", isExpanded: $model.advanced) {
                    ForEach([Kind.bug, .request, .idea], id: \.self) { k in shortcut("Shortcut for a \(k.rawValue)", k, model.s[keyPath: SettingsModel.path(k)]) }
                    number("Clip starts before the phrase", $model.s.secondsBeforePhrase, 0...120, 5, "s")
                    number("Longest note", Binding(get: { model.s.maxMomentSeconds / 60 }, set: { model.s.maxMomentSeconds = $0 * 60 }), 5...60, 5, "min")
                    number("A note ends after silence of (0 = never)", $model.s.silenceSeconds, 0...300, 15, "s")
                    number("Go on after you leave the tab", $model.s.tailSeconds, 0...600, 10, "s")
                    number("Keep unmarked recordings", $model.s.keepUnmarkedHours, 1...72, 1, "h")
                    number("Stop by itself at", Binding(get: { Double(model.s.stopHour) }, set: { model.s.stopHour = Int($0) }), 0...23, 1, ":00")
                    number("Stop when free disk space is under", $model.s.minFreeGB, 1...100, 1, "GB")
                    number("Pictures per second", Binding(get: { Double(model.s.picturesPerSecond) }, set: { model.s.picturesPerSecond = Int($0) }), 1...15, 1, "")
                    number("Pictures per second after a page loads", Binding(get: { Double(model.s.picturesPerSecondAfterLoad) }, set: { model.s.picturesPerSecondAfterLoad = Int($0) }), 1...30, 1, "")
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 420)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    private func shortcut(_ name: String, _ kind: Kind, _ text: String) -> some View {
        LabeledContent(name) {
            Button(model.capturing == kind ? "Press the keys…" : Shortcut(text)?.signs ?? text) {
                model.shortcutHint = nil
                model.capturing = model.capturing == kind ? nil : kind
            }
        }
    }

    private func number(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, _ unit: String) -> some View {
        Stepper(value: v, in: range, step: step) {
            HStack {
                Text(name); Spacer()
                Text("\(Int(v.wrappedValue))" + (unit.hasPrefix(":") ? unit : unit.isEmpty ? "" : " " + unit)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
