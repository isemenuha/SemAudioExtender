import AppKit

enum MenuBarIcon {
    case idle, active, attention

    var image: NSImage {
        switch self {
        case .idle: Self.idleImage
        case .active: Self.activeImage
        case .attention: Self.attentionImage
        }
    }

    private static let idleImage = draw(.idle)
    private static let activeImage = draw(.active)
    private static let attentionImage = draw(.attention)

    private static func draw(_ state: Self) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let trace = NSBezierPath()
            trace.lineWidth = 1.45
            trace.lineCapStyle = .round
            trace.lineJoinStyle = .round

            let split = NSPoint(x: 11.5, y: 8)
            trace.move(to: NSPoint(x: 1.5, y: 8))
            trace.line(to: NSPoint(x: 4, y: 8))
            trace.line(to: NSPoint(x: 6, y: 12))
            trace.line(to: NSPoint(x: 8, y: 4))
            trace.line(to: NSPoint(x: 10, y: 8))
            trace.line(to: split)

            for level: CGFloat in [4.25, 11.75] {
                trace.move(to: split)
                trace.curve(to: NSPoint(x: 15.75, y: level),
                            controlPoint1: NSPoint(x: 13.75, y: 8),
                            controlPoint2: NSPoint(x: 13.5, y: level))
            }
            trace.stroke()

            if state == .attention {
                let mark = NSBezierPath()
                mark.lineWidth = 1.45
                mark.lineCapStyle = .round
                mark.move(to: NSPoint(x: 18.25, y: 11.3))
                mark.line(to: NSPoint(x: 18.25, y: 7.65))
                mark.stroke()
                NSBezierPath(ovalIn: NSRect(x: 17.5, y: 4.7, width: 1.5, height: 1.5)).fill()
            } else {
                for level: CGFloat in [4.25, 11.75] {
                    let terminal = NSBezierPath(ovalIn: NSRect(x: 15.75, y: level - 1.25, width: 2.5, height: 2.5))
                    terminal.lineWidth = 1.1
                    if state == .active { terminal.fill() }
                    else { terminal.stroke() }
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SemAudioExtender"
        return image
    }
}
