import AVFoundation
import Core
import Foundation

struct PieceInfo: Codable { var start: Double, end: Double, voice: [[Double]], checked: Bool? }

/// Writes the rolling recording as short files. Everything runs on `queue`.
final class PieceWriter {
    let queue = DispatchQueue(label: "pieces", qos: .userInitiated)
    private var folder: URL   // queue
    let longest: Double
    var takeVoice: () -> [[Double]] = { [] }

    private final class Piece {
        let writer: AVAssetWriter, sound: AVAssetWriterInput
        var picture: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?
        let url: URL, start: CMTime, startWall: Double
        var lastPicture = CMTime.invalid, end: CMTime
        init(_ w: AVAssetWriter, _ s: AVAssetWriterInput, _ u: URL, _ t: CMTime) { writer = w; sound = s; url = u; start = t; end = t; startWall = wall(t) }
    }
    private var piece: Piece?
    private var last: CVPixelBuffer?
    private var held: [Data] = []   // notes that arrive just before the first sound opens a file
    private let finishing = DispatchGroup()
    private(set) var failed: String?

    init(folder: URL, longest: Double) { self.folder = folder; self.longest = longest }

    func sound(_ b: AVAudioPCMBuffer, at t: CMTime) {
        queue.async { [self] in
            if let p = piece, (t - p.start).seconds >= longest || p.writer.status == .failed { roll(at: t) }
            if piece == nil { begin(at: t) }
            guard let p = piece, let s = Self.sample(b, t) else { return }
            if p.sound.isReadyForMoreMediaData, p.sound.append(s) { p.end = t + s.duration } else { Log.write("sound not written, writer status \(p.writer.status.rawValue)") }
            // An unchanged page sends no frames; repeat the last one so that sound and picture stay together.
            if p.picture != nil, let last, !p.lastPicture.isValid || (t - p.lastPicture).seconds > 2 { show(last, at: t) }
        }
    }

    func picture(_ pb: CVPixelBuffer, at t: CMTime) {
        queue.async { [self] in
            guard let p = piece else { return }
            let same = last.map { CVPixelBufferGetWidth($0) == CVPixelBufferGetWidth(pb) && CVPixelBufferGetHeight($0) == CVPixelBufferGetHeight(pb) } ?? false
            last = pb
            if p.picture == nil || !same { roll(at: p.end) }
            show(pb, at: t)
        }
    }

    func pictureOff() {
        queue.async { [self] in
            guard last != nil else { return }
            last = nil
            if let p = piece { roll(at: p.end) }
        }
    }

    /// Closes the current piece and goes on with a new one.
    func cut(then: @escaping () -> Void) {
        queue.async { [self] in
            if let p = piece { roll(at: p.end) }
            finishing.notify(queue: .global(qos: .utility), execute: then)
        }
    }

    func stop(then: @escaping () -> Void = {}) {
        queue.async { [self] in
            close(); last = nil; held = []
            finishing.notify(queue: .global(qos: .utility), execute: then)
        }
    }

    /// From now on the recording belongs to another project.
    func move(to f: URL) { queue.async { [self] in close(); last = nil; held = []; folder = f } }

    func note(_ line: Data) {
        queue.async { [self] in
            guard let p = piece else { if held.count < 500 { held.append(line) }; return }
            let u = p.url.deletingPathExtension().appendingPathExtension("notes.jsonl")
            if let h = try? FileHandle(forWritingTo: u) { _ = try? h.seekToEnd(); try? h.write(contentsOf: line + [10]); try? h.close() }
            else { try? (line + [10]).write(to: u) }
        }
    }

    private func roll(at t: CMTime) { close(); begin(at: t) }

    private func show(_ pb: CVPixelBuffer, at t: CMTime) {
        guard let p = piece, let input = p.picture, input.isReadyForMoreMediaData else { return }
        var t = CMTimeMaximum(t, p.start)
        if p.lastPicture.isValid, t <= p.lastPicture { t = p.lastPicture + CMTime(value: 1, timescale: 1000) }
        if p.adaptor!.append(pb, withPresentationTime: t) { p.lastPicture = t }
    }

    private func begin(at t: CMTime) {
        let name = String(Int(wall(t) * 1000))
        let url = folder.appendingPathComponent(name + ".mov")
        do {
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            w.movieFragmentInterval = CMTime(value: 5, timescale: 1)   // readable up to the last 5 s after a crash
            let s = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
            s.expectsMediaDataInRealTime = true
            w.add(s)
            let p = Piece(w, s, url, t)
            if let last {
                let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: CVPixelBufferGetWidth(last), AVVideoHeightKey: CVPixelBufferGetHeight(last),
                    AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.5, AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 10,
                                                      AVVideoExpectedSourceFrameRateKey: 5] as [String: Any]])
                v.expectsMediaDataInRealTime = true
                w.add(v)
                p.picture = v
                p.adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: nil)
            }
            guard w.startWriting() else { throw w.error ?? Problem("cannot write") }
            w.startSession(atSourceTime: t)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            piece = p; failed = nil
            let early = held; held = []; early.forEach(note)
            if let last { show(last, at: t) }
        } catch { failed = "the recording cannot be saved"; Log.write("piece: \((error as NSError).domain) \((error as NSError).code)") }
    }

    private func close() {
        guard let p = piece else { return }
        piece = nil
        let info = PieceInfo(start: p.startWall, end: p.startWall + (p.end - p.start).seconds, voice: takeVoice(), checked: nil)
        guard p.writer.status == .writing, p.end > p.start else { p.writer.cancelWriting(); return }
        finishing.enter()
        p.sound.markAsFinished(); p.picture?.markAsFinished()
        p.writer.endSession(atSourceTime: p.end)
        p.writer.finishWriting { [finishing] in
            if p.writer.status != .completed { Log.write("piece did not finish: \(p.writer.error.map { ($0 as NSError).code } ?? 0)") }
            try? JSONEncoder().encode(info).write(to: p.url.deletingPathExtension().appendingPathExtension("json"))
            finishing.leave()
        }
    }

    static func sample(_ b: AVAudioPCMBuffer, _ t: CMTime) -> CMSampleBuffer? {
        var s: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16000), presentationTimeStamp: t, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: b.format.formatDescription,
                                   sampleCount: CMItemCount(b.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &s) == noErr, let s,
              CMSampleBufferSetDataBufferFromAudioBufferList(s, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: b.audioBufferList) == noErr else { return nil }
        return s
    }
}
