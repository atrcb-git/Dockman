import AppKit
import ConfigKit

/// One interactive icon in a Dock: detects click vs drag, shows a running dot,
/// and raises context-menu/drag callbacks. Used for app/file/folder/action items
/// and for synthetic running-apps-zone entries.
///
/// Geometry: the cell is the icon's square (longer along the bar while
/// magnified). The running dot sits outside it, `dotGap` past the icon on the
/// screen-edge side, inside the bar's margin, as in the macOS Dock, so it
/// costs no extra bar thickness.
public final class DockItemCell: NSView {
    /// Launch-bounce height as a fraction of the icon size.
    public static let bounceHeightRatio: CGFloat = 0.5

    public let item: DockItem
    /// Index in the Dock's `items` array, or nil for dynamic zone entries.
    public let modelIndex: Int?
    public var isRunning = false {
        didSet {
            dot.isHidden = !isRunning
            if isRunning { finishBouncing() }      // launched: land the current hop
        }
    }

    public var onActivate: (() -> Void)?
    public var onContextMenu: ((NSEvent) -> Void)?
    public var onBeginDrag: ((DockItemCell, NSEvent) -> Void)?

    /// When true the Dock drives the icon size via `setMagnification` on cursor
    /// movement. Off, icons stay still on hover, as in the macOS Dock.
    public var magnificationEnabled = false {
        didSet { if !magnificationEnabled { setMagnification(1) } }
    }

    private let iconView = IconLayerView()
    /// Name shown in the hover bubble (and to VoiceOver).
    public private(set) var displayName: String?
    private let dot = NSView()
    private var downPoint: NSPoint = .zero
    private var dragging = false
    public let iconSize: CGFloat
    public let edge: Appearance.Edge
    private var bounceStart: CFTimeInterval?
    private var lengthConstraint: NSLayoutConstraint!
    private var scale: CGFloat = 1
    private var trashTimer: Timer?
    deinit { trashTimer?.invalidate() }

    private var vertical: Bool { edge.isVertical }
    /// Distance from the icon's screen-edge side to the dot's center.
    public let dotGap: CGFloat
    /// Running-dot diameter, matched to the macOS Dock.
    static let dotSize: CGFloat = 4
    private var cross: CGFloat { iconSize }

    public init(item: DockItem, modelIndex: Int?, iconSize: CGFloat, edge: Appearance.Edge = .bottom,
                dotGap: CGFloat = 5) {
        self.item = item
        self.modelIndex = modelIndex
        self.iconSize = iconSize
        self.edge = edge
        self.dotGap = dotGap
        let cross = iconSize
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

        iconView.source = Self.image(for: item, size: iconSize)
        if item == .trash {
            // Follow the Trash filling and emptying, as the Dock's icon does.
            var wasFull = Trash.isFull
            trashTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let self, Trash.isFull != wasFull else { return }
                wasFull.toggle()
                iconView.source = Self.image(for: item, size: iconSize)
            }
        }
        iconView.wantsLayer = true
        iconView.layerUsesCoreImageFilters = true      // for the pressed-state darkening
        addSubview(iconView)

        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.75).cgColor
        dot.layer?.cornerRadius = Self.dotSize / 2
        dot.isHidden = true
        addSubview(dot)
        layoutContents(iconLength: iconSize, cellLength: iconSize)

        // The Dock shows this in its name bubble; no delayed system tooltip.
        displayName = item.label ?? (item.path.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") })
        setAccessibilityLabel(displayName)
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

    /// A scale about the icon's screen-edge side, so it grows away from the edge.
    private func edgeAnchoredScale(_ s: CGFloat) -> CATransform3D {
        guard let layer = iconView.layer else { return CATransform3DIdentity }
        let b = layer.bounds
        let pivot: CGPoint = switch edge {
        case .bottom: CGPoint(x: b.midX, y: b.minY)
        case .top:    CGPoint(x: b.midX, y: b.maxY)
        case .left:   CGPoint(x: b.minX, y: b.midY)
        case .right:  CGPoint(x: b.maxX, y: b.midY)
        }
        // Transforms apply about the anchor point; express the pivot relative to it.
        let ax = pivot.x - layer.anchorPoint.x * b.width
        let ay = pivot.y - layer.anchorPoint.y * b.height
        var t = CATransform3DMakeTranslation(-ax, -ay, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(ax, ay, 0))
    }

    /// A newly added icon (e.g. an app that just launched) grows in from its edge.
    public func animateIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = iconView.layer else { return }
        layoutSubtreeIfNeeded()
        let grow = CASpringAnimation(perceptualDuration: 0.35, bounce: 0.15)
        grow.keyPath = "transform"
        grow.fromValue = NSValue(caTransform3D: edgeAnchoredScale(0.2))
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.18
        layer.add(grow, forKey: "appear")
        layer.add(fade, forKey: "appearFade")
    }

    // MARK: Magnification

    /// Grow the icon to `iconSize * scale` and lengthen the cell by the same
    /// amount, so the stack pushes neighbours apart. The icon grows inward,
    /// away from the screen edge. Driven per frame by `DockContentView`.
    /// The icon's current rect (magnification included) in window coordinates.
    public var iconRectInWindow: NSRect { iconView.convert(iconView.bounds, to: nil) }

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
    private func layoutContents(iconLength size: CGFloat, cellLength: CGFloat) {
        let along = (cellLength - size) / 2
        let r = Self.dotSize / 2
        let d = dotGap + r                       // dot origin past the icon's edge side
        // Whole points, like the Dock: a dot on a half pixel turns into a blurry 5×5 smudge.
        let dotAlong = (cellLength / 2 - r).rounded(.down)
        let icon: NSRect
        let dotFrame: NSRect
        switch edge {
        case .bottom:   // edge below: dot under the icon, icon grows up
            icon = NSRect(x: along, y: 0, width: size, height: size)
            dotFrame = NSRect(x: dotAlong, y: -d, width: 2 * r, height: 2 * r)
        case .top:      // edge above: dot over the icon, icon grows down
            icon = NSRect(x: along, y: cross - size, width: size, height: size)
            dotFrame = NSRect(x: dotAlong, y: cross + dotGap - r, width: 2 * r, height: 2 * r)
        case .left:     // edge left: dot left of the icon, icon grows right
            icon = NSRect(x: 0, y: along, width: size, height: size)
            dotFrame = NSRect(x: -d, y: dotAlong, width: 2 * r, height: 2 * r)
        case .right:    // edge right: dot right of the icon, icon grows left
            icon = NSRect(x: cross - size, y: along, width: size, height: size)
            dotFrame = NSRect(x: cross + dotGap - r, y: dotAlong, width: 2 * r, height: 2 * r)
        }
        iconView.frame = icon
        dot.frame = dotFrame
    }

    // MARK: Launch bounce

    private static let bounceDuration: CFTimeInterval = 0.7

    /// One launch hop: rise decelerating, fall accelerating (like gravity), then
    /// a short rest on the bar before the next hop.
    private func makeBounce() -> CAKeyframeAnimation {
        let h = iconSize * Self.bounceHeightRatio
        let (key, sign): (String, CGFloat) = switch edge {
        case .bottom: ("transform.translation.y", 1)
        case .top:    ("transform.translation.y", -1)
        case .left:   ("transform.translation.x", 1)
        case .right:  ("transform.translation.x", -1)
        }
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = [0, sign * h, 0, 0]
        a.keyTimes = [0, 0.4, 0.82, 1]
        a.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.33, 0.66, 0.66, 1),   // quad ease-out
                             CAMediaTimingFunction(controlPoints: 0.33, 0, 0.66, 0.33),   // quad ease-in
                             CAMediaTimingFunction(name: .linear)]
        a.duration = Self.bounceDuration
        a.isAdditive = true
        return a
    }

    /// Bounce away from the screen edge until the app is running.
    public func startBouncing() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = iconView.layer, bounceStart == nil else { return }
        let a = makeBounce()
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil)
        a.beginTime = begin
        a.repeatCount = .infinity
        layer.add(a, forKey: "bounce")
        bounceStart = begin
    }

    /// Stop after the hop in progress lands, instead of snapping back mid-air.
    public func finishBouncing() {
        guard let layer = iconView.layer, let start = bounceStart,
              layer.animation(forKey: "bounce") != nil else { bounceStart = nil; return }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let a = makeBounce()
        a.beginTime = start                        // same phase as the running hop
        a.repeatCount = Float(ceil(max(now - start, 0.001) / Self.bounceDuration))
        layer.add(a, forKey: "bounce")
        bounceStart = nil
    }

    public func stopBouncing() { finishBouncing() }

    static func image(for item: DockItem, size: CGFloat) -> NSImage {
        let image: NSImage
        switch item {
        case .app(let path, _), .file(let path, _):
            image = NSWorkspace.shared.icon(forFile: path)
        case .folder(let path, _, _):
            image = NSWorkspace.shared.icon(forFile: path)
        case .trash:
            image = Trash.icon()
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

/// Shows an icon as layer contents rasterized at exactly the pixel size it
/// is on screen, as the Dock does. A single large bitmap shrunk by the GPU
/// looks soft at 1x: trilinear mipmaps blend in the next smaller level.
final class IconLayerView: NSView {
    var source: NSImage? { didSet { cache = [:]; needsDisplay = true } }
    private var cache: [Int: CGImage] = [:]
    private(set) var image: CGImage?

    override var wantsUpdateLayer: Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        cache = [:]; needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        let exact = Int(ceil(max(bounds.width, bounds.height) * scale))
        // While magnifying, round up to 8px steps (at most ~15% larger,
        // shrunk linearly) so a pass over the bar renders a handful of bitmaps.
        let rest = Int(ceil((source?.size.width ?? 0) * scale))
        let px = exact == rest ? exact : (exact + 7) / 8 * 8
        image = bitmap(px)
        layer.contents = image
        layer.contentsGravity = .resizeAspect
        layer.minificationFilter = .linear
        layer.magnificationFilter = .linear
    }

    private func bitmap(_ px: Int) -> CGImage? {
        guard px > 0, let source else { return nil }
        if let hit = cache[px] { return hit }
        guard let cg = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let ctx = NSGraphicsContext(cgContext: cg, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        // Drawing picks the icon representation best suited to this pixel size.
        source.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let img = cg.makeImage()
        cache[px] = img
        return img
    }

    /// Used by bitmap snapshots (the drag image), which don't read layer contents.
    override func draw(_ dirtyRect: NSRect) {
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: bounds)
    }
}
