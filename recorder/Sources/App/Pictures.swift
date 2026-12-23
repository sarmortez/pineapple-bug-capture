import AVFoundation
import Core
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `SpokenBugCapture --pictures <moment folder> [--at 3,7.5] [--back 120]`: writes the pictures worth looking at to
/// <moment>/pictures, named by their seconds before or after the phrase. Without options it chooses them itself:
/// the phrase, the end, just after each click and error, and every clear change of the screen.
enum MomentPictures {
    static let most = 14
    typealias Film = (url: URL, start: Double, end: Double)

    static func run(_ folder: URL, at: [Double], back: Double?, home: Home) async throws {
        let c = try JSONDecoder().decode(ClipFile.self, from: Data(contentsOf: folder.appendingPathComponent("clip.json")))
        let zero = c.moment.markedAt
        var films: [Film] = c.parts.filter(\.picture).map { (folder.appendingPathComponent($0.file), $0.start, $0.end) }
        var notes = Self.notes(folder.appendingPathComponent("notes.jsonl"))
        if let back {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("from.json").path) { throw Problem("this moment was recorded on another Mac") }
            // Only for this one moment, and only when the clip does not explain it.
            let from = c.moment.start - back, to = c.moment.start
            films = []; notes = []
            for p in await Clips(home: home).pieces() where p.info.end > from && p.info.start < to {
                films.append((p.url, p.info.start, p.info.end))
                notes += Self.notes(p.url.deletingPathExtension().appendingPathExtension("notes.jsonl"))
            }
            notes = notes.filter { $0.t >= from && $0.t <= to }
            let lines = notes.map(\.line).joined(separator: Data([10]))
            try Data(lines).write(to: folder.appendingPathComponent("notes-back.jsonl"))
        }
        let marks = notes.compactMap { try? JSONSerialization.jsonObject(with: $0.line) as? [String: Any] }
        let range = back.map { (c.moment.start - $0)...c.moment.start } ?? c.moment.start...(c.moment.end ?? zero)
        let out = folder.appendingPathComponent("pictures")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var wanted: [Double]
        if at.isEmpty {
            var first = back == nil ? [zero, range.upperBound - 0.4] : films.map { max($0.start, range.lowerBound) + 0.5 }
            first += notes.filter { ["click", "error", "request"].contains($0.kind) }.map { $0.t + 1 }
            wanted = Self.apart(first.filter(range.contains), by: 1.5)
            if wanted.count > most - 4 { wanted = stride(from: 0, to: most - 4, by: 1).map { wanted[$0 * wanted.count / (most - 4)] } }
            // What was drawn is what the person wanted to show: each finished drawing, before anything was erased.
            let drawn = Stroke.drawn(marks).map(\.at).sorted(), erased = marks.filter { $0["kind"] as? String == "erase" }.compactMap { $0["t"] as? Double }
            for (i, t) in drawn.enumerated() {
                let next = min(erased.filter { $0 > t }.min() ?? .infinity, range.upperBound)
                if i + 1 == drawn.count || drawn[i + 1] > next || drawn[i + 1] - t > 10 { wanted.append(min(t + 0.3, (t + next) / 2)) }
            }
            wanted = wanted.filter(range.contains)
            for t in await Self.changes(films, in: range) where wanted.count < most && !wanted.contains(where: { abs($0 - t) < 1.5 }) { wanted.append(t) }
        } else { wanted = at.map { zero + $0 } }
        for t in wanted.sorted() {
            guard let f = films.first(where: { $0.start <= t && t < $0.end }), let i = await Self.image(f, t, nil) else { continue }
            let s = t - zero
            let url = out.appendingPathComponent(String(format: s < 0 ? "before-%05.1f.jpg" : "after-%05.1f.jpg", abs(s)))
            guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(d, Stroke.onto(i, Stroke.visible(marks, at: t)), [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            CGImageDestinationFinalize(d)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            print(url.path)
        }
    }

    private static func notes(_ u: URL) -> [(t: Double, kind: String, line: Data)] {
        ((try? Data(contentsOf: u)) ?? Data()).split(separator: 10).compactMap { l in
            guard let j = try? JSONSerialization.jsonObject(with: l) as? [String: Any], let t = j["t"] as? Double else { return nil }
            return (t, j["kind"] as? String ?? "", Data(l))
        }
    }

    private static func apart(_ ts: [Double], by gap: Double) -> [Double] {
        ts.sorted().reduce(into: [Double]()) { out, t in if out.last.map({ t - $0 >= gap }) ?? true { out.append(t) } }
    }

    private static func image(_ f: Film, _ t: Double, _ size: CGSize?) async -> CGImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: f.url))
        // Pictures are only stored when the screen changes, so the one shown at t may be from earlier.
        g.requestedTimeToleranceBefore = .positiveInfinity; g.requestedTimeToleranceAfter = .zero
        if let size { g.maximumSize = size }
        return try? await g.image(at: CMTime(seconds: max(0, t - f.start), preferredTimescale: 600)).image
    }

    /// Times just after the screen changed, the biggest changes first.
    private static func changes(_ films: [Film], in range: ClosedRange<Double>) async -> [Double] {
        var out: [(Double, Double)] = [], last: [UInt8]?
        for f in films {
            for t in stride(from: max(f.start, range.lowerBound) + 0.5, to: min(f.end, range.upperBound), by: 1) {
                guard let i = await image(f, t, CGSize(width: 160, height: 100)) else { continue }
                var px = [UInt8](repeating: 0, count: 64 * 40)
                px.withUnsafeMutableBytes { b in
                    CGContext(data: b.baseAddress, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.draw(i, in: CGRect(x: 0, y: 0, width: 64, height: 40))
                }
                if let l = last {
                    let d = zip(px, l).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                    if Double(d) / Double(px.count) > 2 { out.append((t, Double(d))) }
                }
                last = px
            }
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
