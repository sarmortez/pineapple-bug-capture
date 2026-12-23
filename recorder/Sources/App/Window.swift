import AppKit
import CoreMedia
import Foundation
import ScreenCaptureKit

struct WindowInfo { var id: CGWindowID, pid: pid_t, bounds: CGRect, title: String, layer: Int }

enum Windows {
    static func parse(_ d: [String: Any]) -> WindowInfo? {
        guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
              let b = d[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return WindowInfo(id: id, pid: pid, bounds: r, title: d[kCGWindowName as String] as? String ?? "", layer: d[kCGWindowLayer as String] as? Int ?? 0)
    }
    /// Front to back.
    static func all(onScreen: Bool) -> [WindowInfo] {
        let o: CGWindowListOption = onScreen ? [.optionOnScreenOnly, .excludeDesktopElements] : [.excludeDesktopElements]
        return (CGWindowListCopyWindowInfo(o, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(parse)
    }
    static func one(_ id: CGWindowID) -> WindowInfo? {
        (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first.flatMap(parse)
    }
}

/// Films one browser window. Frames wait 0.3 s before they are handed on, so that a switch to
/// another tab can still drop the frames taken before the add-on reported it.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Target: Equatable { var window: CGWindowID, width: Int, height: Int, rate: Int }
    static let hold = 0.3
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?

    private let queue = DispatchQueue(label: "window", qos: .userInitiated)
    private var wanted: Target?          // main thread
    private var working = false          // main thread
    private var current: Target?         // main thread
    private var stream: SCStream?        // main thread
    private var attempt = 0              // main thread
    private var generation = 0           // queue
    private var lastSign = CMTime.zero   // queue: the last time the system delivered anything, changed picture or not
    private var notBefore = CMTime.zero  // queue
    private var begun = CMTime.zero      // queue: when the present stream was started
    private var hasPicture = false       // queue: it has delivered a real picture, not only signs of life

    /// `fresh`: the window showed another tab until now, so its first tenth of a second is dropped.
    func want(_ t: Target?, fresh: Bool = false) {
        guard t != wanted else { return }
        let cut = t == nil || t?.window != wanted?.window
        wanted = t
        if cut {
            let after = fresh ? hostNow() + CMTime(value: 100, timescale: 1000) : .zero
            queue.sync { generation += 1; notBefore = after }
        }
        work()
    }

    private func work() {
        guard !working, wanted != current else { return }
        working = true
        attempt += 1
        let next = wanted, before = current, s = stream, mine = attempt
        // The system's capture service sometimes never answers after it was interrupted.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
            guard working, attempt == mine else { return }
            Log.write("window capture: no answer, starting over")
            attempt += 1; working = false; stream = nil; current = nil
            work()
        }
        Task { @MainActor in
            var made: SCStream? = s, ok = true
            do {
                if let next {
                    if let s, let before, before.window == next.window {
                        try await s.updateConfiguration(Self.config(next))
                    } else {
                        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                        guard let w = content.windows.first(where: { $0.windowID == next.window }) else { throw Problem("window is gone") }
                        let filter = SCContentFilter(desktopIndependentWindow: w)
                        if let s {
                            try await s.updateConfiguration(Self.config(next))
                            try await s.updateContentFilter(filter)
                        } else {
                            let n = SCStream(filter: filter, configuration: Self.config(next), delegate: self)
                            try n.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                            queue.sync { hasPicture = false }
                            try await n.startCapture()
                            queue.sync { begun = hostNow() }
                            made = n
                        }
                    }
                } else { try? await s?.stopCapture(); made = nil }
            } catch {
                Log.write("window capture: \(error is Problem ? (error as! Problem).text : (error as NSError).domain + " \((error as NSError).code)")")
                try? await s?.stopCapture(); made = nil; ok = false
            }
            guard attempt == mine else { try? await made?.stopCapture(); return }
            queue.sync { lastSign = hostNow() }
            stream = made; current = ok ? next : nil; working = false
            if ok { work() } else { try? await Task.sleep(for: .seconds(1)); work() }
        }
    }

    /// Called every few seconds while recording: a stream that delivers nothing at all is dead.
    func checkAlive() {
        guard !working, current != nil, let s = stream else { return }
        let (quiet, empty) = queue.sync { ((hostNow() - lastSign).seconds, !hasPicture && (hostNow() - begun).seconds > 2.5) }
        guard quiet > 6 || empty else { return }
        Log.write(empty ? "window capture: started but sends no picture, starting over" : "window capture: silent for \(Int(quiet)) s, starting over")
        stream = nil; current = nil
        Task { try? await s.stopCapture() }
        work()
    }

    static func config(_ t: Target) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = t.width; c.height = t.height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(t.rate))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.queueDepth = 8; c.showsCursor = true; c.capturesAudio = false
        c.ignoreShadowsSingleWindow = true
        return c
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer s: CMSampleBuffer, of type: SCStreamOutputType) {
        lastSign = hostNow()
        guard type == .screen, let pb = s.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, s.presentationTimeStamp >= notBefore else { return }
        hasPicture = true
        let g = generation, t = s.presentationTimeStamp
        queue.asyncAfter(deadline: .now() + Self.hold) { [weak self] in
            guard let self, self.generation == g else { return }
            self.onFrame?(pb, t)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.write("window capture stopped: \((error as NSError).code), restarting")
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            self.stream = nil; self.current = nil
            // The system's capture service needs a moment to come back; a stream made too early stays empty.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.work() }
        }
    }
}
