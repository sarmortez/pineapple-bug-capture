import AVFoundation
import Core
import Foundation
import IOKit.ps

/// The end-of-day check: a slower, more accurate transcription finds phrases the live one missed.
final class Recheck {
    let home: Home; var settings: Settings; let clips: Clips, script: URL
    init(home: Home, settings: Settings, clips: Clips, script: URL) { self.home = home; self.settings = settings; self.clips = clips; self.script = script }

    static var onMains: Bool {
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        return (IOPSGetProvidingPowerSourceType(blob).takeUnretainedValue() as String) == kIOPSACPowerValue
    }
    var installed: Bool { FileManager.default.isExecutableFile(atPath: home.python.path) }

    /// Returns how many moments were found that the live check missed, or nil if there was nothing to check.
    func run() async throws -> Int? {
        let todo = await clips.pieces().filter { $0.info.checked != true && $0.info.end < wallNow() - 1 }
        guard !todo.isEmpty else { return nil }
        // One sound file holding only the stretches with speech, and a table from its time back to the clock.
        var sound: [Int16] = [], table: [(at: Double, wall: Double, length: Double)] = []
        for p in todo {
            guard !p.info.voice.isEmpty, let all = try? await Self.samples(p.url) else { continue }
            var groups: [[Double]] = []
            for v in p.info.voice {
                let a = max(v[0] - 1, p.info.start), b = min(v[1] + 1, p.info.end)
                if let l = groups.last, a <= l[1] { groups[groups.count - 1][1] = max(l[1], b) } else if b > a { groups.append([a, b]) }
            }
            for g in groups {
                let i = max(0, Int((g[0] - p.info.start) * 16000)), j = min(all.count, Int((g[1] - p.info.start) * 16000))
                guard j > i else { continue }
                table.append((Double(sound.count) / 16000, g[0], Double(j - i) / 16000))
                sound += all[i..<j]; sound += [Int16](repeating: 0, count: 8000)
            }
        }
        var words: [Word] = []
        if !sound.isEmpty {
            for w in try transcribe(sound) {
                guard let r = table.last(where: { $0.at <= w.start + 0.01 }), w.start - r.at < r.length + 0.5 else { continue }
                words.append(Word(w.text, r.wall + w.start - r.at, r.wall + max(w.end, w.start) - r.at))
            }
        }
        words.sort { $0.start < $1.start }
        // Pieces that follow each other without a gap belong to one stretch of recording.
        var stretches: [ClosedRange<Double>] = []
        for p in todo {
            if let l = stretches.last, p.info.start - l.upperBound < 1.5 { stretches[stretches.count - 1] = l.lowerBound...max(p.info.end, l.upperBound) }
            else { stretches.append(p.info.start...p.info.end) }
        }
        let known = clips.saved()
        for k in known {
            let its = words.filter { $0.end > k.moment.start && $0.start < k.moment.end ?? 0 }
            if !its.isEmpty { try? Clips.write(its, to: k.url) }
        }
        let heard = PhraseMatcher(names: settings.triggerNames).find(in: words)
        let all = MomentTracker.moments(from: heard, words: words, stretches: stretches, before: settings.secondsBeforePhrase, longest: settings.maxMomentSeconds, silence: settings.silenceSeconds, how: "found later")
        var found = 0
        for m in all where !known.contains(where: { $0.moment.kind == m.kind && abs($0.moment.markedAt - m.markedAt) < 5 }) {
            if await clips.save(m, words: words.filter { $0.end > m.start && $0.start < m.end! }) != nil { found += 1 }
        }
        for p in todo {
            var i = p.info; i.checked = true
            try? JSONEncoder().encode(i).write(to: p.url.deletingPathExtension().appendingPathExtension("json"))
        }
        return found
    }

    private func transcribe(_ s: [Int16]) throws -> [Word] {
        let raw = home.run.appendingPathComponent("recheck.pcm")
        try s.withUnsafeBufferPointer { try Data(buffer: $0).write(to: raw) }
        defer { try? FileManager.default.removeItem(at: raw) }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        p.arguments = ["-n", "15", home.python.path, script.path, raw.path, settings.recheckModel, String(settings.language.prefix(2))]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem("the end-of-day check failed") }
        return try JSONDecoder().decode([Word].self, from: d)
    }

    static func samples(_ url: URL) async throws -> [Int16] {
        let a = AVURLAsset(url: url)
        guard let t = try await a.loadTracks(withMediaType: .audio).first else { return [] }
        let r = try AVAssetReader(asset: a)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        r.add(o); r.startReading()
        var out: [Int16] = []
        while let s = o.copyNextSampleBuffer() { if let b = s.dataBuffer { out += try b.dataBytes().withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } } }
        return out
    }
}
