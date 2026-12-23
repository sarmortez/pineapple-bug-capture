import AVFoundation
import Core
import Foundation

/// Everything recorded and personal lives under one folder, outside the code and any synced folder.
struct Home {
    /// Where one project keeps its recordings, moments and report.
    let root: URL
    /// Where the app itself keeps what all projects share. A project from settings.json lives there too.
    let base: URL
    init(root: URL, base: URL? = nil) { self.root = root; self.base = base ?? root }
    var pieces: URL { root.appendingPathComponent("recordings") }
    var moments: URL { root.appendingPathComponent("moments") }
    var run: URL { root.appendingPathComponent("run") }
    var settings: URL { base.appendingPathComponent("settings.json") }
    var state: URL { base.appendingPathComponent("run/state.json") }
    var status: URL { base.appendingPathComponent("run/status.json") }
    var log: URL { base.appendingPathComponent("run/app.log") }
    var socket: URL { base.appendingPathComponent("run/app.sock") }
    var extensionCopy: URL { base.appendingPathComponent("extension") }
    var python: URL { base.appendingPathComponent("venv/bin/python") }

    static let standard = Home(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pineapple-bug-capture"))

    var isReal: Bool { base.path == Self.standard.base.path }   // not a scripted check

    /// Every project, also removed ones that are still kept. The first lives in the tool's own folder.
    func projects(_ s: Settings) -> [(project: Project, home: Home)] {
        let all = base.appendingPathComponent("projects")
        let own = (try? Data(contentsOf: base.appendingPathComponent("project.json"))).flatMap { Project.load($0, first: true) } ?? Project(id: "", name: s.projectName, addresses: s.addresses)
        let more: [(project: Project, home: Home)] = ((try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? []).sorted().compactMap { n in
            let u = all.appendingPathComponent(n)
            guard let d = try? Data(contentsOf: u.appendingPathComponent("project.json")), let p = Project.load(d), p.id == n else { return nil }
            return (p, Home(root: u, base: base))
        }
        // Without an address the first one is only a placeholder until there is a real project.
        return (own.addresses.isEmpty && more.contains { $0.project.removed == nil } ? [] : [(own, Home(root: base))]) + more
    }
    /// The home that a moment's folder belongs to.
    func owner(of moment: URL) -> Home {
        let u = moment.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
        return u.path == root.standardizedFileURL.path ? self : u.deletingLastPathComponent().lastPathComponent == "projects" ? Home(root: u, base: base) : self
    }

    func prepare() {
        let fm = FileManager.default
        for d in [root, pieces, moments, run] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
        }
        var r = root, v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? r.setResourceValues(v)
    }

    func deleteExpired(keepHours: Double) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: pieces.path)) ?? []
        let old = Retention.expired(names, now: wallNow(), keepHours: keepHours)
        for n in old { try? fm.removeItem(at: pieces.appendingPathComponent(n)) }
        if !old.isEmpty { Log.write("deleted \(old.count) expired recording files") }
    }

    var freeGB: Double {
        let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return Double(v?.volumeAvailableCapacityForImportantUsage ?? Int64(v?.volumeAvailableCapacity ?? .max)) / 1e9
    }
}

/// Technical events only: never spoken words, addresses or page content.
enum Log {
    nonisolated(unsafe) static var file: URL?
    static let queue = DispatchQueue(label: "log", qos: .utility)
    static func write(_ s: String) {
        let t = wallNow()
        queue.async {
            guard let file else { return }
            let line = Data(String(format: "%.3f %@\n", t, s).utf8)
            if let h = try? FileHandle(forWritingTo: file) {
                let size = (try? h.seekToEnd()) ?? 0
                if size > 5_000_000 { try? h.truncate(atOffset: 0) }
                try? h.write(contentsOf: line); try? h.close()
            } else { try? line.write(to: file) }
        }
    }
}

func wallNow() -> Double { Date().timeIntervalSince1970 }
func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
func wall(_ host: CMTime) -> Double { wallNow() - (hostNow() - host).seconds }

let soundFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

/// Only used by the scripted checks: `SpokenBugCapture --test <file.json>`.
struct TestPlan: Codable {
    var home: String
    var sound: String?
    /// Count the project's window as "in front" without taking the person's keyboard focus.
    var assumeFront: Bool?
    var settings: String?
    /// Phrases the live check must ignore, to exercise the end-of-day check.
    var deafTo: [String]?
    var ignoreOtherMicrophones: Bool?
    var noSound: Bool?
    var noBadge: Bool?
}
