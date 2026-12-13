import AppKit
import ApplicationServices

/// The macOS Dock, read through Accessibility (it has no public API). Used to
/// move items between it and Dockman by dragging.
public enum MacDock {
    private static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    /// The Dock bar's frame in Cocoa screen coordinates.
    public static func frame() -> NSRect? {
        guard let pid,
              let list = (attr(AXUIElementCreateApplication(pid), kAXChildrenAttribute) as? [AXUIElement])?.first,
              let pos = attr(list, kAXPositionAttribute), let size = attr(list, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return NSRect(x: p.x, y: primaryHeight - p.y - s.height, width: s.width, height: s.height)
    }

    /// The file behind the Dock item at a Cocoa screen point (apps, files,
    /// folders; not the Trash or minimized windows).
    public static func itemURL(at point: NSPoint) -> URL? {
        var element: AXUIElement?
        guard let pid,
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                                               Float(primaryHeight - point.y), &element) == .success,
              let element else { return nil }
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        guard owner == pid, attr(element, kAXSubroleAttribute) as? String != "AXTrashDockItem" else { return nil }
        return (attr(element, kAXURLAttribute) as? NSURL).map { $0 as URL }
    }

    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private static func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }
}

/// Spots an item dragged out of the macOS Dock. The Dock's drags aren't
/// standard drag sessions, so no window ever receives them as a drop: instead
/// note the item under a press on the Dock, and report where it is released
/// if that's outside the Dock.
public final class MacDockDragWatcher {
    /// The item's file and the Cocoa screen point it was released at.
    public var onDrop: ((URL, NSPoint) -> Void)?
    private var monitors: [Any] = []
    private var pending: URL?

    public init() {
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let p = NSEvent.mouseLocation
            self?.pending = MacDock.frame()?.contains(p) == true ? MacDock.itemURL(at: p) : nil
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            guard let self, let url = pending else { return }
            pending = nil
            let p = NSEvent.mouseLocation
            if MacDock.frame()?.contains(p) != true { onDrop?(url, p) }
        }
        monitors = [down, up].compactMap { $0 }
    }

    deinit { monitors.forEach { NSEvent.removeMonitor($0) } }
}

/// One entry of the macOS Dock's menu for an app.
public struct DockMenuEntry {
    public let title: String
    public let enabled: Bool
    public let checked: Bool
    /// Titles from the top of the Dock's menu down to this entry, to find it
    /// again when the app's window list above it has changed.
    public let path: [String]
    public let children: [DockMenuEntry]
    public var isSeparator: Bool { title.isEmpty }
}

extension MacDock {
    /// The app's own part of the macOS Dock's menu (its windows and the items
    /// the app adds, like Chrome's profiles), read by briefly opening that
    /// menu: apps only hand these to the Dock. Nil if the app isn't in the Dock.
    /// Read once per launch of the app and kept: reading briefly shows the
    /// Dock's menu on screen. Window entries are left out (list those live).
    public static func appItems(of app: NSRunningApplication, at path: String, windowTitles: Set<String>) -> [DockMenuEntry] {
        if let hit = cache[path], hit.pid == app.processIdentifier { return hit.entries }
        guard let all = appMenu(forAppAt: path) else { return [] }
        var groups = all.split(whereSeparator: \.isSeparator).map { $0.filter { !($0.children.isEmpty && windowTitles.contains($0.title)) } }
        groups.removeAll(where: \.isEmpty)
        let entries = groups.enumerated().flatMap { i, g in i == 0 ? g : [separator] + g }
        cache[path] = (app.processIdentifier, entries)
        return entries
    }

    private static var cache: [String: (pid: pid_t, entries: [DockMenuEntry])] = [:]
    private static let separator = DockMenuEntry(title: "", enabled: false, checked: false, path: [], children: [])

    static func appMenu(forAppAt path: String) -> [DockMenuEntry]? {
        guard let item = dockItem(forAppAt: path), let menu = openMenu(item) else { return nil }
        defer { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
        // The Dock's own part is the last group (Show All Windows … Quit) and,
        // when the app can be removed, the Options group before it.
        var groups = read(menu, path: []).split(whereSeparator: \.isSeparator).map(Array.init)
        if !groups.isEmpty { groups.removeLast() }
        if let last = groups.last, last.allSatisfy({ !$0.children.isEmpty }) { groups.removeLast() }
        return groups.enumerated().flatMap { i, group in
            i == 0 ? group : [separator] + group
        }
    }

    /// Choose an entry from `appMenu`: reopen the Dock's menu and press it there.
    @discardableResult
    public static func press(_ entry: DockMenuEntry, forAppAt path: String) -> Bool {
        guard let item = dockItem(forAppAt: path), let menu = openMenu(item) else { return false }
        var level = menu
        for (depth, title) in entry.path.enumerated() {
            guard let found = menuItems(level).first(where: { attr($0, kAXTitleAttribute) as? String == title }) else { break }
            if depth == entry.path.count - 1 {
                return AXUIElementPerformAction(found, kAXPressAction as CFString) == .success
            } else if let sub = submenu(found) {
                level = sub
            } else { break }
        }
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        return false
    }

    private static func dockItem(forAppAt path: String) -> AXUIElement? {
        guard let pid,
              let list = (attr(AXUIElementCreateApplication(pid), kAXChildrenAttribute) as? [AXUIElement])?.first,
              let items = attr(list, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let want = URL(fileURLWithPath: path).standardizedFileURL.path
        return items.first { (attr($0, kAXURLAttribute) as? NSURL).map { ($0 as URL).standardizedFileURL.path } == want }
    }

    private static func openMenu(_ item: AXUIElement) -> AXUIElement? {
        AXUIElementPerformAction(item, kAXShowMenuAction as CFString)
        for _ in 0..<100 {                       // apps answer within ~0.3s
            if let menu = submenu(item) { return menu }
            usleep(10_000)
        }
        return nil
    }

    private static func submenu(_ e: AXUIElement) -> AXUIElement? {
        (attr(e, kAXChildrenAttribute) as? [AXUIElement])?.first { attr($0, kAXRoleAttribute) as? String == kAXMenuRole }
    }

    private static func menuItems(_ menu: AXUIElement) -> [AXUIElement] {
        ((attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
            .filter { attr($0, kAXRoleAttribute) as? String == kAXMenuItemRole }
    }

    private static func read(_ menu: AXUIElement, path: [String]) -> [DockMenuEntry] {
        menuItems(menu).map { e in
            let title = attr(e, kAXTitleAttribute) as? String ?? ""
            return DockMenuEntry(title: title,
                                 enabled: attr(e, kAXEnabledAttribute) as? Bool ?? true,
                                 checked: !(attr(e, "AXMenuItemMarkChar") as? String ?? "").isEmpty,
                                 path: path + [title],
                                 children: submenu(e).map { read($0, path: path + [title]) } ?? [])
        }
    }
}
