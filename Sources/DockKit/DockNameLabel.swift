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

/// The capsule + tail. The capsule is a layer with Apple's continuous
/// ("squircle") corners, the tail a shape layer that flares out of it, and
/// the text a label on top. The tail points back toward the screen edge
/// (down for a bottom Dock, left for a left Dock, …).
private final class BubbleView: NSView {
    static let tailLength: CGFloat = 7
    private static let font = NSFont.systemFont(ofSize: 13.5)
    private static let fill = NSColor(white: 0.35, alpha: 1).cgColor      // matches the Dock's bubble

    private let body = CALayer()
    private let tail = CAShapeLayer()
    private let label = NSTextField(labelWithString: "")
    private var edge: Appearance.Edge = .bottom
    /// Tail position along the bubble's length axis, in view coordinates.
    var tailCenter: CGFloat = 0 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        body.backgroundColor = Self.fill
        body.cornerCurve = .continuous
        tail.fillColor = Self.fill
        layer?.addSublayer(body)
        layer?.addSublayer(tail)
        label.font = Self.font
        label.textColor = NSColor(white: 0.93, alpha: 1)
        label.alignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var bodySize: NSSize {
        let t = label.intrinsicContentSize
        return NSSize(width: ceil(t.width) + 28, height: ceil(t.height) + 8)
    }

    override var fittingSize: NSSize {
        let b = bodySize
        return edge.isVertical ? NSSize(width: b.width + Self.tailLength, height: b.height)
                               : NSSize(width: b.width, height: b.height + Self.tailLength)
    }

    func configure(text: String, edge: Appearance.Edge) {
        label.stringValue = text
        self.edge = edge
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let t = Self.tailLength
        let b: NSRect = switch edge {
        case .bottom: NSRect(x: 0, y: t, width: bounds.width, height: bounds.height - t)
        case .top:    NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - t)
        case .left:   NSRect(x: t, y: 0, width: bounds.width - t, height: bounds.height)
        case .right:  NSRect(x: 0, y: 0, width: bounds.width - t, height: bounds.height)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.frame = b
        body.cornerRadius = b.height * 0.36      // rounded rect with continuous corners, like the Dock's
        tail.frame = bounds
        tail.path = tailPath(body: b)
        CATransaction.commit()
        // A few points of slack: NSTextField truncates at its exact intrinsic width.
        let size = label.intrinsicContentSize
        let w = ceil(size.width) + 4
        label.frame = NSRect(x: b.midX - w / 2, y: b.midY - size.height / 2, width: w, height: size.height)
    }

    /// Tail in a local frame (x across it, y from the tip toward the body),
    /// mapped onto the edge it points at: a soft flare where it leaves the
    /// body, straight tapering sides, and a blunt rounded tip.
    private func tailPath(body b: NSRect) -> CGPath {
        let t = Self.tailLength
        let span = edge.isVertical ? bounds.height : bounds.width
        let margin = b.height * 0.36 + 12
        let along = min(max(tailCenter, margin), span - margin)
        let map: (CGFloat, CGFloat) -> CGPoint = { [edge, bounds] x, y in
            switch edge {
            case .bottom: return CGPoint(x: along + x, y: y)
            case .top:    return CGPoint(x: along + x, y: bounds.height - y)
            case .left:   return CGPoint(x: y, y: along + x)
            case .right:  return CGPoint(x: bounds.width - y, y: along + x)
            }
        }
        let p = CGMutablePath()
        p.move(to: map(-12, t + 2))
        p.addLine(to: map(-12, t))
        p.addQuadCurve(to: map(-7.5, t - 1.5), control: map(-9, t))
        p.addLine(to: map(-1.3, 0.8))
        p.addQuadCurve(to: map(1.3, 0.8), control: map(0, -0.3))
        p.addLine(to: map(7.5, t - 1.5))
        p.addQuadCurve(to: map(12, t), control: map(9, t))
        p.addLine(to: map(12, t + 2))
        p.closeSubpath()
        return p
    }
}
