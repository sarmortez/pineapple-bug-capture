import Core
import Foundation

/// `address`: only of a tab that belongs to a project; the add-on tells nothing about others.
struct BrowserWindow { var tab: Int, bounds: CGRect; var address: String }
struct BrowserState { var current: Int?, focused = false, windows: [Int: BrowserWindow] = [:] }

/// The local socket the add-on's helper connects to. One connection per Chrome profile.
final class Bridge {
    var onChange: (() -> Void)?                              // main
    var onLoad: ((_ connection: Int, _ window: Int) -> Void)? // main
    var onNote: ((Data) -> Void)?                            // any thread
    var onTest: ((String) -> Void)?
    var onHello: (() -> Void)?
    private(set) var states: [Int: BrowserState] = [:]       // main
    private var fds: [Int: Int32] = [:]                      // main
    private var recording = false                            // main
    private var installedBuild: String?
    private let lock = NSLock(); private var allowed: [String]   // the addresses of the project in use
    private var listener: Int32 = -1

    init(allowed: [String], installedBuild: String?) { self.allowed = allowed; self.installedBuild = installedBuild }

    var connected: Bool { !fds.isEmpty }
    private func ours(_ url: String) -> Bool { lock.lock(); defer { lock.unlock() }; return Clean.isAllowed(url, allowed) }
    /// Another project is in use from here on. Told that a recording begins, the add-on names the pages that are open.
    func use(_ addresses: [String]) {
        lock.lock(); allowed = addresses; lock.unlock()
        if recording { setRecording(false); setRecording(true) }
    }
    /// The add-on's installed copy has changed: a connected one takes it up by itself.
    func installed(_ build: String?) {
        guard let build, build != installedBuild else { return }
        installedBuild = build
        for fd in fds.values { send(["type": "reload"], to: fd) }
    }

    func listen(at url: URL) throws {
        unlink(url.path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        guard url.path.utf8.count < 104 else { throw Problem("the socket path is too long") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: Array(url.path.utf8)) }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, Foundation.listen(listener, 8) == 0 else { throw Problem("the add-on connection cannot be opened") }
        chmod(url.path, 0o600)
        Thread.detachNewThread { [self] in
            var next = 0
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 { return }
                next += 1
                let id = next
                DispatchQueue.main.async { self.fds[id] = fd; self.states[id] = BrowserState(); self.send(["type": "recording", "on": self.recording], to: fd); self.onChange?() }
                Thread.detachNewThread { self.read(fd, id) }
            }
        }
    }

    func setRecording(_ on: Bool) {
        guard on != recording else { return }
        recording = on
        for fd in fds.values { send(["type": "recording", "on": on], to: fd) }
    }

    private func send(_ m: [String: Any], to fd: Int32) {
        guard let d = try? JSONSerialization.data(withJSONObject: m) else { return }
        _ = (d + [10]).withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
    }

    private func read(_ fd: Int32, _ id: Int) {
        var rest = Data(), b = [UInt8](repeating: 0, count: 65536)
        while true {
            let r = Foundation.read(fd, &b, b.count)
            if r <= 0 { break }
            rest.append(contentsOf: b[0..<r])
            while let i = rest.firstIndex(of: 10) {
                let line = Data(rest[rest.startIndex..<i]); rest = Data(rest[(i + 1)...])
                if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(m, fd, id) }
            }
            if rest.count > 4_000_000 { break }
        }
        DispatchQueue.main.async { self.fds[id] = nil; self.states[id] = nil; close(fd); self.onChange?() }
    }

    private func handle(_ m: [String: Any], _ fd: Int32, _ id: Int) {
        switch m["type"] as? String {
        case "hello":
            onHello?()
            if let b = m["build"] as? String { DispatchQueue.main.async { if let i = self.installedBuild, b != i { self.send(["type": "reload"], to: fd) } } }
        case "state":
            var s = BrowserState(); s.current = m["current"] as? Int; s.focused = m["focused"] as? Bool ?? false
            for w in m["windows"] as? [[String: Any]] ?? [] {
                guard let i = w["id"] as? Int else { continue }
                func n(_ k: String) -> Double { (w[k] as? NSNumber)?.doubleValue ?? 0 }
                s.windows[i] = BrowserWindow(tab: w["tab"] as? Int ?? 0, bounds: CGRect(x: n("left"), y: n("top"), width: n("width"), height: n("height")), address: w["url"] as? String ?? "")
            }
            DispatchQueue.main.async { if self.fds[id] != nil { self.states[id] = s; self.onChange?() } }
        case "load":
            guard ours(m["url"] as? String ?? ""), let w = m["window"] as? Int else { return }
            DispatchQueue.main.async { self.onLoad?(id, w) }
        case "note":
            // A tab of another project, open in the background, has no place in this one's notes.
            if let page = m["page"] as? String, !ours(page) { return }
            var out: [String: Any] = [:]
            for k in ["t", "kind", "tab", "url", "text", "label", "role", "status", "address", "app", "title", "how"] {
                switch m[k] {
                case let s as String: out[k] = k == "url" || k == "address" || k == "app" ? Clean.address(s) : Clean.text(s)
                case let n as NSNumber: out[k] = n
                default: break
                }
            }
            guard let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
            onNote?(d)
        case "test":
            if let d = m["do"] as? String { DispatchQueue.main.async { self.onTest?(d) } }
        default: break
        }
    }
}
