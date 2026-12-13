import AppKit
import ConfigKit

/// Renders a Dock's items as a row of cells over a frosted background, with running
/// indicators, a dynamic running-apps zone, folder-stack popovers, drag-and-drop
/// (reorder + drop-from-Finder), and per-item context menus (docs/04 §4).
public final class DockContentView: NSView {
    /// app/file/zone-app item activated.
    public var onActivateItem: ((DockItem) -> Void)?
    /// an action item fired.
    public var onRunAction: ((DockAction) -> Void)?
    /// items changed via add/remove/reorder — persist upstream.
    public var onItemsChanged: (([DockItem]) -> Void)?

    /// Space between icons: 2pt, so 45pt icons sit 47pt apart as in the macOS Dock.
    static let gap: CGFloat = 2
    static let internalType = NSPasteboard.PasteboardType("xyz.waqas.dockman.itemindex")

    private let contentHolder = NSView()
    private let stack = NSStackView()
    private var styleWrapper: NSView?
    private var items: [DockItem] = []
    private var iconSize: CGFloat = 52
    private var padding: CGFloat = CGFloat(Appearance.defaultPadding)
    private var vertical = false
    private var edge: Appearance.Edge = .bottom
    private var magnify = false
    private var magnifyScale: CGFloat = CGFloat(Appearance.defaultMagnificationScale)
    private var folderPopover: NSPopover?
    private var magnifyTracking: NSTrackingArea?
    /// Stack centering along the bar; its constant shifts the row while magnified.
    private var stackAlongConstraint: NSLayoutConstraint?
    private var stackCrossConstraint: NSLayoutConstraint?
    /// The background slab tracks the row's length (so it widens as icons spread).
    private var slabLead: NSLayoutConstraint?
    private var slabTrail: NSLayoutConstraint?
    private var slabMin: NSLayoutConstraint?
    /// Magnification easing: `level` chases `target` (0 = rest, 1 = full) per frame.
    private var magnifyLevel: CGFloat = 0
    private var magnifyTarget: CGFloat = 0
    private var lastCursor: NSPoint?
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// Apps clicked while not running, bouncing until they launch (or time out).
    private var bouncing: [String: Date] = [:]
    /// Views from the previous build, reused when their item is unchanged so an
    /// app launching elsewhere doesn't reload every icon (and cut a bounce short).
    private var cellPool: [DockItemCell] = []
    private var gapPool: [DockGapCell] = []
    /// The dock a drag started in, so another dock can take its item.
    private static weak var dragSource: DockContentView?
    private var dragIndex: Int?
    private var zoneDivider: (view: NSView, vertical: Bool, iconSize: CGFloat)?
    private var hasBuiltOnce = false
    /// App-name bubble for the hovered icon, and the last cursor point that drove it.
    private lazy var nameLabel = DockNameLabel()
    private var hoverPoint: NSPoint?
    private static let bounceTimeout: TimeInterval = 10
    /// Bar-region pins for `contentHolder`, rebuilt when edge/headroom change.
    private var holderConstraints: [NSLayoutConstraint] = []

    // Track applied appearance so we only rebuild the background when it changes.
    private var appliedStyle: Appearance.Style?
    private var appliedTint: String?
    private var appliedReduceTransparency = false
    private var appliedEdge: Appearance.Edge?
    private var appliedMagnify: Bool?
    private var appliedMagnifyScale: CGFloat?
    private var appliedIconSize: CGFloat?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        wantsLayer = true
        stack.orientation = .horizontal
        stack.spacing = Self.gap
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        // contentHolder lives directly on `self` (a sibling above the background
        // slab) so magnified icons can overflow the bar into the headroom without
        // being clipped by the slab's rounded-corner mask.
        contentHolder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentHolder)
        contentHolder.addSubview(stack)
        pinStack()
        pinToBarRegion(contentHolder, headroom: 0)
        registerForDraggedTypes([.fileURL, Self.internalType])
    }

    /// Pin `view` to the bar sub-region of `self`: full length along the bar,
    /// `barThickness == self.thickness - headroom` against the screen-edge side,
    /// leaving `headroom` of transparent space on the inward side for magnified
    /// icons to grow into. headroom == 0 ⇒ fills the whole view (the non-magnified
    /// layout, byte-identical to before).
    private func pinToBarRegion(_ view: NSView, headroom: CGFloat) {
        let isHolder = (view === contentHolder)
        if isHolder { NSLayoutConstraint.deactivate(holderConstraints) }
        let c: [NSLayoutConstraint]
        switch edge {
        case .bottom:
            c = [view.leadingAnchor.constraint(equalTo: leadingAnchor),
                 view.trailingAnchor.constraint(equalTo: trailingAnchor),
                 view.bottomAnchor.constraint(equalTo: bottomAnchor),
                 view.topAnchor.constraint(equalTo: topAnchor, constant: headroom)]
        case .top:
            c = [view.leadingAnchor.constraint(equalTo: leadingAnchor),
                 view.trailingAnchor.constraint(equalTo: trailingAnchor),
                 view.topAnchor.constraint(equalTo: topAnchor),
                 view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -headroom)]
        case .left:
            c = [view.topAnchor.constraint(equalTo: topAnchor),
                 view.bottomAnchor.constraint(equalTo: bottomAnchor),
                 view.leadingAnchor.constraint(equalTo: leadingAnchor),
                 view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -headroom)]
        case .right:
            c = [view.topAnchor.constraint(equalTo: topAnchor),
                 view.bottomAnchor.constraint(equalTo: bottomAnchor),
                 view.trailingAnchor.constraint(equalTo: trailingAnchor),
                 view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: headroom)]
        }
        NSLayoutConstraint.activate(c)
        if isHolder { holderConstraints = c }
    }

    // MARK: - Background style

    private func applyStyle(_ style: Appearance.Style, tintHex: String?, headroom: CGFloat) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        // Reduced-transparency: substitute translucent styles with a solid slab.
        let effective: Appearance.Style = (reduce && (style == .liquidGlass || style == .classic)) ? .solid : style

        styleWrapper?.removeFromSuperview()

        let tint = tintHex.flatMap { NSColor(hex: $0) }
        let radius = slabRadius
        // Background-only slab. The icons live in `contentHolder`, a sibling
        // *above* this wrapper, so the wrapper's rounded-corner clipping never
        // touches a magnified icon that has grown past the bar.
        let wrapper: NSView

        switch effective {
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular            // the Dock's own glass
                glass.cornerRadius = radius
                glass.tintColor = tint
                // Decorative slab; icons sit on top. Its thin bright rim is the
                // edge highlight the Dock's glass has.
                let rim = NSView()
                rim.wantsLayer = true
                rim.layer?.borderWidth = 1
                rim.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
                rim.layer?.cornerRadius = radius
                rim.layer?.cornerCurve = .continuous
                glass.contentView = rim
                wrapper = glass
            } else {
                wrapper = makeVisualEffect(radius: radius)
            }
        case .classic:
            wrapper = makeVisualEffect(radius: radius)
        case .solid:
            let v = NSView(); v.wantsLayer = true
            v.layer?.backgroundColor = (tint ?? .windowBackgroundColor).withAlphaComponent(0.96).cgColor
            v.layer?.cornerRadius = radius
            v.layer?.masksToBounds = true
            wrapper = v
        case .minimal:
            wrapper = NSView()
        }

        wrapper.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wrapper, positioned: .below, relativeTo: contentHolder)
        pinSlab(wrapper, headroom: headroom)
        pinToBarRegion(contentHolder, headroom: headroom)
        styleWrapper = wrapper
        appliedStyle = style
        appliedTint = tintHex
        appliedReduceTransparency = reduce
        appliedEdge = edge
        appliedMagnify = magnify
        appliedMagnifyScale = magnifyScale
        appliedIconSize = iconSize
    }

    /// Center the row in `contentHolder`; the along-axis constraint is the one
    /// magnification shifts.
    private func pinStack() {
        NSLayoutConstraint.deactivate([stackAlongConstraint, stackCrossConstraint].compactMap { $0 })
        let x = stack.centerXAnchor.constraint(equalTo: contentHolder.centerXAnchor)
        let y = stack.centerYAnchor.constraint(equalTo: contentHolder.centerYAnchor)
        NSLayoutConstraint.activate([x, y])
        stackAlongConstraint = vertical ? y : x
        stackCrossConstraint = vertical ? x : y
    }

    /// Background slab: across the bar it fills the bar region (like the
    /// content); along it, it hugs the row plus end padding, so it grows and
    /// shrinks with the spreading icons instead of filling the whole window.
    private func pinSlab(_ view: NSView, headroom: CGFloat) {
        var c: [NSLayoutConstraint]
        switch edge {
        case .bottom: c = [view.bottomAnchor.constraint(equalTo: bottomAnchor),
                           view.topAnchor.constraint(equalTo: topAnchor, constant: headroom)]
        case .top:    c = [view.topAnchor.constraint(equalTo: topAnchor),
                           view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -headroom)]
        case .left:   c = [view.leadingAnchor.constraint(equalTo: leadingAnchor),
                           view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -headroom)]
        case .right:  c = [view.trailingAnchor.constraint(equalTo: trailingAnchor),
                           view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: headroom)]
        }
        let lead, trail, center, minLen: NSLayoutConstraint
        if vertical {
            lead = view.topAnchor.constraint(equalTo: stack.topAnchor, constant: -lengthPad)
            trail = view.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: lengthPad)
            center = view.centerYAnchor.constraint(equalTo: stack.centerYAnchor)
            minLen = view.heightAnchor.constraint(greaterThanOrEqualToConstant: iconSize + lengthPad * 2)
        } else {
            lead = view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: -lengthPad)
            trail = view.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: lengthPad)
            center = view.centerXAnchor.constraint(equalTo: stack.centerXAnchor)
            minLen = view.widthAnchor.constraint(greaterThanOrEqualToConstant: iconSize + lengthPad * 2)
        }
        // An empty row is shorter than the minimum; let the hug yield to it.
        lead.priority = .defaultHigh
        trail.priority = .defaultHigh
        c += [lead, trail, center, minLen]
        NSLayoutConstraint.activate(c)
        slabLead = lead; slabTrail = trail; slabMin = minLen
    }

    /// Cross-axis room above the bar: enough for the peak magnified icon and
    /// for the launch bounce, whichever is taller.
    private var headroom: CGFloat {
        // Whole points, so the bar lands on the pixel grid at its exact thickness.
        ceil(max(Magnifier.headroom(iconSize: iconSize, enabled: magnify, maxScale: magnifyScale),
                 iconSize * DockItemCell.bounceHeightRatio))
    }

    /// Bar corner radius: 28% of the bar's thickness, measured against the
    /// macOS Dock (45pt icons → 16pt continuous corners).
    private var slabRadius: CGFloat { ((iconSize + padding * 2) * 0.28).rounded() }

    /// Re-apply the radius when only icon size or margin changed.
    private func updateSlabRadius() {
        let r = slabRadius
        if #available(macOS 26.0, *), let glass = styleWrapper as? NSGlassEffectView {
            glass.cornerRadius = r
            glass.contentView?.layer?.cornerRadius = r
        } else {
            styleWrapper?.layer?.cornerRadius = r
        }
    }

    private func makeVisualEffect(radius: CGFloat) -> NSVisualEffectView {
        let e = NSVisualEffectView()
        e.material = .hudWindow
        e.blendingMode = .behindWindow
        e.state = .active
        e.wantsLayer = true
        e.layer?.cornerRadius = radius
        e.layer?.masksToBounds = true
        return e
    }

    public func configure(items: [DockItem], iconSize: CGFloat, running: [RunningAppInfo],
                          vertical: Bool = false, maxLength: CGFloat = .greatestFiniteMagnitude,
                          style: Appearance.Style = .classic, tintHex: String? = nil,
                          edge: Appearance.Edge = .bottom, magnify: Bool = false,
                          magnifyScale: CGFloat = CGFloat(Appearance.defaultMagnificationScale),
                          padding: CGFloat = CGFloat(Appearance.defaultPadding)) {
        let orientationChanged = vertical != self.vertical
        self.items = items
        self.iconSize = iconSize
        self.vertical = vertical
        self.edge = edge
        self.magnify = magnify
        self.magnifyScale = magnifyScale
        self.padding = padding

        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if orientationChanged { pinStack() }
        if style != appliedStyle || tintHex != appliedTint || reduce != appliedReduceTransparency
            || edge != appliedEdge || magnify != appliedMagnify || magnifyScale != appliedMagnifyScale
            || iconSize != appliedIconSize || orientationChanged {
            applyStyle(style, tintHex: tintHex, headroom: headroom)
        }
        slabLead?.constant = -lengthPad
        slabTrail?.constant = lengthPad
        slabMin?.constant = iconSize + lengthPad * 2
        updateSlabRadius()
        if !magnify { stopMagnifying() }
        updateTrackingAreas()   // install/tear down the cursor-move area as magnify toggles

        stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = vertical ? .centerX : .centerY
        cellPool = stack.arrangedSubviews.compactMap { $0 as? DockItemCell }
        gapPool = stack.arrangedSubviews.compactMap { $0 as? DockGapCell }
        var next: [NSView] = []

        let runningPaths = Set(running.compactMap { $0.bundlePath })
        let pinnedPaths = Set(items.compactMap { $0.appPath })

        // Budget so the Dock never grows past its display (docs/05 R-7). Pinned items
        // always show; the dynamic running-apps zone fills whatever room is left.
        let budget = maxLength.isFinite ? maxLength - lengthPad * 2 : .greatestFiniteMagnitude
        let separatorLen = DockGapCell.separatorLength
        // A cell is iconSize wide but iconSize+10 tall (the running-indicator dot), so
        // its length along the stack axis differs between orientations.
        let cellLen = iconSize
        var used: CGFloat = 0
        func wouldFit(_ length: CGFloat) -> Bool {
            used + (used > 0 ? Self.gap : 0) + length <= budget
        }
        func consume(_ length: CGFloat) { used += (used > 0 ? Self.gap : 0) + length }

        for (index, item) in items.enumerated() {
            switch item {
            case .app, .file, .folder, .action, .trash:
                next.append(makeCell(item: item, modelIndex: index, running: runningPaths))
                consume(cellLen)
            case .separator:
                next.append(makeGapCell(item: item, modelIndex: index, length: separatorLen))
                consume(separatorLen)
            case .spacer(let points):
                next.append(makeGapCell(item: item, modelIndex: index, length: CGFloat(points)))
                consume(CGFloat(points))
            case .runningAppsZone:
                let zoneApps = RunningZone.apps(running: running, pinnedAppPaths: pinnedPaths)
                if (!pinnedPaths.isEmpty || !zoneApps.isEmpty), wouldFit(separatorLen) {
                    next.append(makeZoneDivider()); consume(separatorLen)
                }
                for app in zoneApps {
                    guard let path = app.bundlePath else { continue }
                    guard wouldFit(cellLen) else { break }   // stop when out of room
                    let synthetic = DockItem.app(bundlePath: path, label: app.name)
                    let cell = makeCell(item: synthetic, modelIndex: nil, running: runningPaths)
                    cell.isRunning = true
                    next.append(cell)
                    consume(cellLen)
                }
            }
        }

        // Only touch the stack when the row actually changed; otherwise the
        // existing views (and any running animations) stay exactly as they are.
        let current = stack.arrangedSubviews
        if current.count != next.count || zip(current, next).contains(where: { $0 !== $1 }) {
            let fresh = Set(next.map(ObjectIdentifier.init)).subtracting(current.map(ObjectIdentifier.init))
            current.forEach { $0.removeFromSuperview() }
            next.forEach { stack.addArrangedSubview($0) }
            if hasBuiltOnce {     // newcomers (e.g. a just-launched app) grow in
                for case let cell as DockItemCell in next where fresh.contains(ObjectIdentifier(cell)) {
                    cell.animateIn()
                }
            }
        }
        cellPool = []; gapPool = []
        hasBuiltOnce = true

        // Launching apps keep bouncing across rebuilds until they show up as running.
        let now = Date()
        bouncing = bouncing.filter { path, started in
            !runningPaths.contains(path) && now.timeIntervalSince(started) < Self.bounceTimeout
        }
        for case let cell as DockItemCell in stack.arrangedSubviews {
            if let path = cell.item.appPath, bouncing[path] != nil { cell.startBouncing() }
        }
        // Rebuilt cells start at rest; re-apply the current magnification.
        if magnify, magnifyLevel > 0 { applyMagnification() }
        if hoverPoint != nil { layoutSubtreeIfNeeded(); updateNameLabel() }
    }

    /// Margin at the bar's two ends (along its length): 2pt less than the
    /// cross-axis margin, as measured on the macOS Dock (4pt at a 6pt margin).
    private var lengthPad: CGFloat { max(padding - 2, 0) }

    /// The running dot's center sits 1pt past the icon's screen-side edge, as
    /// in the macOS Dock (the icon's own transparent margin keeps it clear).
    private var dotGap: CGFloat { 1 }

    public func fittingSize() -> NSSize {
        stack.layoutSubtreeIfNeeded()
        let inner = stack.fittingSize
        let lengthMin = iconSize + lengthPad * 2
        let crossMin = iconSize + padding * 2
        var size = vertical
            ? NSSize(width: max(inner.width + padding * 2, crossMin),
                     height: max(inner.height + lengthPad * 2, lengthMin))
            : NSSize(width: max(inner.width + lengthPad * 2, lengthMin),
                     height: max(inner.height + padding * 2, crossMin))
        // Reserve room on the cross axis so the peak magnified icon clears the bar.
        if vertical { size.width += headroom } else { size.height += headroom }
        // Transparent room at both ends for icons spreading apart.
        let reserve = Magnifier.spreadReserve(iconSize: iconSize, enabled: magnify, maxScale: magnifyScale) * 2
        if vertical { size.height += reserve } else { size.width += reserve }
        return size
    }

    // MARK: - Magnification

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let magnifyTracking { removeTrackingArea(magnifyTracking) }
        // Always tracked (name bubble); .activeAlways + .mouseMoved so the
        // non-activating Dock panel still gets moves while another app is key.
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        magnifyTracking = area
    }

    public override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoverPoint = p
        updateNameLabel()
        guard magnify else { return }
        if isInMagnifyZone(p) {
            lastCursor = p
            setMagnifyTarget(1)
            applyMagnification()      // follow the cursor immediately; easing only scales the level
        } else {
            setMagnifyTarget(0)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        nameLabel.hide()
        guard magnify else { return }
        setMagnifyTarget(0)
    }

    /// Show the hovered icon's name beside it, or hide the bubble.
    private func updateNameLabel() {
        guard let p = hoverPoint, let window, let screen = window.screen,
              let cell = stack.arrangedSubviews.lazy.compactMap({ $0 as? DockItemCell }).first(where: {
                  let r = $0.convert($0.bounds, to: self).union(self.convert($0.iconRectInWindow, from: nil))
                  return r.contains(p)
              }),
              let name = cell.displayName, !name.isEmpty else {
            nameLabel.hide()
            return
        }
        nameLabel.show(name, beside: window.convertToScreen(cell.iconRectInWindow),
                       edge: edge, screenFrame: screen.frame)
    }

    /// The bar itself plus the space the magnified icons occupy above it.
    /// The transparent spread reserve at the ends does not count.
    private func isInMagnifyZone(_ p: NSPoint) -> Bool {
        guard let slab = styleWrapper?.frame else { return false }
        return vertical ? (p.y >= slab.minY && p.y <= slab.maxY)
                        : (p.x >= slab.minX && p.x <= slab.maxX)
    }

    private func setMagnifyTarget(_ target: CGFloat) {
        magnifyTarget = target
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            magnifyLevel = target         // Reduce Motion: no easing
            applyMagnification()
            return
        }
        guard magnifyLevel != target, displayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(stepMagnification(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = CACurrentMediaTime()
    }

    /// One display frame of easing. Grows quickly on entry and settles a little
    /// slower on exit, like the Dock.
    @objc private func stepMagnification(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        let tau: CGFloat = magnifyTarget > magnifyLevel ? 0.045 : 0.07
        magnifyLevel += (magnifyTarget - magnifyLevel) * (1 - exp(-CGFloat(dt) / tau))
        if abs(magnifyTarget - magnifyLevel) < 0.003 {
            magnifyLevel = magnifyTarget
            link.invalidate()
            displayLink = nil
        }
        applyMagnification()
    }

    private func stopMagnifying() {
        displayLink?.invalidate()
        displayLink = nil
        magnifyLevel = 0
        magnifyTarget = 0
        lastCursor = nil
        stackAlongConstraint?.constant = 0
    }

    /// Size every icon from the cursor's position in the *rest* layout, then
    /// shift the row so the point under the cursor stays fixed while the icons
    /// on either side push outward.
    private func applyMagnification() {
        guard let cursor = lastCursor else { return }
        let views = stack.arrangedSubviews
        guard !views.isEmpty else { return }
        let restLengths = views.map { v -> CGFloat in
            if v is DockItemCell { return iconSize }
            return vertical ? v.frame.height : v.frame.width     // separators never resize
        }
        let restTotal = restLengths.reduce(0, +) + Self.gap * CGFloat(views.count - 1)
        // Rest-layout leading edge: the row is centered in contentHolder at rest.
        // Vertical rows run top-down while AppKit's y runs up.
        let holder = contentHolder.frame
        let along = vertical ? (holder.midY + restTotal / 2) - cursor.y
                             : cursor.x - (holder.midX - restTotal / 2)
        let layout = Magnifier.layout(restLengths: restLengths,
                                      magnifiable: views.map { $0 is DockItemCell },
                                      spacing: Self.gap, iconSize: iconSize, cursor: along,
                                      level: magnifyLevel, maxScale: magnifyScale)
        for (view, scale) in zip(views, layout.scales) {
            (view as? DockItemCell)?.setMagnification(scale)
        }
        // Symmetric growth moves the leading edge by −total/2; we want −extraBefore.
        stackAlongConstraint?.constant = layout.totalExtra / 2 - layout.extraBefore
        if hoverPoint != nil {      // keep the bubble riding on the growing icon
            layoutSubtreeIfNeeded()
            updateNameLabel()
        }
    }

    /// Start the launch bounce for an app that isn't running yet.
    private func bounceIfLaunching(_ item: DockItem, cell: DockItemCell) {
        guard case .app(let path, _) = item, !cell.isRunning else { return }
        bouncing[path] = Date()
        cell.startBouncing()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.bounceTimeout) { [weak self] in
            guard let self, let started = self.bouncing[path],
                  Date().timeIntervalSince(started) >= Self.bounceTimeout - 0.1 else { return }
            self.bouncing[path] = nil
            for case let c as DockItemCell in self.stack.arrangedSubviews where c.item.appPath == path {
                c.stopBouncing()
            }
        }
    }

    // MARK: Cell construction

    private func makeCell(item: DockItem, modelIndex: Int?, running: Set<String>) -> DockItemCell {
        if let i = cellPool.firstIndex(where: { $0.item == item && $0.modelIndex == modelIndex
                                                && $0.iconSize == iconSize && $0.edge == edge
                                                && $0.dotGap == dotGap }) {
            let cell = cellPool.remove(at: i)
            cell.magnificationEnabled = magnify
            if let path = item.path { cell.isRunning = running.contains(path) }
            return cell
        }
        let cell = DockItemCell(item: item, modelIndex: modelIndex, iconSize: iconSize, edge: edge, dotGap: dotGap)
        cell.magnificationEnabled = magnify
        if let path = item.path { cell.isRunning = running.contains(path) }
        cell.onActivate = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.activate(item: item, from: cell)
        }
        cell.onContextMenu = { [weak self, weak cell] event in
            guard let self, let cell else { return }
            self.showContextMenu(for: cell, event: event)
        }
        cell.onBeginDrag = { [weak self] cell, event in
            self?.beginReorderDrag(cell: cell, event: event)
        }
        return cell
    }

    /// A user-managed separator or spacer: draggable to reorder, right-click to remove.
    private func makeGapCell(item: DockItem, modelIndex: Int, length: CGFloat) -> DockGapCell {
        let cross = iconSize * 0.7
        if let i = gapPool.firstIndex(where: { $0.item == item && $0.modelIndex == modelIndex
                                               && $0.vertical == vertical && $0.cross == cross }) {
            return gapPool.remove(at: i)
        }
        let cell = DockGapCell(item: item, modelIndex: modelIndex,
                               length: max(length, 1), cross: cross, vertical: vertical)
        cell.onContextMenu = { [weak self, weak cell] event in
            guard let self, let cell else { return }
            self.showGapContextMenu(for: cell, event: event)
        }
        cell.onBeginDrag = { [weak self] cell, event in
            self?.beginReorderDrag(view: cell, modelIndex: cell.modelIndex, event: event)
        }
        return cell
    }

    /// The synthetic hairline before the running-apps zone. Not a model item, so inert.
    private func makeZoneDivider() -> NSView {
        if let z = zoneDivider, z.vertical == vertical, z.iconSize == iconSize { return z.view }
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        // A horizontal stack needs a vertical separator and vice-versa.
        if vertical {
            box.widthAnchor.constraint(equalToConstant: iconSize * 0.7).isActive = true
        } else {
            box.heightAnchor.constraint(equalToConstant: iconSize * 0.7).isActive = true
        }
        zoneDivider = (box, vertical, iconSize)
        return box
    }

    // MARK: Activation

    private func activate(item: DockItem, from cell: DockItemCell) {
        switch item {
        case .folder(let path, _, let style):
            showFolderPopover(path: path, style: style, from: cell)
        case .action(let action):
            onRunAction?(action)
        case .trash:
            Trash.open()
        default:
            bounceIfLaunching(item, cell: cell)
            onActivateItem?(item)
        }
    }

    private func showFolderPopover(path: String, style: FolderStyle, from cell: NSView) {
        folderPopover?.performClose(nil)
        let popover = NSPopover()
        popover.behavior = .transient
        let content = FolderStackView(path: path, style: style)
        content.onOpen = { [weak popover] url in
            NSWorkspace.shared.open(url)
            popover?.performClose(nil)
        }
        let vc = NSViewController()
        vc.view = content
        popover.contentViewController = vc
        content.layoutSubtreeIfNeeded()
        popover.contentSize = content.fittingSize
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: cell.bounds, of: cell, preferredEdge: .maxY)
        folderPopover = popover
    }

    // MARK: Context menu

    /// Open a menu beside the icon on the side away from the screen edge, as the
    /// macOS Dock does, instead of at the cursor on top of the icon.
    private func popUpBeside(_ menu: NSMenu, _ cell: NSView) {
        menu.popUp(positioning: nil, at: Self.menuOrigin(menuSize: menu.size, iconBounds: cell.bounds, edge: edge), in: cell)
    }

    /// Top-left corner for a menu of `menuSize` next to `iconBounds` (unflipped).
    static func menuOrigin(menuSize m: NSSize, iconBounds b: NSRect, edge: Appearance.Edge) -> NSPoint {
        let gap: CGFloat = 10
        switch edge {
        case .bottom: return NSPoint(x: b.midX - m.width / 2, y: b.maxY + gap + m.height)
        case .top:    return NSPoint(x: b.midX - m.width / 2, y: b.minY - gap)
        case .left:   return NSPoint(x: b.maxX + gap, y: b.midY + m.height / 2)
        case .right:  return NSPoint(x: b.minX - gap - m.width, y: b.midY + m.height / 2)
        }
    }

    /// The macOS Dock's menu: the app's windows, Options, then window and
    /// app commands; Dockman's own layout commands sit in Options.
    private func showContextMenu(for cell: DockItemCell, event: NSEvent) {
        nameLabel.hide()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = cell.item
        if item == .trash {
            menu.add("Open") { Trash.open() }
            menu.add("Empty Trash") { Trash.emptyAfterConfirming() }.isEnabled = Trash.isFull
            if let index = cell.modelIndex {
                menu.addItem(.separator())
                menu.add("Remove from Dock") { [weak self] in
                    guard let self else { return }
                    onItemsChanged?(DockItemOps.removeAt(items, index))
                }
            }
            popUpBeside(menu, cell)
            return
        }
        let app: NSRunningApplication? = if case .app(let path, _) = item { AppControl.running(path) } else { nil }

        if let app {
            let windows = AppControl.windows(of: app)
            for w in windows {
                menu.add(w.title, state: w.isMain ? .on : .off) { AppControl.raise(w.element, of: app) }
            }
            if !windows.isEmpty { menu.addItem(.separator()) }
            // The app's own items, like Chrome's New Window and profiles.
            if case .app(let path, _) = item {
                let entries = MacDock.appItems(of: app, at: path, windowTitles: Set(windows.map(\.title)))
                if !entries.isEmpty {
                    addDockEntries(entries, to: menu, appPath: path)
                    menu.addItem(.separator())
                }
            }
        }

        if case .action = item {
            menu.add("Run") { [weak self] in self?.activate(item: item, from: cell) }
            menu.addItem(.separator())
        }

        // Options
        let options = NSMenu()
        options.autoenablesItems = false
        if let index = cell.modelIndex {
            options.add("Keep in Dock", state: .on) { [weak self] in
                guard let self else { return }
                onItemsChanged?(DockItemOps.removeAt(items, index))
            }
        } else {
            options.add("Keep in Dock") { [weak self] in
                guard let self else { return }
                onItemsChanged?(DockItemOps.insert(items, [item], at: items.count))
            }
        }
        if case .app(let path, _) = item {
            let on = LoginItems.contains(path)
            options.add("Open at Login", state: on ? .on : .off) { LoginItems.set(path, !on) }
        }
        if let path = item.path {
            options.add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
        if let index = cell.modelIndex {
            options.addItem(.separator())
            options.add("Add Separator After") { [weak self] in
                guard let self else { return }
                onItemsChanged?(DockItemOps.insert(items, [.separator], at: index + 1))
            }
            options.add("Add Spacer After") { [weak self] in
                guard let self else { return }
                onItemsChanged?(DockItemOps.insert(items, [.spacer(points: 24)], at: index + 1))
            }
        }
        menu.addItem(withTitle: "Options", action: nil, keyEquivalent: "").submenu = options
        menu.addItem(.separator())

        if let app {
            menu.add("Show All Windows") { AppControl.showAllWindows(of: app) }
            if app.isHidden { menu.add("Show") { app.unhide() } } else { menu.add("Hide") { app.hide() } }
            menu.add("Hide Others") { AppControl.hideOthers(than: app) }
            menu.add("Quit") { app.terminate() }
            // Hold Option, as in the Dock.
            let force = menu.add("Force Quit") { app.forceTerminate() }
            force.keyEquivalentModifierMask = .option
            force.isAlternate = true
        } else if case .action = item {
            menu.items.last.map { if $0.isSeparatorItem { menu.removeItem($0) } }
        } else {
            menu.add("Open") { [weak self] in self?.activate(item: item, from: cell) }
        }
        popUpBeside(menu, cell)
    }

    /// Copy the app's entries from the macOS Dock's menu; choosing one presses it there.
    private func addDockEntries(_ entries: [DockMenuEntry], to menu: NSMenu, appPath: String) {
        for entry in entries {
            if entry.isSeparator { menu.addItem(.separator()); continue }
            let item: NSMenuItem
            if entry.children.isEmpty {
                item = menu.add(entry.title, state: entry.checked ? .on : .off) {
                    // Let this menu finish closing; the Dock won't open its own over it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        MacDock.press(entry, forAppAt: appPath)
                    }
                }
            } else {
                item = menu.addItem(withTitle: entry.title, action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                addDockEntries(entry.children, to: sub, appPath: appPath)
                item.submenu = sub
            }
            item.isEnabled = entry.enabled
        }
    }

    private func showGapContextMenu(for cell: DockGapCell, event: NSEvent) {
        let menu = NSMenu()
        let title = { if case .spacer = cell.item { return "Remove Spacer" } else { return "Remove Separator" } }()
        let remove = menu.addItem(withTitle: title, action: #selector(ctxRemoveGap(_:)), keyEquivalent: "")
        remove.representedObject = cell
        remove.target = self
        popUpBeside(menu, cell)
    }

    @objc private func ctxRemoveGap(_ sender: NSMenuItem) {
        guard let cell = sender.representedObject as? DockGapCell else { return }
        onItemsChanged?(DockItemOps.removeAt(items, cell.modelIndex))
    }

    // MARK: Drag & drop

    private func beginReorderDrag(cell: DockItemCell, event: NSEvent) {
        guard let index = cell.modelIndex else { return }
        beginReorderDrag(view: cell, modelIndex: index, event: event)
    }

    /// Shared drag entry for icons and gap cells — both ride the same
    /// internal-pasteboard reorder flow.
    private func beginReorderDrag(view: NSView, modelIndex: Int, event: NSEvent) {
        nameLabel.hide()
        let pbItem = NSPasteboardItem()
        pbItem.setString(String(modelIndex), forType: Self.internalType)
        // The file lets the macOS Dock take the item.
        if let path = items[modelIndex].path {
            pbItem.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
        }
        Self.dragSource = self
        dragIndex = modelIndex
        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let snapshot = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        if let snapshot { view.cacheDisplay(in: view.bounds, to: snapshot) }
        dragItem.setDraggingFrame(view.convert(view.bounds, to: self),
                                  contents: snapshot.map { NSImage(cgImage: $0.cgImage!, size: view.bounds.size) })
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.types?.contains(Self.internalType) == true ? .move : .copy
    }
    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.types?.contains(Self.internalType) == true ? .move : .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let drop = convert(sender.draggingLocation, from: nil)
        let target = insertionIndex(at: vertical ? drop.y : drop.x)

        // Onto the Trash: a Dockman item leaves its dock, files go to the Trash.
        if isOverTrash(drop) {
            if let s = pb.string(forType: Self.internalType), let from = Int(s) {
                let source = Self.dragSource ?? self
                if source.items.indices.contains(from), source.items[from] != .trash {
                    source.onItemsChanged?(DockItemOps.removeAt(source.items, from))
                }
                return true
            }
            if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
                NSWorkspace.shared.recycle(urls)
                return true
            }
        }

        if let s = pb.string(forType: Self.internalType), let from = Int(s) {
            if let source = Self.dragSource, source !== self, source.items.indices.contains(from) {
                // From another Dockman dock: move it here.
                let item = source.items[from]
                onItemsChanged?(DockItemOps.insert(items, [item], at: target))
                source.onItemsChanged?(DockItemOps.removeAt(source.items, from))
            } else {
                onItemsChanged?(DockItemOps.reorder(items, from: from, to: target))
            }
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            insert(urls, atIndex: target)
            return true
        }
        return false
    }

    private func isOverTrash(_ point: NSPoint) -> Bool {
        stack.arrangedSubviews.contains { view in
            guard let cell = view as? DockItemCell, cell.item == .trash else { return false }
            return cell.convert(cell.bounds, to: self).contains(point)
        }
    }

    /// Add files dropped at a screen point (an item dragged out of the macOS Dock).
    public func insertDropped(_ urls: [URL], atScreenPoint p: NSPoint) {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: p), from: nil)
        insert(urls, atIndex: insertionIndex(at: vertical ? local.y : local.x))
    }

    private func insert(_ urls: [URL], atIndex target: Int) {
        let newItems = urls.map { DockItemOps.item(forDroppedPath: $0.path) }
        onItemsChanged?(DockItemOps.insert(items, newItems, at: target))
    }

    /// Insertion index in `items` for a drop at `cursor` along the length axis.
    /// Collects (modelIndex, center) for every rendered model item — icons AND
    /// separators/spacers — so the index is correct even with gaps in the row.
    private func insertionIndex(at cursor: CGFloat) -> Int {
        var centers: [(index: Int, center: CGFloat)] = []
        for view in stack.arrangedSubviews {
            let modelIndex: Int?
            if let cell = view as? DockItemCell { modelIndex = cell.modelIndex }
            else if let gap = view as? DockGapCell { modelIndex = gap.modelIndex }
            else { modelIndex = nil }
            guard let modelIndex else { continue }   // zone-synthetic cells / zone divider
            let f = view.convert(view.bounds, to: self)
            centers.append((modelIndex, vertical ? f.midY : f.midX))
        }
        return Self.insertionIndex(cursor: cursor, centers: centers,
                                   descending: vertical, itemCount: items.count)
    }

    /// Pure insertion computation (unit-tested): the model index of the first item
    /// the cursor sits *before*, else `itemCount` (append). `centers` must be in
    /// model order. `descending` is true for vertical docks, whose first item has
    /// the LARGEST Cocoa y (the stack lays out top-down while y grows upward).
    static func insertionIndex(cursor: CGFloat, centers: [(index: Int, center: CGFloat)],
                               descending: Bool, itemCount: Int) -> Int {
        for (index, center) in centers {
            let cursorIsBefore = descending ? cursor > center : cursor < center
            if cursorIsBefore { return index }
        }
        return itemCount
    }
}

extension DockContentView: NSDraggingSource {
    public func draggingSession(_ session: NSDraggingSession,
                                sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .withinApplication { return .move }
        // Outside Dockman only the macOS Dock may take it. It asks for .generic,
        // which Finder would read as "move the file", so offer that over the Dock only.
        // (Never an empty mask: AppKit then stops asking as the pointer moves.)
        return MacDock.frame()?.contains(NSEvent.mouseLocation) == true ? .generic : .private
    }

    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                operation: NSDragOperation) {
        defer { Self.dragSource = nil; dragIndex = nil }
        // Taken by the macOS Dock: a move, so drop it from this dock.
        guard operation == .generic, let i = dragIndex, items.indices.contains(i) else { return }
        onItemsChanged?(DockItemOps.removeAt(items, i))
    }
}
