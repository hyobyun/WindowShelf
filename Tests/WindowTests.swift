import AppKit

// Use AppKit directly against two windows we own. No Accessibility grant,
// interaction with other processes or inspection of other windows is needed.
private struct TestWindow: WindowHandle {
    let window: NSWindow
    static var fixtures: [TestWindow]?
    static var focused: TestWindow?

    static func windows(of pid: pid_t) -> [TestWindow]? {
        precondition(pid == getpid())
        return MainActor.assumeIsolated { fixtures?.filter { $0.window.isVisible } }
    }
    static func focusedWindow(of pid: pid_t) -> TestWindow? { focused }
    var title: String { MainActor.assumeIsolated { window.title } }
    var isMinimized: Bool { MainActor.assumeIsolated { window.isMiniaturized } }
    var canClose: Bool { MainActor.assumeIsolated { window.standardWindowButton(.closeButton)?.isEnabled == true } }
    func pressClose() -> Bool {
        MainActor.assumeIsolated {
            guard let button = window.standardWindowButton(.closeButton) else { return false }
            button.performClick(nil)
            return true
        }
    }
    func raise() -> Bool { Self.focused = self; return true }
}

@main
enum WindowTests {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let first = makeWindow()
        let second = makeWindow()
        TestWindow.fixtures = [first, second]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let monitor = Inventory<TestWindow>()
            let process = NSRunningApplication.current
            let start = Date()
            func scan(_ trusted: Bool = true) -> [Entry] {
                monitor.scan([process], at: Date(), trusted: trusted, display: true)!
            }
            let limited = scan(false)
            precondition(limited.count == 1 && limited[0].windowCount == nil)
            let windows = scan().filter { $0.scope == .windows }
            precondition(windows.count == 2 && windows[0].id != windows[1].id)
            precondition(windows.allSatisfy { $0.canDismiss && $0.title == "Duplicate" })
            precondition(scan().first(where: { $0.scope == .apps })?.windowCount == 2)
            precondition(windows.allSatisfy { $0.activity.firstSeen >= start })
            let ids = Set(windows.map(\.id))
            TestWindow.fixtures = nil // simulate a timeout
            precondition(scan().count == 1)
            TestWindow.fixtures = [second, first] // z-order changes
            precondition(ids == Set(scan().filter { $0.scope == .windows }.map(\.id)))

            TestWindow.focused = first
            let use = Date()
            monitor.record(process, event: use, trusted: true)
            let recent = scan()
            precondition(recent.first(where: { $0.scope == .apps })?.activity.lastUsed == use)
            precondition(recent.filter { $0.scope == .windows && $0.activity.lastUsed == use }.count == 1)
            first.window.title = "Changed"
            let renamed = scan().first { $0.title == "Changed" }!
            precondition(ids.contains(renamed.id))
            precondition(renamed.activity.lastUsed == use)
            let previous = windows.first { $0.id == renamed.id }!
            precondition(monitor.perform(.dismiss, on: previous, trusted: true).error != nil)
            precondition(monitor.perform(.dismiss, on: renamed, trusted: false).error != nil)
            precondition(scan().count == 3)
            precondition(monitor.perform(.dismiss, on: renamed, trusted: true).error == nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let remaining = scan().filter { $0.scope == .windows }
                precondition(remaining.count == 1 && remaining.first?.title == "Duplicate")
                precondition(monitor.perform(.dismiss, on: renamed, trusted: true).error != nil)
                precondition(monitor.perform(.show, on: remaining[0], trusted: true).error == nil)
                precondition(TestWindow.focused == second)
                precondition(monitor.scan([], at: Date(), trusted: true, display: true)?.isEmpty == true)
                precondition(monitor.perform(.show, on: remaining[0], trusted: true).error != nil)
                precondition(!first.window.isVisible && second.window.isVisible)
                second.window.close()
                print("PASS  AppKit windows, duplicate titles, focus, stable identity, stale targets and exact close")
                NSApp.terminate(nil)
            }
        }
        application.run()
    }

    @MainActor private static func makeWindow() -> TestWindow {
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 220, height: 120),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Duplicate"
        window.orderBack(nil)
        return TestWindow(window: window)
    }
}
