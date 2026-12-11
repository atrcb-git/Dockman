import AppKit
import ApplicationServices

/// A menu item that runs a closure (the item keeps the closure alive).
final class MenuBlock: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, state: NSControl.StateValue = .off, _ run: @escaping () -> Void) -> NSMenuItem {
        let block = MenuBlock(run)
        let item = addItem(withTitle: title, action: #selector(MenuBlock.fire), keyEquivalent: "")
        item.target = block
        item.representedObject = block
        item.state = state
        return item
    }
}

/// What the macOS Dock's app menu does, done from outside the Dock.
enum AppControl {
    static func running(_ path: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == path }
    }

    /// The app's windows, titled as the Dock shows them, with the main one marked.
    static func windows(of app: NSRunningApplication) -> [(title: String, isMain: Bool, element: AXUIElement)] {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let windows = attr(ax, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        let main = attr(ax, kAXMainWindowAttribute).map { $0 as! AXUIElement }
        let suffix = " - " + (app.localizedName ?? "\u{0}")
        return windows.compactMap { w in
            guard attr(w, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  var title = attr(w, kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
            // Browsers append " - App - Profile"; the Dock shows just the page.
            if let r = title.range(of: suffix) { title = String(title[..<r.lowerBound]) }
            return (title, main.map { CFEqual($0, w) } ?? false, w)
        }
    }

    static func raise(_ window: AXUIElement, of app: NSRunningApplication) {
        app.activate()
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    /// App Exposé for the app, as the Dock's "Show All Windows".
    static func showAllWindows(of app: NSRunningApplication) {
        app.activate()
        typealias Send = @convention(c) (CFString, Int) -> Void
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let sym = dlsym(h, "CoreDockSendNotification") else { return }
        let send = unsafeBitCast(sym, to: Send.self)
        // App Exposé opens for the frontmost app; give the activation a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { send("com.apple.expose.front.awake" as CFString, 0) }
    }

    static func hideOthers(than app: NSRunningApplication) {
        app.activate()
        for other in NSWorkspace.shared.runningApplications
        where other != app && other.activationPolicy == .regular && other != .current {
            other.hide()
        }
    }

    private static func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
}

/// The user's login items, through System Events (no public API covers other
/// apps). Run off the main thread: the first use asks the user to let Dockman
/// control System Events, and the menu must not wait on that answer.
enum LoginItems {
    private static var cache: Set<String> = []
    private static var loaded = false

    /// Last known state; the first menu after launch may not have it yet.
    static func contains(_ path: String) -> Bool {
        if !loaded { refresh() }
        return cache.contains(path)
    }

    static func set(_ path: String, _ on: Bool) {
        let p = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        osascript(on ? "tell application \"System Events\" to make login item at end with properties {path:\"\(p)\", hidden:false}"
                     : "tell application \"System Events\" to delete (every login item whose path is \"\(p)\")") { _ in refresh() }
    }

    static func refresh() {
        loaded = true
        osascript("tell application \"System Events\" to get the path of every login item") { out in
            // -ss prints an AppleScript list: {"/Applications/A.app", "/Applications/B.app"}
            let paths = out.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            DispatchQueue.main.async { cache = Set(paths) }
        }
    }

    private static func osascript(_ source: String, then done: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-ss", "-e", source]
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            guard (try? task.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            done(String(data: data, encoding: .utf8) ?? "")
        }
    }
}

/// The user's Trash, done the way the macOS Dock does it.
enum Trash {
    /// The Dock keeps this up to date; ~/.Trash itself can't be listed without Full Disk Access.
    static var isFull: Bool { UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "trash-full") ?? false }

    /// The Dock's own trash can.
    static func icon() -> NSImage {
        let name = isFull ? "trashfull" : "trashempty"
        return NSImage(contentsOfFile: "/System/Library/CoreServices/Dock.app/Contents/Resources/\(name).png")
            ?? NSImage(named: isFull ? NSImage.trashFullName : NSImage.trashEmptyName)!
    }

    static func open() {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
    }

    /// Finder's own warning, then Finder empties it.
    static func emptyAfterConfirming() {
        let alert = NSAlert()
        alert.messageText = "Are you sure you want to permanently erase the items in the Trash?"
        alert.informativeText = "You can't undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "tell application \"Finder\" to empty trash"]
        try? task.run()
    }
}
