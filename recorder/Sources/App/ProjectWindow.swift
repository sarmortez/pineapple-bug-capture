import AppKit
import Core
import SwiftUI

/// Runs one of the tool's Python scripts. They know the projects; the app only shows them.
struct Script {
    let home: Home
    init(_ home: Home) { self.home = home }
    @discardableResult
    func run(_ name: String, _ a: [String], input: String? = nil) -> (ok: Bool, out: Data) {
        let p = Process(), o = Pipe(), i = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = [home.base.appendingPathComponent("report/\(name)").path] + a
        p.environment = ProcessInfo.processInfo.environment.merging(["SBC_HOME": home.root.path, "SBC_ROOT": home.base.path]) { $1 }
        p.standardOutput = o; p.standardError = o; p.standardInput = i
        guard (try? p.run()) != nil else { return (false, Data()) }
        if let input { try? i.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try? i.fileHandleForWriting.close()
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (p.terminationStatus == 0, d)
    }
    static func text(_ d: Data) -> String { (String(data: d, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Copy, paste and Command+W work only when the app has a menu, also one that is never seen.
enum Menus {
    static func install() {
        guard NSApp.mainMenu == nil else { return }
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let i = NSMenuItem(), m = NSMenu(title: title)
            for (n, a, k) in items { m.addItem(withTitle: n, action: a, keyEquivalent: k) }
            i.submenu = m; bar.addItem(i)
        }
        add("App", [("Close", #selector(NSWindow.performClose(_:)), "w")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        NSApp.mainMenu = bar
    }
}

/// How a project works, and the conversation with Claude in which it is set up and changed.
final class ProjectWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?, model: ProjectModel?
    private let controller: Controller
    var onClose: (() -> Void)?
    init(_ c: Controller) { controller = c }

    /// `id` nil: a new project. The project in the tool's own folder is called "first" here.
    func show(_ id: String?) {
        if window == nil {
            let m = ProjectModel(controller, id: id)
            let w = NSWindow(contentViewController: NSHostingController(rootView: ProjectView(model: m)))
            w.title = "Project"; w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 980, height: 720)); w.center(); w.isReleasedWhenClosed = false; w.delegate = self
            m.onName = { [weak w] n in w?.title = n.isEmpty ? "New project" : n }
            window = w; model = m
            Menus.install()
        }
        model?.watch(true)
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { model?.watch(false); onClose?() }

    /// Scripted checks only.
    static func picture(_ c: Controller, _ id: String?, to url: URL) {
        let m = ProjectModel(c, id: id); if id != nil { m.look(wait: true) }
        let v = NSHostingView(rootView: ProjectView(model: m).background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = v; v.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { Pictures.save(v, to: url); w.contentView = nil }
    }
}

final class ProjectModel: ObservableObject {
    struct Line: Decodable, Equatable { var who: String, text: String, at: Double }
    struct State: Decodable, Equatable {
        var chat: [Line] = [], busy = "", live = false, changes: [String] = [], problems: [String] = [], page = "", name = "", trial: Bool?, unanswered = false
    }
    static let hints = ["Copy a ready prompt that I paste into Claude Code", "Add items to a list or file in my code", "Create GitHub issues", "Only a tidy report, no further steps"]

    @Published var id: String?
    @Published var state = State()
    @Published var message = ""
    @Published var trouble: String?
    /// A script is running that this window started.
    @Published var waiting = false
    // The form for a new project
    @Published var name = ""
    @Published var address = ""
    @Published var source = ""
    @Published var about = ""
    @Published var ticked: Set<Int> = []
    var onName: ((String) -> Void)?
    private let controller: Controller, script: Script
    private var timer: Timer?, looking = false

    init(_ c: Controller, id: String?) { controller = c; script = Script(c.home); self.id = id; if let id { waiting = true; background { [script] in script.run("setup.py", ["edit", id]) } then: { [weak self] r in self?.done(r) } } }

    var current: Bool { controller.currentProject == (id == "first" ? "" : id) }
    func makeCurrent() { if let id { controller.use(id == "first" ? "" : id); objectWillChange.send() } }

    private func background(_ work: @escaping () -> (ok: Bool, out: Data), then: @escaping ((ok: Bool, out: Data)) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { then(r) } }
    }
    private func done(_ r: (ok: Bool, out: Data)) { waiting = false; trouble = r.ok ? nil : String(Script.text(r.out).suffix(400)); look() }

    func watch(_ on: Bool) {
        timer?.invalidate(); timer = nil
        guard on else { return }
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.look() }
    }
    func look(wait: Bool = false) {
        guard let id, !looking || wait else { return }
        let take = { [weak self] (r: (ok: Bool, out: Data)) in
            guard let self else { return }
            self.looking = false
            if r.ok, let s = try? JSONDecoder().decode(State.self, from: r.out), s != self.state { self.state = s; self.onName?(s.name) }
        }
        if wait { script.run("setup.py", ["edit", id]); take(script.run("setup.py", ["look", id])); return }
        looking = true
        background({ [script] in script.run("setup.py", ["look", id]) }, then: take)
    }

    func create() {
        let ask: [String: Any] = ["name": name, "address": address, "source": source, "about": about, "hints": ticked.sorted().map { Self.hints[$0] }]
        let f = script.home.base.appendingPathComponent("run/new-project.json")
        guard let d = try? JSONSerialization.data(withJSONObject: ask), (try? d.write(to: f)) != nil else { return }
        let r = script.run("setup.py", ["new", f.path]); try? FileManager.default.removeItem(at: f)
        guard r.ok else { trouble = Script.text(r.out); return }
        trouble = nil; id = Script.text(r.out); look(); say("")
    }
    /// Empty: answer what is already in the conversation.
    func say(_ t: String) {
        guard let id, !waiting else { return }
        waiting = true; message = ""
        if !t.isEmpty { state.chat.append(Line(who: "you", text: t, at: wallNow())) }
        background({ [script] in script.run("setup.py", ["say", id], input: t) }, then: { [weak self] in self?.done($0) })
    }
    func use() {
        guard let id, !waiting else { return }
        waiting = true
        background({ [script] in script.run("setup.py", ["use", id]) }) { [weak self] r in
            guard let self else { return }
            self.done(r)
            guard r.ok else { return }
            self.controller.reloadProjects()
            if ((try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any])?["trial"] as? Bool == true { self.tryOut() }
        }
    }
    func tryOut() {
        guard let id, !waiting else { return }
        waiting = true
        background({ [script] in script.run("setup.py", ["trial", id]) }, then: { [weak self] in self?.done($0) })
    }
    func stop() { if let id { background({ [script] in script.run("setup.py", ["stop", id]) }, then: { _ in }) } }
    /// Forgets the draft. The project itself, if it is in use, stays as it is.
    func drop() {
        guard let id else { return }
        let live = state.live
        script.run("setup.py", [live ? "undo" : "drop", id])
        if live { look() } else { self.id = nil; state = State(); onName?("") }
    }
    func reveal() { if let id { NSWorkspace.shared.open(script.home.base.appendingPathComponent("setup/\(id)/draft")) } }
    func chooseFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.message = "Choose the folder that holds the code of this app."; p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { source = u.path }
    }
}

struct ProjectView: View {
    @ObservedObject var model: ProjectModel

    var body: some View {
        Group { if model.id == nil { form } else { HSplitView { page.frame(minWidth: 340, idealWidth: 470); talk.frame(minWidth: 380, idealWidth: 510) } } }
            .frame(minWidth: 760, minHeight: 480)
            .environment(\.openURL, OpenURLAction { _ in .discarded })
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $model.name, prompt: Text("My shop"))
                TextField("Web address", text: $model.address, prompt: Text("https://shop.example.com"))
                LabeledContent("Code folder") { HStack {
                    Text(model.source.isEmpty ? "None" : (model.source as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Choose…") { model.chooseFolder() }
                    if !model.source.isEmpty { Button("Clear") { model.source = "" } }
                } }
            } header: { Text("New project") } footer: { small("Only tabs with this address are recorded. With the code folder Claude can look for causes and see bugs again; it only reads the folder. The finished set-up is saved there too, in .pineapple-bug-capture, not committed. Without it the report only sorts and tidies what you said.") }
            Section {
                TextField("", text: $model.about, prompt: Text("For example: small bugs go to TODO.md, for bigger things I want a prompt. Ideas are only for me."), axis: .vertical).lineLimit(5...10).labelsHidden()
                ForEach(ProjectModel.hints.indices, id: \.self) { i in
                    Toggle(ProjectModel.hints[i], isOn: Binding(get: { model.ticked.contains(i) }, set: { if $0 { model.ticked.insert(i) } else { model.ticked.remove(i) } }))
                }
            } header: { Text("What do you want to do with the results?") } footer: { small("Write a few words, tick what fits, or both. Claude looks at the code, asks what it cannot see there, and writes the set-up. Nothing is used before you say so. It uses your Claude plan.") }
            Section {
                HStack {
                    if let t = model.trouble { Label(t, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Spacer()
                    Button("Continue with Claude") { model.create() }.buttonStyle(.borderedProminent)
                        .disabled(model.name.trimmingCharacters(in: .whitespaces).isEmpty || model.address.trimmingCharacters(in: .whitespaces).isEmpty || (model.about.isEmpty && model.ticked.isEmpty))
                }
            }
        }.formStyle(.grouped)
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.state.live {
                    HStack {
                        if model.current { Label("This is the current project", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        else { Button("Make this the current project") { model.makeCurrent() } }
                    }.font(.callout)
                }
                if model.state.page.isEmpty { Text(model.state.live ? "This project has no page yet. Ask Claude to write one." : "How the project works is written here as soon as Claude has set it up.").foregroundStyle(.secondary) }
                else { PageText(model.state.page) }
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Color(nsColor: .textBackgroundColor))
    }

    private var talk: some View {
        VStack(spacing: 0) {
            ScrollViewReader { r in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.state.chat.isEmpty && !model.waiting { small("Ask Claude to change how this project works. For example: “Start each title with the page's name”, “Add a button that puts an item in TODO.md”, or “Treat wrong totals as serious”.") }
                        ForEach(Array(model.state.chat.enumerated()), id: \.offset) { _, c in bubble(c) }
                        if busy { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.state.busy.isEmpty ? "One moment…" : model.state.busy + " This can take a few minutes; you can close the window.").foregroundStyle(.secondary); Spacer(); if !model.state.busy.isEmpty { Button("Stop") { model.stop() } } } }
                        else if model.state.unanswered { HStack { Text("No answer came.").foregroundStyle(.secondary); Button("Try again") { model.say("") } } }
                        if let t = model.trouble { Label(t, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled) }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.state.chat.count) { r.scrollTo("end") }.onChange(of: busy) { r.scrollTo("end") }.onAppear { r.scrollTo("end") }
            }
            if !busy { decide }
            Divider()
            HStack(alignment: .bottom) {
                TextField("Write to Claude", text: $model.message, axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder).onSubmit(send)
                Button("Send", action: send).disabled(busy || model.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(12)
        }
    }
    private var busy: Bool { model.waiting || !model.state.busy.isEmpty }
    private func send() { let t = model.message.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty, !busy { model.say(t) } }

    /// What waits for the person: a set-up that is not in use yet, or one that was not tried out.
    @ViewBuilder private var decide: some View {
        let s = model.state, written = s.live ? !s.changes.isEmpty : !s.page.isEmpty || s.problems.isEmpty
        if written, !s.changes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(s.live ? "Changes that are not in use yet" : "This set-up is not in use yet").font(.headline)
                ScrollView { VStack(alignment: .leading, spacing: 3) { ForEach(s.changes, id: \.self) { Text("•  " + $0).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) } } }.frame(maxHeight: 150).fixedSize(horizontal: false, vertical: true)
                if !s.problems.isEmpty { small("Not ready yet. Ask Claude to correct this: " + s.problems.joined(separator: "; ")) }
                HStack {
                    Button("Use this set-up") { model.use() }.buttonStyle(.borderedProminent).disabled(!s.problems.isEmpty)
                    Button(s.live ? "Forget the changes" : "Give up this project") { model.drop() }
                    Spacer()
                    Button("Show the files") { model.reveal() }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.6))
        } else if s.live, s.trial != true {
            HStack { Text(s.trial == false ? "The try-out found a problem, so notes are kept and not studied." : "Not tried out yet, so notes are kept and not studied.").fixedSize(horizontal: false, vertical: true); Spacer(); Button("Try it out") { model.tryOut() } }
                .padding(14).background(.quaternary.opacity(0.6))
        }
    }

    private func bubble(_ c: ProjectModel.Line) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(c.who == "you" ? "You" : c.who == "claude" ? "Claude" : "Pineapple Bug Capture").font(.caption).foregroundStyle(.secondary)
            PageText(c.text)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(c.who == "you" ? Color.accentColor.opacity(0.13) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    }
    private func small(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
}

/// Headings, paragraphs, lists and code. Links are shown and do nothing.
struct PageText: View {
    let blocks: [Block]
    enum Block: Equatable { case head(Int, String), text(String), item(String, String), code(String) }
    init(_ s: String) { blocks = Self.read(s) }

    static func read(_ s: String) -> [Block] {
        var out: [Block] = [], code: [String]?, open = false
        for raw in s.components(separatedBy: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") { if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { code = [] }; open = false; continue }
            if code != nil { code!.append(raw); continue }
            if l.isEmpty { open = false; continue }
            let hashes = l.prefix { $0 == "#" }.count
            if hashes > 0, l.dropFirst(hashes).first == " " { out.append(.head(hashes, String(l.dropFirst(hashes + 1)))); open = false; continue }
            if l.hasPrefix("- ") || l.hasPrefix("* ") { out.append(.item("•", String(l.dropFirst(2)))); open = true; continue }
            if let m = l.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) { out.append(.item(String(l[m]).trimmingCharacters(in: .whitespaces), String(l[m.upperBound...]))); open = true; continue }
            if open, let last = out.last {   // a line that goes on
                switch last { case .text(let t): out[out.count - 1] = .text(t + "\n" + l); case .item(let n, let t): out[out.count - 1] = .item(n, t + " " + l); default: out.append(.text(l)) }
            } else { out.append(.text(l)); open = true }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        return out
    }
    private func inline(_ s: String) -> Text { Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .head(let n, let s): inline(s).font(n == 1 ? .title2.bold() : .headline).padding(.top, n == 1 ? 0 : 8)
                case .text(let s): inline(s)
                case .item(let n, let s): HStack(alignment: .firstTextBaseline, spacing: 8) { Text(n).foregroundStyle(.secondary); inline(s) }
                case .code(let s): Text(s).font(.system(.callout, design: .monospaced)).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
