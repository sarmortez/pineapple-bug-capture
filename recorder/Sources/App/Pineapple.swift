import AppKit

/// The menu bar's pineapple. The shape tells the state, not only the colour: an empty outline is off, a dot is
/// waiting, two bars are a pause, a filled one is recording.
enum Pineapple {
    static func image(_ look: String) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 18), flipped: false) { _ in
            let ink: NSColor = look == "recording" ? .systemRed : look == "off" ? .systemGray.withAlphaComponent(0.7) : .systemGray
            ink.set()
            for (tip, side) in [(NSPoint(x: 8, y: 17.8), 1.7), (NSPoint(x: 3.2, y: 16), 1.5), (NSPoint(x: 12.8, y: 16), 1.5)] {
                let leaf = NSBezierPath(), foot = NSPoint(x: 8, y: 10.8)
                leaf.move(to: foot)
                leaf.curve(to: tip, controlPoint1: NSPoint(x: foot.x - side, y: 13), controlPoint2: NSPoint(x: tip.x - side * 0.6, y: 15.5))
                leaf.curve(to: foot, controlPoint1: NSPoint(x: tip.x + side * 0.6, y: 15.5), controlPoint2: NSPoint(x: foot.x + side, y: 13))
                leaf.fill()
            }
            let body = NSBezierPath(ovalIn: NSRect(x: 3, y: 0.8, width: 10, height: 11))
            if look == "recording" { body.fill(); NSColor.white.set() } else { body.lineWidth = 1.4; body.stroke() }
            switch look {
            case "recording", "waiting": NSBezierPath(ovalIn: NSRect(x: 6, y: 4.3, width: 4, height: 4)).fill()
            case "paused": for x in [5.9, 8.7] { NSBezierPath(rect: NSRect(x: x, y: 4, width: 1.5, height: 4.6)).fill() }
            default: break
            }
            return true
        }
    }
}
