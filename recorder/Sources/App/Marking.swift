import AppKit
import Core

/// What the person draws over the web app's window. The film shows only the browser window, so the strokes are kept as notes
/// with their times and drawn onto the pictures afterwards.
enum Ink: String, CaseIterable {
    case red, blue, green
    var color: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 0.90, green: 0.10, blue: 0.13, alpha: 1)
        case .blue: NSColor(srgbRed: 0.08, green: 0.38, blue: 0.95, alpha: 1)
        case .green: NSColor(srgbRed: 0.05, green: 0.62, blue: 0.25, alpha: 1)
        }
    }
}

struct Stroke {
    var id: Int, ink: Ink, points: [CGPoint]   // 0...1 across and down the window
    var at = 0.0, width = 1.0                  // when it was finished; how wide the window was, in points

    static func draw(_ all: [Stroke], in c: CGContext, size: CGSize, line: CGFloat) {
        c.setLineCap(.round); c.setLineJoin(.round)
        for s in all {
            guard let first = s.points.first else { continue }
            let path = CGMutablePath()
            func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
            path.move(to: at(first)); for p in s.points.dropFirst() { path.addLine(to: at(p)) }
            // A thin white edge keeps the line visible on a background of the same colour.
            for (color, w) in [(NSColor.white.withAlphaComponent(0.85), line + 2.5), (s.ink.color, line)] {
                c.setStrokeColor(color.cgColor); c.setLineWidth(w); c.addPath(path); c.strokePath()
            }
        }
    }

    /// The strokes on the window at one time, read from the notes of a moment.
    static func visible(_ notes: [[String: Any]], at t: Double) -> [Stroke] {
        let gone = Set(notes.filter { $0["kind"] as? String == "erase" && ($0["t"] as? Double ?? .infinity) <= t }.compactMap { $0["id"] as? Int })
        return drawn(notes).filter { $0.at <= t && !gone.contains($0.id) }
    }
    static func drawn(_ notes: [[String: Any]]) -> [Stroke] {
        notes.compactMap { n in
            guard n["kind"] as? String == "draw", let id = n["id"] as? Int, let at = n["t"] as? Double, let ink = (n["color"] as? String).flatMap(Ink.init), let ps = n["points"] as? [[Double]] else { return nil }
            return Stroke(id: id, ink: ink, points: ps.filter { $0.count == 2 }.map { CGPoint(x: $0[0], y: $0[1]) }, at: at, width: max(n["width"] as? Double ?? 1000, 100))
        }
    }
    static func onto(_ i: CGImage, _ strokes: [Stroke]) -> CGImage {
        guard let s = strokes.first, let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return i }
        let size = CGSize(width: i.width, height: i.height)
        c.draw(i, in: CGRect(origin: .zero, size: size))
        c.translateBy(x: 0, y: size.height); c.scaleBy(x: 1, y: -1)
        draw(strokes, in: c, size: size, line: Canvas.line * size.width / s.width)
        return c.makeImage() ?? i
    }
}

/// The transparent sheet over the browser window.
final class Canvas: NSView {
    enum Tool: Equatable { case none, pen(Ink), eraser }
    static let line: CGFloat = 4
    var tool = Tool.none { didSet { window?.ignoresMouseEvents = tool == .none; needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var onNote: (([String: Any]) -> Void)?
    private(set) var strokes: [Stroke] = []
    private var current: Stroke?, began = 0.0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if tool != .none { addCursorRect(bounds, cursor: .crosshair) } }

    override func draw(_ r: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        // Fully clear pixels would let the click through to the page.
        if tool != .none { c.setFillColor(NSColor.black.withAlphaComponent(0.01).cgColor); c.fill(bounds) }
        Stroke.draw(strokes + (current.map { [$0] } ?? []), in: c, size: bounds.size, line: Self.line)
    }

    private func place(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x / bounds.width, 0), 1), y: min(max(p.y / bounds.height, 0), 1))
    }
    private func apart(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot((a.x - b.x) * bounds.width, (a.y - b.y) * bounds.height) }

    override func mouseDown(with e: NSEvent) {
        switch tool {
        case .pen(let ink): began = wallNow(); current = Stroke(id: Int(began * 1000), ink: ink, points: [place(e)])
        case .eraser: erase(at: place(e))
        case .none: break
        }
    }
    override func mouseDragged(with e: NSEvent) {
        if tool == .eraser { erase(at: place(e)); return }
        guard let last = current?.points.last else { return }
        let p = place(e)
        if apart(p, last) >= 2 { current!.points.append(p); needsDisplay = true }
    }
    override func mouseUp(with e: NSEvent) {
        guard var s = current else { return }
        current = nil; needsDisplay = true
        guard s.points.count > 1 else { return }   // a click is not a drawing
        s.at = wallNow(); s.width = bounds.width; strokes.append(s)
        func short(_ v: CGFloat) -> Double { (Double(v) * 10000).rounded() / 10000 }
        onNote?(["kind": "draw", "t": s.at, "id": s.id, "color": s.ink.rawValue, "width": Double(s.width), "points": s.points.map { [short($0.x), short($0.y)] }])
    }

    private func erase(at p: CGPoint) {
        func near(_ s: Stroke) -> Bool {
            zip(s.points, s.points.dropFirst()).contains { a, b in
                let d = CGPoint(x: (b.x - a.x) * bounds.width, y: (b.y - a.y) * bounds.height), v = CGPoint(x: (p.x - a.x) * bounds.width, y: (p.y - a.y) * bounds.height)
                let l = d.x * d.x + d.y * d.y, k = l == 0 ? 0 : min(max((v.x * d.x + v.y * d.y) / l, 0), 1)
                return hypot(v.x - k * d.x, v.y - k * d.y) < 12
            }
        }
        remove(strokes.filter(near))
    }
    func clear() { current = nil; remove(strokes) }
    private func remove(_ some: [Stroke]) {
        guard !some.isEmpty else { return }
        let t = wallNow(), ids = Set(some.map(\.id))
        for i in ids { onNote?(["kind": "erase", "t": t, "id": i]) }
        strokes.removeAll { ids.contains($0.id) }; needsDisplay = true
    }
}

private final class ToolButton: NSButton {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    var isOn = false { didSet { layer?.backgroundColor = isOn ? NSColor.black.withAlphaComponent(0.85).cgColor : nil; contentTintColor = ink?.color ?? (isOn ? .white : .black) } }
    var ink: Ink? { didSet { contentTintColor = ink?.color } }
    init(_ symbol: String, _ name: String, _ target: AnyObject, _ action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 24))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        toolTip = name; isBordered = false; imagePosition = .imageOnly; self.target = target; self.action = action
        wantsLayer = true; layer?.cornerRadius = 6; contentTintColor = .black; setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { nil }
}

private final class OfferButton: NSButton {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    init(_ target: AnyObject, _ action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        isBordered = false; self.target = target; self.action = action; wantsLayer = true
        layer?.cornerRadius = 6; layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
    }
    required init?(coder: NSCoder) { nil }
    func name(_ s: String) {
        title = s; attributedTitle = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        setFrameSize(NSSize(width: attributedTitle.size().width + 20, height: 22))
    }
}

/// The amber background: dragging it moves the sign.
private final class Plate: NSBox {
    var onDrag: ((NSPoint) -> Void)?, onDrop: (() -> Void)?
    private var last = NSPoint.zero
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v is NSButton ? v : v == nil ? nil : self }
    override func mouseDown(with e: NSEvent) { last = NSEvent.mouseLocation }
    override func mouseDragged(with e: NSEvent) { let p = NSEvent.mouseLocation; onDrag?(NSPoint(x: p.x - last.x, y: p.y - last.y)); last = p }
    override func mouseUp(with e: NSEvent) { onDrop?() }
}

/// A small sign on the browser window, with the pen beside the time. Never takes the keyboard from the browser.
final class Badge {
    enum Look { case marking(Kind, since: Date), message(String), offer(String, button: String, () -> Void) }
    private let panel: NSPanel, sheet: NSPanel, label = NSTextField(labelWithString: ""), box = Plate()
    let canvas = Canvas()
    private var pen: ToolButton!, inks: [ToolButton] = [], eraser: ToolButton!, bin: ToolButton!, answer: OfferButton!
    private var timer: Timer?, look: Look?, until: Date?, dragging = false
    /// From the window's top right corner to the sign's. The person's own place is kept.
    private var corner = NSPoint(x: 24, y: 96), memory: URL?
    var place: (() -> CGRect?)?
    /// The window is in front, so what is drawn on it can be shown.
    var inFront: (() -> Bool)?
    var invisible = false

    init(memory: URL?) {
        self.memory = memory
        func make(_ level: NSWindow.Level) -> NSPanel {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 30), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isFloatingPanel = true; p.level = level; p.ignoresMouseEvents = true
            p.isOpaque = false; p.backgroundColor = .clear; p.hidesOnDeactivate = false; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            return p
        }
        panel = make(.statusBar); sheet = make(.init(NSWindow.Level.statusBar.rawValue - 1))
        panel.hasShadow = true
        sheet.contentView = canvas
        box.boxType = .custom; box.borderWidth = 0; box.cornerRadius = 8; box.fillColor = NSColor(red: 0.98, green: 0.70, blue: 0.10, alpha: 1)
        box.contentViewMargins = .zero
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold); label.textColor = .black; label.alignment = .center
        pen = ToolButton("pencil.tip", "Draw on the page", self, #selector(penPressed))
        inks = Ink.allCases.map { k in let b = ToolButton("circle.fill", k.rawValue.capitalized, self, #selector(inkPressed(_:))); b.ink = k; return b }
        eraser = ToolButton("eraser", "Eraser", self, #selector(eraserPressed))
        bin = ToolButton("trash", "Remove all drawing", self, #selector(binPressed))
        answer = OfferButton(self, #selector(answered))
        for v in [label, pen!, eraser!, bin!, answer!] + inks { box.addSubview(v) }
        panel.contentView = box
        if let d = memory.flatMap({ try? Data(contentsOf: $0) }), let p = try? JSONDecoder().decode([Double].self, from: d), p.count == 2 { corner = NSPoint(x: p[0], y: p[1]) }
        box.onDrag = { [weak self] by in self?.move(by) }
        box.onDrop = { [weak self] in guard let self else { return }; self.dragging = false; if let m = self.memory { try? JSONEncoder().encode([Double(self.corner.x), Double(self.corner.y)]).write(to: m) }; self.refresh() }
    }

    func show(_ l: Look, seconds: Double? = nil) {
        look = l; until = seconds.map { Date().addingTimeInterval($0) }
        canvas.clear(); choose(.none)
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common); timer = t
        refresh(); if !invisible { panel.orderFrontRegardless() }
    }

    var picture: NSView { panel.contentView! }
    func hide() { timer?.invalidate(); timer = nil; look = nil; until = nil; dragging = false; canvas.clear(); choose(.none); panel.orderOut(nil); sheet.orderOut(nil) }

    // MARK: The pen

    private var marking: Bool { if case .marking = look { true } else { false } }
    var offering: Bool { if case .offer = look { true } else { false } }
    @objc func answered() { if case .offer(_, _, let yes) = look { hide(); yes() } }
    @objc private func penPressed() { choose(canvas.tool == .none ? .pen(.red) : .none) }
    @objc private func inkPressed(_ b: NSButton) { if let k = (b as? ToolButton)?.ink { choose(.pen(k)) } }
    @objc private func eraserPressed() { choose(.eraser) }
    @objc private func binPressed() { canvas.clear() }

    private func choose(_ t: Canvas.Tool) {
        canvas.tool = t
        pen.isOn = t != .none; eraser.isOn = t == .eraser
        for b in inks { b.isOn = t == .pen(b.ink!) }
        refresh()
    }

    private func move(_ by: NSPoint) {
        dragging = true
        corner = NSPoint(x: corner.x - by.x, y: corner.y - by.y)
        refresh()
    }

    func refresh() {
        if let until, Date() >= until { hide(); return }
        switch look {
        case .marking(let k, let since):
            let s = max(0, Int(Date().timeIntervalSince(since)))
            label.stringValue = "\(k.name)  \(s / 60):" + String(format: "%02d", s % 60)
        case .message(let m): label.stringValue = m
        case .offer(let m, let b, _): label.stringValue = m; if answer.title != b { answer.name(b) }
        case nil: return
        }
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 12, y: (30 - label.frame.height) / 2))
        var x = label.frame.maxX + 12
        let open = marking && canvas.tool != .none
        for (b, shown) in [(pen!, marking)] + inks.map({ ($0, open) }) + [(eraser!, open), (bin!, open)] {
            b.isHidden = !shown
            if shown { b.setFrameOrigin(NSPoint(x: x - 4, y: 3)); x += 28 }
        }
        answer.isHidden = !offering
        if offering { answer.setFrameOrigin(NSPoint(x: x, y: 4)); x = answer.frame.maxX + 5 }
        let size = NSSize(width: x + (marking ? 2 : 0), height: 30)
        // Window positions count down from the top of the main screen; panels count up from its bottom.
        let main = NSScreen.screens.first?.frame ?? .zero, found = place?()
        let r = found ?? CGRect(x: 0, y: 0, width: main.width, height: main.height)
        // Never outside the window, wherever it was dragged and however small the window has become.
        corner.x = min(max(corner.x, 8), max(r.width - size.width - 8, 8)); corner.y = min(max(corner.y, 8), max(r.height - size.height - 8, 8))
        panel.ignoresMouseEvents = !marking && !offering
        panel.setFrame(NSRect(x: r.maxX - size.width - corner.x, y: main.height - r.minY - corner.y - size.height, width: size.width, height: size.height), display: true)
        if marking, let found, inFront?() ?? true {
            sheet.setFrame(NSRect(x: found.minX, y: main.height - found.maxY, width: found.width, height: found.height), display: true)
            sheet.ignoresMouseEvents = canvas.tool == .none
            if !invisible, !sheet.isVisible { sheet.orderFrontRegardless(); panel.orderFrontRegardless() }
        } else { sheet.orderOut(nil) }
    }

    // MARK: Scripted checks

    /// Presses the real buttons and sends real mouse events to the sheet, without a mouse.
    func rehearse(_ what: String, to folder: URL) {
        func mouse(_ k: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(with: k, location: NSPoint(x: canvas.bounds.width * x, y: canvas.bounds.height * (1 - y)), modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func circle(_ x: Double, _ y: Double) {
            canvas.mouseDown(with: mouse(.leftMouseDown, x + 0.08, y))
            for i in 1...40 { let a = Double(i) / 40 * 2 * .pi; canvas.mouseDragged(with: mouse(.leftMouseDragged, x + 0.08 * cos(a), y + 0.08 * sin(a))) }
            canvas.mouseUp(with: mouse(.leftMouseUp, x + 0.08, y))
        }
        switch what {
        case "draw": pen.performClick(nil); circle(0.3, 0.4); inks[1].performClick(nil); circle(0.7, 0.6); Pictures.save(picture, to: folder.appendingPathComponent("pen.png"))
        case "erase": eraser.performClick(nil); canvas.mouseDown(with: mouse(.leftMouseDown, 0.78, 0.6)); canvas.mouseUp(with: mouse(.leftMouseUp, 0.78, 0.6))
        case "pen off": pen.performClick(nil)
        case "drag": let a = panel.frame.origin; box.onDrag?(NSPoint(x: -120, y: -60)); let b = panel.frame.origin; box.onDrop?(); Log.write("sign moved by \(Int(b.x - a.x)),\(Int(b.y - a.y))")
        default: break
        }
        Log.write("sheet \(sheet.ignoresMouseEvents ? "lets clicks through" : "takes the mouse"), \(canvas.strokes.count) strokes")
    }
}
