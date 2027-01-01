import AppKit
import SwiftUI

@main
final class WindowShelf: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = Monitor()
    private var statusItem: NSStatusItem!
    private var panel: NSWindow!

    static func main() {
        let application = NSApplication.shared
        let delegate = WindowShelf()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "WindowShelf")
            button.toolTip = "WindowShelf"
            button.target = self
            button.action = #selector(show)
        }

        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        panel.title = "WindowShelf"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ShelfView(monitor: monitor))
        panel.contentMinSize = NSSize(width: 650, height: 390)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.center()
        panel.setFrameAutosaveName("WindowShelfPanel")
        monitor.window = panel
        monitor.start()
        show()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel != nil { show() }
        return true
    }

    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.makeKeyAndOrderFront(nil)
    }

    // Clicks that open or put away this panel are not use of the window behind it.
    func windowDidBecomeKey(_ notification: Notification) {
        monitor.ignoreInputSoFar()
        monitor.panelPresented()
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { monitor.panelPresented() }
    func windowWillClose(_ notification: Notification) { monitor.ignoreInputSoFar() }
    func windowWillMiniaturize(_ notification: Notification) { monitor.ignoreInputSoFar() }

    private func buildMenu() {
        let bar = NSMenu()
        let app = NSMenu(title: "WindowShelf")
        app.addItem(withTitle: "About WindowShelf", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "Quit WindowShelf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "WindowShelf", action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
    }
}
