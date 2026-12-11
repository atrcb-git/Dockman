import AppKit
import ConfigKit

/// The app-name bubble the macOS Dock shows next to the hovered icon: a solid
/// gray capsule with light text and a small tail pointing at the icon. It lives
/// in its own click-through window so it can sit outside the Dock's window
/// bounds, beyond even a fully magnified icon.
final class DockNameLabel {
    private let panel: NSPanel
    private let bubble = BubbleView()
    /// Space between the icon's inward edge and the tip of the tail.
    static let gap: CGFloat = 4

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.contentView = bubble
    }

    deinit { panel.orderOut(nil) }

    /// Show `name` beside `iconRect` (screen coordinates), on the side away
    /// from the screen `edge`, kept within `screenFrame`.
    func show(_ name: String, beside iconRect: NSRect, edge: Appearance.Edge, screenFrame: NSRect) {
        bubble.configure(text: name, edge: edge)
        let frame = Self.frame(size: bubble.fittingSize, beside: iconRect, edge: edge, screenFrame: screenFrame)
        // Keep the tail on the icon even when clamping slid the bubble sideways.
        let iconCenter = edge.isVertical ? iconRect.midY - frame.minY : iconRect.midX - frame.minX
        bubble.tailCenter = iconCenter
        panel.setFrame(frame, display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }

    /// Pure placement (unit-tested): centered on the icon along the bar, `gap`
    /// past its inward side, clamped inside the screen.
    static func frame(size: NSSize, beside icon: NSRect, edge: Appearance.Edge, screenFrame s: NSRect) -> NSRect {
        var origin: NSPoint
        switch edge {
        case .bottom: origin = NSPoint(x: icon.midX - size.width / 2, y: icon.maxY + gap)
        case .top:    origin = NSPoint(x: icon.midX - size.width / 2, y: icon.minY - gap - size.height)
        case .left:   origin = NSPoint(x: icon.maxX + gap, y: icon.midY - size.height / 2)
        case .right:  origin = NSPoint(x: icon.minX - gap - size.width, y: icon.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, s.minX), s.maxX - size.width)
        origin.y = min(max(origin.y, s.minY), s.maxY - size.height)
        return NSRect(origin: origin, size: size)
    }
}

/// Draws the capsule + tail. The tail points back toward the screen edge
/// (down for a bottom Dock, left for a left Dock, …).
private final class BubbleView: NSView {
    static let tailLength: CGFloat = 6
    static let tailWidth: CGFloat = 16
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let fill = NSColor(white: 0.35, alpha: 1)     // solid, like the Dock's
    private static let textColor = NSColor(white: 0.95, alpha: 1)

    private var text = ""
    private var edge: Appearance.Edge = .bottom
    /// Tail position along the bubble's length axis, in view coordinates.
    var tailCenter: CGFloat = 0 { didSet { needsDisplay = true } }

    private var textSize: NSSize {
        (text as NSString).size(withAttributes: [.font: Self.font])
    }
    private var bodySize: NSSize {
        NSSize(width: ceil(textSize.width) + 22, height: ceil(textSize.height) + 8)
    }

    override var fittingSize: NSSize {
        let b = bodySize
        return edge.isVertical ? NSSize(width: b.width + Self.tailLength, height: b.height)
                               : NSSize(width: b.width, height: b.height + Self.tailLength)
    }

    func configure(text: String, edge: Appearance.Edge) {
        guard text != self.text || edge != self.edge else { return }
        self.text = text
        self.edge = edge
        needsDisplay = true
    }

    /// The capsule's rect: the view minus the tail strip on the icon side.
    private var body: NSRect {
        let t = Self.tailLength
        switch edge {
        case .bottom: return NSRect(x: 0, y: t, width: bounds.width, height: bounds.height - t)
        case .top:    return NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - t)
        case .left:   return NSRect(x: t, y: 0, width: bounds.width - t, height: bounds.height)
        case .right:  return NSRect(x: 0, y: 0, width: bounds.width - t, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = body
        let path = NSBezierPath(roundedRect: b, xRadius: b.height * 0.4, yRadius: b.height * 0.4)
        let half = Self.tailWidth / 2
        let t = Self.tailLength
        // Keep the tail clear of the rounded corners.
        let span = edge.isVertical ? bounds.height : bounds.width
        let along = min(max(tailCenter, half + b.height * 0.4), span - half - b.height * 0.4)
        // Tail drawn in a local frame (x across the tail, y from the tip toward
        // the body), then mapped onto the edge it points at.
        let map: (CGFloat, CGFloat) -> NSPoint = { [edge, bounds] x, y in
            switch edge {
            case .bottom: return NSPoint(x: along + x, y: y)
            case .top:    return NSPoint(x: along + x, y: bounds.height - y)
            case .left:   return NSPoint(x: y, y: along + x)
            case .right:  return NSPoint(x: bounds.width - y, y: along + x)
            }
        }
        let tail = NSBezierPath()
        // Flares out of the body with concave curves and ends in a softly
        // rounded tip; the base sinks 2pt into the body so the fills overlap.
        tail.move(to: map(-half, t + 2))
        tail.line(to: map(-half, t))
        tail.curve(to: map(-1.6, 1.2), controlPoint1: map(-half * 0.45, t), controlPoint2: map(-3, 2.6))
        tail.curve(to: map(1.6, 1.2), controlPoint1: map(-0.6, -0.1), controlPoint2: map(0.6, -0.1))
        tail.curve(to: map(half, t), controlPoint1: map(3, 2.6), controlPoint2: map(half * 0.45, t))
        tail.line(to: map(half, t + 2))
        tail.close()
        Self.fill.setFill()
        path.fill()
        tail.fill()       // separate opaque fills: no winding seam where they meet

        let size = textSize
        let origin = NSPoint(x: b.midX - size.width / 2, y: b.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: [.font: Self.font, .foregroundColor: Self.textColor])
    }
}
