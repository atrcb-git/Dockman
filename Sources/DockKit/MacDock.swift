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
