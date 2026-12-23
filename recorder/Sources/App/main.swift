import AppKit
import Core

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
func after(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

let plan = after("--test").flatMap { try? JSONDecoder().decode(TestPlan.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) }
let home = plan.map { Home(root: URL(fileURLWithPath: $0.home)) } ?? .standard
home.prepare()
Log.file = home.log

let resources = after("--resources").map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
let settings: Settings, defaults: Data
do {
    defaults = try Data(contentsOf: resources.appendingPathComponent("settings.default.json"))
    settings = try Settings.load(defaults: defaults, personal: try? Data(contentsOf: home.settings))
} catch {
    if args.contains(where: ["--cleanup", "--pictures", "--speech-model"].contains) { print("The settings cannot be read."); exit(1) }
    let a = NSAlert(); a.messageText = "Pineapple Bug Capture cannot read its settings"; a.informativeText = "Correct or remove \(home.settings.path), then open the app again."; a.runModal()
    exit(0)
}

if args.contains("--cleanup") { home.projects(settings).forEach { $0.home.deleteExpired(keepHours: settings.keepUnmarkedHours) }; Script(home).run("projects.py", ["tidy"]); Log.queue.sync {}; exit(0) }
if let folder = after("--pictures") {
    Task {
        do {
            let folder = URL(fileURLWithPath: folder)
            try await MomentPictures.run(folder, at: (after("--at") ?? "").split(separator: ",").compactMap { Double($0) }, back: after("--back").flatMap(Double.init), home: home.owner(of: folder))
            exit(0)
        } catch { print("No pictures: \(error.localizedDescription)"); exit(1) }
    }
    dispatchMain()
}
if args.contains("--speech-model") {
    Task {
        do { try await LivePhrases.installModel(settings.language); print("Speech model ready."); exit(0) }
        catch { print("Speech model could not be installed: \(error.localizedDescription)"); exit(1) }
    }
    dispatchMain()
}

// One recorder at a time.
let lockFile = open(home.run.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
if flock(lockFile, LOCK_EX | LOCK_NB) != 0 { exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller(home: home, settings: settings, test: plan, resources: resources, defaults: defaults)
app.delegate = controller
// An update or a shutdown asks with SIGTERM: finish the open files first.
signal(SIGTERM, SIG_IGN)
let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
// Through the run loop: called from the main queue itself, terminate would block the queue its own answer comes on.
term.setEventHandler { RunLoop.main.perform { app.terminate(nil) } }
term.resume()
app.run()
