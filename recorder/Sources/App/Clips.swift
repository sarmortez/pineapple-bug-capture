import AVFoundation
import Core
import Foundation

struct ClipPart: Codable { var file: String, start: Double, end: Double, picture: Bool }
struct ClipFile: Codable { var moment: Moment, parts: [ClipPart], app: String }

/// Cuts a moment out of the rolling recording into its own folder.
struct Clips {
    let home: Home

    struct Stored { var url: URL, info: PieceInfo }

    /// Finished pieces, oldest first. A piece left by a crash has no .json; its length is read from the film itself.
    func pieces() async -> [Stored] {
        var out: [Stored] = []
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home.pieces.path)) ?? []).filter { $0.hasSuffix(".mov") }.sorted()
        for n in names {
            let url = home.pieces.appendingPathComponent(n), side = url.deletingPathExtension().appendingPathExtension("json")
            if let d = try? Data(contentsOf: side), let i = try? JSONDecoder().decode(PieceInfo.self, from: d) { out.append(Stored(url: url, info: i)); continue }
            guard let ms = Double(n.dropLast(4)), let len = try? await AVURLAsset(url: url).load(.duration).seconds, len > 0 else { continue }
            out.append(Stored(url: url, info: PieceInfo(start: ms / 1000, end: ms / 1000 + len, voice: [[ms / 1000, ms / 1000 + len]], checked: nil)))
        }
        return out
    }

    @discardableResult
    func save(_ m: Moment, words: [Word]) async -> URL? {
        guard let end = m.end else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let base = "\(f.string(from: Date(timeIntervalSince1970: m.markedAt)))_\(m.kind.rawValue)"
        let fm = FileManager.default
        var name = base, n = 2
        while fm.fileExists(atPath: home.moments.appendingPathComponent(name).path) { name = "\(base)-\(n)"; n += 1 }
        let work = home.moments.appendingPathComponent("." + name)
        try? fm.removeItem(at: work)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var parts: [ClipPart] = [], notes = Data()
            for p in await pieces() where p.info.end > m.start && p.info.start < end {
                let from = max(m.start, p.info.start), to = min(end, p.info.end)
                guard to - from > 0.05 else { continue }
                let file = "part-\(parts.count + 1).mov"
                do {
                    let picture = try await Self.trim(p.url, from: from - p.info.start, to: to - p.info.start, into: work.appendingPathComponent(file))
                    parts.append(ClipPart(file: file, start: from, end: to, picture: picture))
                } catch { Log.write("clip part: \((error as NSError).code)") }
                if let d = try? Data(contentsOf: p.url.deletingPathExtension().appendingPathExtension("notes.jsonl")) {
                    for line in d.split(separator: 10) {
                        if let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let t = j["t"] as? Double, t >= m.start - 1, t <= end { notes.append(line + [10]) }
                    }
                }
            }
            guard !parts.isEmpty else { throw Problem("nothing recorded for this moment") }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(ClipFile(moment: m, parts: parts, app: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")).write(to: work.appendingPathComponent("clip.json"))
            try notes.write(to: work.appendingPathComponent("notes.jsonl"))
            try Self.write(words, to: work)
            let done = home.moments.appendingPathComponent(name)
            try fm.moveItem(at: work, to: done)
            Log.write("saved \(name) (\(m.how)), \(parts.count) parts")
            return done
        } catch {
            try? fm.removeItem(at: work)
            Log.write("moment not saved: \((error as? Problem)?.text ?? String((error as NSError).code))")
            return nil
        }
    }

    static func write(_ words: [Word], to folder: URL) throws {
        try JSONEncoder().encode(words).write(to: folder.appendingPathComponent("words.json"))
        try words.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ").write(to: folder.appendingPathComponent("words.txt"), atomically: true, encoding: .utf8)
    }

    /// The moments recorded on this Mac. One that was split into several items is in here once for each. One that came from a colleague has nothing to do with its recordings.
    func saved() -> [(url: URL, moment: Moment)] {
        ((try? FileManager.default.contentsOfDirectory(at: home.moments, includingPropertiesForKeys: nil)) ?? []).compactMap { u in
            guard !FileManager.default.fileExists(atPath: u.appendingPathComponent("from.json").path), let d = try? Data(contentsOf: u.appendingPathComponent("clip.json")), let c = try? JSONDecoder().decode(ClipFile.self, from: d) else { return nil }
            return (u, c.moment)
        }
    }

    /// Copies a stretch without re-encoding. Returns whether it has a picture.
    static func trim(_ url: URL, from: Double, to: Double, into out: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let start = CMTime(seconds: from, preferredTimescale: 16000), end = CMTime(seconds: to, preferredTimescale: 16000)
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: out, fileType: .mov)
        var pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput, Bool)] = [], picture = false
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first, let hint = try await track.load(.formatDescriptions).first else { continue }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: nil), i = AVAssetWriterInput(mediaType: type, outputSettings: nil, sourceFormatHint: hint)
            o.alwaysCopiesSampleData = false; i.expectsMediaDataInRealTime = false
            reader.add(o); writer.add(i); pairs.append((o, i, type == .video))
            if type == .video { picture = true }
        }
        guard !pairs.isEmpty, reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? Problem("cannot cut") }
        writer.startSession(atSourceTime: start)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for (o, i, isVideo) in pairs {
                g.addTask {
                    // Film can only begin at a full picture, so keep the group that covers the start.
                    var before: [CMSampleBuffer] = [], started = false
                    func put(_ s: CMSampleBuffer) async throws {
                        while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                        if !i.append(s) { throw writer.error ?? Problem("cannot cut") }
                    }
                    while let s = o.copyNextSampleBuffer() {
                        guard s.numSamples > 0 else { continue }
                        let t = s.presentationTimeStamp
                        if t >= end { break }
                        if !started {
                            let near = isVideo ? t <= start : t + s.duration <= start
                            if near {
                                if isVideo {
                                    let a = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first
                                    if !(a?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false) { before = [] }
                                    before.append(s)
                                }
                                continue
                            }
                            for b in before { try await put(b) }
                            before = []; started = true
                        }
                        try await put(s)
                    }
                    for b in before { try await put(b) }
                    i.markAsFinished()
                }
            }
            try await g.waitForAll()
        }
        reader.cancelReading()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Problem("cannot cut") }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: out.path)
        return picture
    }
}
