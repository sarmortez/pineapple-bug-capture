import AppKit
import UniformTypeIdentifiers
import WebKit

/// The night's work and its report. The work itself is report/night.py, run by launchd so that it outlives an update of this app.
final class Night {
    let home: Home
    var scripts: URL { home.base.appendingPathComponent("report") }
    init(home: Home) { self.home = home }
    static let job = "gui/\(getuid())/io.github.sarmortez.pineapplebugcapture.night"

    struct Status: Decodable { var state: String, sentence: String, pid: Int32 }
    struct Counts: Decodable { var study = 0, waiting = 0, unresolved = 0, new = 0 }

    var installed: Bool { FileManager.default.fileExists(atPath: scripts.appendingPathComponent("night.py").path) }
    var status: Status? { (try? Data(contentsOf: home.run.appendingPathComponent("night.json"))).flatMap { try? JSONDecoder().decode(Status.self, from: $0) } }
    var running: Status? { status.flatMap { $0.state == "running" && kill($0.pid, 0) == 0 ? $0 : nil } }

    /// The report itself also works on a Mac that only collects moments for a colleague.
    var hasReport: Bool { FileManager.default.fileExists(atPath: scripts.appendingPathComponent("moments.py").path) }

    @discardableResult
    func helper(_ a: [String]) -> (ok: Bool, out: Data) {
        Script(home).run("moments.py", a)
    }
    func counts() -> Counts { hasReport ? (try? JSONDecoder().decode(Counts.self, from: helper(["counts"]).out)) ?? Counts() : Counts() }

    /// The whole night, or only what the owner has just sent back. A run that is going takes both along.
    func start(everything: Bool = true) {
        guard installed, home.isReal else { return }
        if everything { FileManager.default.createFile(atPath: home.run.appendingPathComponent("night.all").path, contents: nil) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = ["kickstart", Self.job]
        try? p.run()
        Log.write("night started")
    }
    func stop() { FileManager.default.createFile(atPath: home.run.appendingPathComponent("night.stop").path, contents: nil) }
}

final class ReportWindow: NSObject, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private let night: Night, home: Home, name: String
    private var window: NSWindow?, web: WKWebView?, timer: Timer?, shown: Date?, state: String?, say = ""
    private var page: URL { home.moments.appendingPathComponent("report.html") }

    private let openProject: () -> Void
    init(night: Night, home: Home, name: String, openProject: @escaping () -> Void) { self.night = night; self.home = home; self.name = name; self.openProject = openProject }

    func show() {
        if window == nil {
            let v = view()
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "\(name): spoken bugs"; w.contentView = v; w.center(); w.isReleasedWhenClosed = false; w.delegate = self
            window = w; web = v
        }
        night.helper(["page"]); load(); night.helper(["seen"])
        timer?.invalidate()
        // The page is rewritten while the night runs. It is not reloaded while the person types an answer.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, self.changed != self.shown else { return }
            self.web?.evaluateJavaScript("[...document.querySelectorAll('.more')].some(x=>!x.hidden)") { r, _ in if r as? Bool != true { self.load(); self.night.helper(["seen"]) } }
        }
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
    private func view() -> WKWebView {
        let c = WKWebViewConfiguration(); c.userContentController.add(self, name: "report"); c.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 980, height: 780), configuration: c); v.navigationDelegate = self
        return v
    }

    /// Scripted checks only: opens the report without showing it, presses Keep on the first item that has it, and saves a picture.
    func check(to folder: URL) {
        // In a window beyond the edge of the screen: WebKit does not always draw a page that has none.
        let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 980, height: 780), styleMask: .borderless, backing: .buffered, defer: false)
        web = view(); w.contentView = web; w.isReleasedWhenClosed = false; w.orderBack(nil); window = w
        night.helper(["page"]); load()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            web?.evaluateJavaScript("document.querySelector('button.main[data-act=ok]').click()")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                web?.takeSnapshot(with: nil) { i, e in
                    if let e { Log.write("no picture of the report: \(e)") }
                    try? i?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("report.png"))
                }
            }
        }
    }
    private var changed: Date? { (try? FileManager.default.attributesOfItem(atPath: page.path))?[.modificationDate] as? Date }
    /// Loads the page again with the same tab, place, choices and half-written notes.
    private func load() {
        shown = changed
        web?.evaluateJavaScript("window.state?state():null") { [self] r, _ in
            if let r = r as? String { state = r }
            web?.loadFileURL(page, allowingReadAccessTo: home.moments)
        }
    }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { if let s = state { state = nil; v.evaluateJavaScript("restore(\(s))") }; tell() }
    /// A short sign in the window, for what happened outside the page.
    private func tell() {
        guard !say.isEmpty, let j = try? JSONEncoder().encode(say), let s = String(data: j, encoding: .utf8) else { return }
        say = ""; web?.evaluateJavaScript("toast(\(s))")
    }
    private func run(_ a: [String]) { say = String(data: night.helper(a).out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""; load() }

    private func export(_ ids: [String]) {
        guard let window else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(name) spoken bugs, \(NSFullUserName()), \(f.string(from: Date())).\(Self.ending)"
        p.message = "The file holds the clips with your voice, the pictures and everything on the screen in them, also customer data. Send it only to a colleague."
        p.prompt = "Export"; p.isExtensionHidden = false
        p.beginSheetModal(for: window) { [self] r in if r == .OK, let u = p.url { run(["export", u.path] + ids) } }
    }
    private func importFile() {
        guard let window else { return }
        let p = NSOpenPanel()
        p.message = "Choose a file that a colleague made with Export."; p.prompt = "Import"; p.allowsMultipleSelection = true
        if let t = UTType(filenameExtension: Self.ending) { p.allowedContentTypes = [t] }
        p.beginSheetModal(for: window) { [self] r in
            guard r == .OK else { return }
            say = p.urls.map { String(data: night.helper(["import", $0.path]).out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }.joined(separator: ". "); load()
        }
    }
    static let ending = "pineapplebugs"
    func windowWillClose(_ n: Notification) { timer?.invalidate(); timer = nil }

    /// The window shows the report and nothing else.
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        a.request.url?.standardizedFileURL.path == page.standardizedFileURL.path ? .allow : .cancel
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let ids = d["ids"] as? [String], let act = d["act"] as? String,
              ids.allSatisfy({ $0.range(of: #"^\d{4}-\d\d-\d\d_\d{6}_(note|bug|request|idea)(-\d+)?$"#, options: .regularExpression) != nil }) else { return }
        let text = d["text"] as? String ?? ""
        if act == "import" { importFile(); return }
        if act == "project" { openProject(); return }
        guard let id = ids.first else { return }
        switch act {
        case "copy":
            let r = night.helper(["copy"] + ids)
            if r.ok, let s = String(data: r.out, encoding: .utf8) { if home.isReal { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) } }
            load()
        case "export": export(ids)
        case "own":   // a button of the project's own; its script may take a while
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let r = night.helper(["run", id, text]), d = (try? JSONSerialization.jsonObject(with: r.out)) as? [String: String]
                DispatchQueue.main.async { [self] in
                    if let s = d?["copy"] { if home.isReal { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }; say = "Copied" }
                    else { say = d?["say"] ?? Script.text(r.out).replacingOccurrences(of: "Refused: ", with: "") }
                    load()
                }
            }
        case "review": night.start(everything: false)
        case "play": NSWorkspace.shared.open(home.moments.appendingPathComponent(id).appendingPathComponent("part-1.mov"))
        case "ok", "later", "resolve", "change", "withdraw", "remove", "restore", "again", "group":
            night.helper(["act", id, act, text]); load()
            if act == "again" { night.start(everything: false) }
        default: break
        }
    }
}
