import AVFoundation
import Core
import CoreAudio
import AppKit
import Speech

/// Live phrase recognition with the Mac's own on-device speech model.
final class LivePhrases {
    var onHeard: ((Heard) -> Void)?   // main thread, wall-clock times
    var onProblem: ((String) -> Void)?
    private let locale: Locale; private var matcher: PhraseMatcher
    private let queue = DispatchQueue(label: "listen", qos: .userInitiated)
    private var tally = PhraseTally()
    private var finals: [Word] = [], draft: [Word] = []
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    // Only speech is fed, joined end to end: gaps in the timeline, or finalizing early, make the recogniser
    // write short phrases as "...". `joins` leads back from its time to the clock.
    private var joins: [(fed: Double, wall: Double)] = [], fed = 0.0, talking = false
    private var early: [(AVAudioPCMBuffer, CMTime)] = []
    private var life = 0

    init(language: String, names: [String]) { locale = Locale(identifier: language); matcher = PhraseMatcher(names: names) }

    func listen(for names: [String]) { queue.async { self.matcher = PhraseMatcher(names: names) } }

    static func transcriber(_ l: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange])
    }

    static func installModel(_ language: String) async throws {
        let t = transcriber(Locale(identifier: language))
        if let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await r.downloadAndInstall() }
    }

    func start() {
        queue.async { [self] in
            life += 1
            let mine = life
            joins = []; fed = 0; talking = false; early = []; draft = []; tally = PhraseTally()
            let t = Self.transcriber(locale)
            let a = SpeechAnalyzer(modules: [t])
            let (stream, c) = AsyncStream.makeStream(of: AnalyzerInput.self)
            input = c; analyzer = a
            Task {
                do {
                    try await a.start(inputSequence: stream)
                } catch { failed(mine, error) }
            }
            Task {
                do { for try await r in t.results { queue.async { [self] in if mine == life { take(r) } } } }
                catch { failed(mine, error) }
            }
        }
    }

    private func failed(_ mine: Int, _ e: Error) {
        queue.async { [self] in
            guard mine == life else { return }
            Log.write("speech recognition: \((e as NSError).domain) \((e as NSError).code), restarting")
            DispatchQueue.main.async { self.onProblem?("speech recognition stopped and is restarting") }
            queue.asyncAfter(deadline: .now() + 3) { [self] in if mine == life { start() } }
        }
    }

    func stop() {
        queue.async { [self] in
            life += 1
            input?.finish(); input = nil
            let a = analyzer; analyzer = nil
            Task { await a?.cancelAndFinishNow() }
        }
    }

    func feed(_ b: AVAudioPCMBuffer, at t: CMTime, voice: Bool) {
        queue.async { [self] in
            guard input != nil else { return }
            if voice {
                if !talking {
                    joins.append((fed, wall(early.first?.1 ?? t)))
                    if joins.count > 500 { joins.removeFirst(250) }
                    early.forEach { send($0.0) }; early = []
                }
                talking = true
                send(b)
            } else {
                talking = false
                early.append((b, t))
                while let f = early.first, (t - f.1).seconds > 0.5 { early.removeFirst() }
            }
        }
    }

    private func send(_ b: AVAudioPCMBuffer) {
        input?.yield(AnalyzerInput(buffer: b))
        fed += Double(b.frameLength) / 16000
    }
    private func clock(_ t: Double) -> Double {
        guard let j = joins.last(where: { $0.fed <= t + 0.001 }) ?? joins.first else { return wallNow() }
        return j.wall + t - j.fed
    }

    private func take(_ r: SpeechTranscriber.Result) {
        var words: [Word] = []
        for run in r.text.runs {
            guard let range = run.audioTimeRange else { continue }
            let parts = r.text[run.range].characters.split(separator: " ").map(String.init)
            // Placed by its end and never longer than a word can be: silences are cut out, and the first word after
            // one may be reported from before the cut, with the silence as part of it.
            let n = Double(max(parts.count, 1)), d = min(range.duration.seconds / n, 1.2), s = clock(range.end.seconds - 0.01) + 0.01 - d * n
            for (i, p) in parts.enumerated() { words.append(Word(p, s + d * Double(i), s + d * Double(i + 1))) }
        }
        // One word of the previous utterance, for a phrase cut in two; it is never a phrase by itself.
        let before = finals.suffix(1).filter { matcher.find(in: [$0]).isEmpty }
        for var h in tally.new(in: matcher.find(in: before + words), isFinal: r.isFinal) {
            // A draft only knows that its last word has just been said.
            if !r.isFinal { h.end = clock(r.range.end.seconds); h.at = max(h.end - 1.2, h.at) }
            let heard = h
            DispatchQueue.main.async { self.onHeard?(heard) }
        }
        if r.isFinal {
            finals += words; draft = []
            let old = wallNow() - 4000   // longer than the longest moment
            finals.removeAll { $0.end < old }
        } else { draft = words }
    }

    func words(from: Double, to: Double) -> [Word] { queue.sync { (finals + draft).filter { $0.end > from && $0.start < to } } }
}

/// Who else uses the microphone, and whether a call window is open.
enum OtherApps {
    /// Parts of macOS that listen without a person having started anything.
    static let system: Set<String> = ["com.apple.CoreSpeech", "com.apple.assistantd", "com.apple.Siri", "com.apple.accessibility.heard", "com.apple.universalaccessd",
                                      "com.apple.controlcenter", "com.apple.cmio.ContinuityCaptureAgent", "com.apple.audiomxd", "com.apple.mediaremoted"]

    private static func value<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ start: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v = start, n = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? v : nil
    }

    static func usingMicrophone(ignoring: [String]) -> [String] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard value(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1, let pid = value(id, kAudioProcessPropertyPID, pid_t(0)), pid != getpid() else { return nil }
            let bundle = (value(id, kAudioProcessPropertyBundleID, nil as Unmanaged<CFString>?) ?? nil)?.takeRetainedValue() as String? ?? ""
            if system.contains(bundle) || ignoring.contains(where: { !$0.isEmpty && bundle.hasPrefix($0) }) { return nil }
            return name(pid, bundle)
        }
    }

    static func name(_ pid: pid_t, _ bundle: String) -> String {
        let main = bundle.components(separatedBy: ".helper")[0]
        return NSRunningApplication.runningApplications(withBundleIdentifier: main).first?.localizedName ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? (bundle.isEmpty ? "another app" : bundle)
    }

    static func openCall(_ rules: [(app: String, title: NSRegularExpression)]) -> String? {
        var pids: [pid_t: (String, NSRegularExpression)] = [:]
        for r in rules { for a in NSRunningApplication.runningApplications(withBundleIdentifier: r.app) { pids[a.processIdentifier] = (a.localizedName ?? r.app, r.title) } }
        guard !pids.isEmpty else { return nil }
        for w in Windows.all(onScreen: false) where !w.title.isEmpty {
            if let (n, t) = pids[w.pid], t.firstMatch(in: w.title, range: NSRange(w.title.startIndex..., in: w.title)) != nil { return n }
        }
        return nil
    }
}
