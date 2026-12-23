import AVFoundation
import CoreAudio
import Foundation

/// Delivers 16 kHz mono sound with host-clock times.
protocol SoundSource: AnyObject {
    var onSound: ((AVAudioPCMBuffer, CMTime) -> Void)? { get set }
    var name: String { get }
    func start() throws
    func stop()
}

struct Problem: Error { let text: String; init(_ t: String) { text = t } }

final class Microphone: NSObject, SoundSource, AVCaptureAudioDataOutputSampleBufferDelegate {
    var onSound: ((AVAudioPCMBuffer, CMTime) -> Void)?
    private(set) var name = ""
    private let wanted: String
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "microphone", qos: .userInitiated)

    init(wanted: String) { self.wanted = wanted }

    /// The named one; else the built-in one unless the lid is closed; else any that is neither Bluetooth nor virtual.
    static func choose(_ wanted: String) -> AVCaptureDevice? {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
            .filter { !$0.isSuspended && $0.isConnected }
        if !wanted.isEmpty, let d = all.first(where: { $0.localizedName.localizedCaseInsensitiveContains(wanted) }) { return d }
        func isType(_ d: AVCaptureDevice, _ t: UInt32) -> Bool { UInt32(bitPattern: d.transportType) == t }
        if !lidClosed(), let d = all.first(where: { isType($0, kAudioDeviceTransportTypeBuiltIn) }) { return d }
        return all.first { d in isType(d, kAudioDeviceTransportTypeUSB) || isType(d, kAudioDeviceTransportTypeThunderbolt) }
    }

    static func lidClosed() -> Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard s != 0 else { return false }
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    func start() throws {
        guard let device = Self.choose(wanted) else { throw Problem("no microphone found") }
        name = device.localizedName
        let s = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let out = AVCaptureAudioDataOutput()
        out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                             AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddInput(input), s.canAddOutput(out) else { throw Problem("the microphone \(name) cannot be opened") }
        s.addInput(input); s.addOutput(out)
        session = s
        queue.async { s.startRunning() }
    }

    func stop() {
        guard let s = session else { return }
        session = nil
        queue.async { s.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let s = session, let clock = s.synchronizationClock else { return }
        let n = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: soundFormat, frameCapacity: n) else { return }
        buf.frameLength = n
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(n), into: buf.mutableAudioBufferList) == noErr else { return }
        onSound?(buf, CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock()))
    }
}

/// Plays a sound file into the recorder at real speed (scripted checks only; nothing is heard in the room).
final class FileSound: SoundSource {
    var onSound: ((AVAudioPCMBuffer, CMTime) -> Void)?
    let name = "test sound"
    private let url: URL
    private static let began = hostNow()   // the file keeps its place across pauses, like a room would
    private var timer: DispatchSourceTimer?
    private var samples: [Int16] = []
    private let queue = DispatchQueue(label: "test-sound")

    init(_ url: URL) throws {
        self.url = url
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard f.processingFormat.sampleRate == 16000, f.processingFormat.channelCount == 1,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { throw Problem("test sound must be 16 kHz mono") }
        try f.read(into: b)
        samples = Array(UnsafeBufferPointer(start: b.int16ChannelData![0], count: Int(b.frameLength)))
        Log.write("test sound began \(wall(Self.began))")
    }

    func start() {
        let n = 1600
        var next = Int((hostNow() - Self.began).seconds * 16000)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler { [weak self] in
            guard let self, let buf = AVAudioPCMBuffer(pcmFormat: soundFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
            buf.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { buf.int16ChannelData![0][i] = self.samples[(next + i) % self.samples.count] &+ Int16.random(in: -3...3) }
            self.onSound?(buf, Self.began + CMTime(value: CMTimeValue(next), timescale: 16000))
            next += n
        }
        t.resume(); timer = t
    }
    func stop() { timer?.cancel(); timer = nil }
}

/// Tells speech from quiet, so that recognition only works when somebody talks.
struct VoiceDetector {
    private var floor = 200.0
    private var until = 0.0
    private(set) var ranges: [[Double]] = []
    private(set) var lastNonZero = 0.0, lastVoice = 0.0

    mutating func hears(_ b: AVAudioPCMBuffer, at t: Double) -> Bool {
        let p = b.int16ChannelData![0], n = Int(b.frameLength)
        var sum = 0.0
        for i in 0..<n { let v = Double(p[i]); sum += v * v }
        let rms = (sum / Double(max(n, 1))).squareRoot()
        if rms > 0 { lastNonZero = t }
        let length = Double(n) / 16000
        floor = rms < floor ? floor * 0.9 + rms * 0.1 : min(floor * (1 + 0.05 * length), 2000)
        if rms > max(floor * 2.2, 45) {
            until = t + length + 2.5; lastVoice = t + length
            if let last = ranges.last, t - last[1] < 2 { ranges[ranges.count - 1][1] = t + length } else { ranges.append([t, t + length]) }
        }
        return t < until
    }
    mutating func takeRanges() -> [[Double]] { defer { ranges = [] }; return ranges }
}
