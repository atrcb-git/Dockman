import AppKit
import ConfigKit

/// The app-name bubble the macOS Dock shows next to the hovered icon. It lives
/// in its own small click-through window so it can sit outside the Dock's
/// window bounds, beyond even a fully magnified icon.
final class DockNameLabel {
    private let panel: NSPanel
    private let text = NSTextField(labelWithString: "")
    private let background = NSVisualEffectView()
    /// Space between the icon's inward edge and the bubble.
    static let gap: CGFloat = 8

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none

        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        background.layer?.masksToBounds = true
        panel.contentView = background

        text.font = .systemFont(ofSize: 13)
        text.textColor = .labelColor
        text.alignment = .center
        background.addSubview(text)
    }

    /// Show `name` beside `iconRect` (screen coordinates), on the side away
    /// from the screen `edge`, kept within `screenFrame`.
    func show(_ name: String, beside iconRect: NSRect, edge: Appearance.Edge, screenFrame: NSRect) {
        if text.stringValue != name {
            text.stringValue = name
        }
        text.sizeToFit()
        let size = NSSize(width: ceil(text.frame.width) + 20, height: ceil(text.frame.height) + 8)
        text.frame = NSRect(x: 10, y: 4, width: size.width - 20, height: size.height - 8)
        let frame = Self.frame(size: size, beside: iconRect, edge: edge, screenFrame: screenFrame)
        panel.setFrame(frame, display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    deinit { panel.orderOut(nil) }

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
