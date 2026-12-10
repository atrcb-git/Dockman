import AppKit
import ConfigKit

/// One interactive icon in a Dock: detects click vs drag, shows a running dot,
/// and raises context-menu/drag callbacks. Used for app/file/folder/action items
/// and for synthetic running-apps-zone entries.
///
/// Geometry: along the bar the cell is `iconSize` long (more while magnified);
/// across it, `iconSize + dotZone`, with the dot zone on the screen-edge side so
/// the running dot sits between the icon and the edge the Dock is attached to,
/// as in the macOS Dock.
public final class DockItemCell: NSView {
    /// Extra room on the screen-edge side of the icon for the running-indicator dot.
    public static let dotZone: CGFloat = 10
    /// Launch-bounce height as a fraction of the icon size.
    public static let bounceHeightRatio: CGFloat = 0.5

    public let item: DockItem
    /// Index in the Dock's `items` array, or nil for dynamic zone entries.
    public let modelIndex: Int?
    public var isRunning = false { didSet { dot.isHidden = !isRunning } }

    public var onActivate: (() -> Void)?
    public var onContextMenu: ((NSEvent) -> Void)?
    public var onBeginDrag: ((DockItemCell, NSEvent) -> Void)?

    /// When true the Dock drives the icon size via `setMagnification` on cursor
    /// movement, so the cell's own hover-grow stands down to avoid fighting it.
    public var magnificationEnabled = false { didSet { if !magnificationEnabled { setMagnification(1) } } }

    private let iconView = NSImageView()
    private let dot = NSView()
    private var downPoint: NSPoint = .zero
    private var dragging = false
    private let iconSize: CGFloat
    private let edge: Appearance.Edge
    private var tracking: NSTrackingArea?
    private var lengthConstraint: NSLayoutConstraint!
    private var scale: CGFloat = 1

    private var vertical: Bool { edge.isVertical }
    private var cross: CGFloat { iconSize + Self.dotZone }

    public init(item: DockItem, modelIndex: Int?, iconSize: CGFloat, edge: Appearance.Edge = .bottom) {
        self.item = item
        self.modelIndex = modelIndex
        self.iconSize = iconSize
        self.edge = edge
        let cross = iconSize + Self.dotZone
        let vertical = edge.isVertical
        super.init(frame: NSRect(x: 0, y: 0, width: vertical ? cross : iconSize, height: vertical ? iconSize : cross))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        if vertical {
            widthAnchor.constraint(equalToConstant: cross).isActive = true
            lengthConstraint = heightAnchor.constraint(equalToConstant: iconSize)
        } else {
            heightAnchor.constraint(equalToConstant: cross).isActive = true
            lengthConstraint = widthAnchor.constraint(equalToConstant: iconSize)
        }
        lengthConstraint.isActive = true

        iconView.image = Self.image(for: item, size: iconSize)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layerUsesCoreImageFilters = true      // for the pressed-state darkening
        addSubview(iconView)

        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.7).cgColor
        dot.layer?.cornerRadius = 2.5
        dot.isHidden = true
        addSubview(dot)
        layoutContents(iconLength: iconSize, cellLength: iconSize)

        toolTip = item.label ?? (item.path.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") })
        setAccessibilityLabel(toolTip)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
        setPressed(true)
    }
    public override func mouseDragged(with event: NSEvent) {
        guard item.isUserManaged, modelIndex != nil, !dragging else { return }
        let dx = event.locationInWindow.x - downPoint.x
        let dy = event.locationInWindow.y - downPoint.y
        if (dx * dx + dy * dy) > 36 {
            dragging = true
            setPressed(false)
            onBeginDrag?(self, event)
        }
    }
    public override func mouseUp(with event: NSEvent) {
        setPressed(false)
        if !dragging { onActivate?() }
    }
    public override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(event)
    }

    /// The Dock darkens an icon while it is held down.
    private func setPressed(_ pressed: Bool) {
        iconView.contentFilters = pressed
            ? [CIFilter(name: "CIColorControls", parameters: [kCIInputBrightnessKey: -0.3])].compactMap { $0 }
            : []
    }

    // MARK: Hover feedback (magnification off)

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    public override func mouseEntered(with event: NSEvent) { if !magnificationEnabled { setHovered(true) } }
    public override func mouseExited(with event: NSEvent) { if !magnificationEnabled { setHovered(false) } }

    private func setHovered(_ hovered: Bool) {
        let size = hovered ? iconSize * 1.18 : iconSize
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layoutContents(iconLength: size, cellLength: iconSize)     // respect Reduce Motion
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                layoutContents(iconLength: size, cellLength: iconSize, animated: true)
            }
        }
    }

    // MARK: Magnification

    /// Grow the icon to `iconSize * scale` and lengthen the cell by the same
    /// amount, so the stack pushes neighbours apart. The icon grows inward,
    /// away from the screen edge. Driven per frame by `DockContentView`.
    public func setMagnification(_ newScale: CGFloat) {
        let s = max(1, newScale)
        guard s != scale || lengthConstraint.constant != iconSize * s else { return }
        scale = s
        let length = iconSize * s
        lengthConstraint.constant = length
        layoutContents(iconLength: length, cellLength: length)
    }

    /// Place the icon and dot. `iconLength` is the icon's side; `cellLength`
    /// the cell's length along the bar (the icon is centered along it).
    private func layoutContents(iconLength size: CGFloat, cellLength: CGFloat, animated: Bool = false) {
        let along = (cellLength - size) / 2
        let dz = Self.dotZone
        let icon: NSRect
        let dotFrame: NSRect
        switch edge {
        case .bottom:   // edge below: dot under the icon, icon grows up
            icon = NSRect(x: along, y: dz, width: size, height: size)
            dotFrame = NSRect(x: cellLength / 2 - 2.5, y: 1, width: 5, height: 5)
        case .top:      // edge above: dot over the icon, icon grows down
            icon = NSRect(x: along, y: cross - dz - size, width: size, height: size)
            dotFrame = NSRect(x: cellLength / 2 - 2.5, y: cross - 6, width: 5, height: 5)
        case .left:     // edge left: dot left of the icon, icon grows right
            icon = NSRect(x: dz, y: along, width: size, height: size)
            dotFrame = NSRect(x: 1, y: cellLength / 2 - 2.5, width: 5, height: 5)
        case .right:    // edge right: dot right of the icon, icon grows left
            icon = NSRect(x: cross - dz - size, y: along, width: size, height: size)
            dotFrame = NSRect(x: cross - 6, y: cellLength / 2 - 2.5, width: 5, height: 5)
        }
        if animated { iconView.animator().frame = icon } else { iconView.frame = icon }
        dot.frame = dotFrame
    }

    // MARK: Launch bounce

    /// Bounce away from the screen edge until stopped, like a launching app.
    public func startBouncing() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = iconView.layer, layer.animation(forKey: "bounce") == nil else { return }
        let h = iconSize * Self.bounceHeightRatio
        let (key, sign): (String, CGFloat) = switch edge {
        case .bottom: ("transform.translation.y", 1)
        case .top:    ("transform.translation.y", -1)
        case .left:   ("transform.translation.x", 1)
        case .right:  ("transform.translation.x", -1)
        }
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = [0, sign * h, 0]
        a.keyTimes = [0, 0.5, 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        a.duration = 0.6
        a.repeatCount = .infinity
        a.isAdditive = true
        layer.add(a, forKey: "bounce")
    }

    public func stopBouncing() {
        iconView.layer?.removeAnimation(forKey: "bounce")
    }

    static func image(for item: DockItem, size: CGFloat) -> NSImage {
        let image: NSImage
        switch item {
        case .app(let path, _), .file(let path, _):
            image = NSWorkspace.shared.icon(forFile: path)
        case .folder(let path, _, _):
            image = NSWorkspace.shared.icon(forFile: path)
        case .action(let action):
            image = NSImage(systemSymbolName: action.symbol ?? "bolt.circle.fill",
                            accessibilityDescription: action.label)
                ?? NSImage(systemSymbolName: "bolt.circle.fill", accessibilityDescription: nil)!
        default:
            image = NSImage(systemSymbolName: "questionmark.square", accessibilityDescription: nil)!
        }
        image.size = NSSize(width: size, height: size)
        return image
    }
}
