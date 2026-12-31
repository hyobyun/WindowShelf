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
    var exists: Bool { MainActor.assumeIsolated { window.isVisible } }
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
            // The earlier title still means the same window, not its namesake.
            let previous = windows.first { $0.id == renamed.id }!
            precondition(previous.title == "Duplicate")
            precondition(monitor.perform(.dismiss, on: previous, trusted: false).error != nil)
            precondition(scan().count == 3)
            precondition(monitor.perform(.dismiss, on: previous, trusted: true).error == nil)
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
                print("PASS  AppKit windows, duplicate titles, focus, stable identity, changed titles, stale targets and exact close")
                testUnlisted()
                testHandover()
                testBatch()
            }
        }
        application.run()
    }

    // Open windows leave the list while another desktop or tab is in front.
    @MainActor private static func testUnlisted() {
        let here = makeWindow(), away = makeWindow()
        away.window.title = "Away"
        let inventory = Inventory<TestWindow>()
        let app = NSRunningApplication.current
        let start = Date().addingTimeInterval(-90000)
        func scan(_ listed: [TestWindow], after seconds: TimeInterval) -> [Entry] {
            TestWindow.fixtures = listed
            return inventory.scan([app], at: start.addingTimeInterval(seconds), trusted: true, display: true)!
        }
        func find(_ entries: [Entry]) -> Entry? { entries.first { $0.title == "Away" } }
        let before = find(scan([here, away], after: 0))!
        let without = scan([here], after: 60)
        precondition(find(without) == nil && without.first { $0.scope == .apps }?.windowCount == 1)
        precondition(inventory.perform(.dismiss, on: before, trusted: true).error != nil)
        precondition(!inventory.closeReviewed(before, threshold: CloseThreshold(minutes: 60), at: Date(), trusted: true))
        precondition(away.window.isVisible)
        let after = find(scan([here, away], after: 120))!
        precondition(after.id == before.id && after.activity == before.activity)

        // Use on another desktop counts before the next scan lists the window.
        _ = scan([here], after: 180)
        TestWindow.focused = away
        let use = start.addingTimeInterval(200)
        inventory.record(app, event: use, trusted: true)
        TestWindow.focused = nil
        let used = find(scan([here, away], after: 240))!
        precondition(used.id == before.id && used.activity.firstSeen == start && used.activity.lastUsed == use)

        // A closed window is forgotten, even if the app shows the same object again.
        _ = scan([here], after: 300)
        away.window.close()
        _ = scan([here], after: 360)
        away.window.orderBack(nil)
        precondition(find(scan([here, away], after: 420))!.id != before.id)
        for fixture in [here, away] { fixture.window.close() }
        print("PASS  History of windows on another desktop, use before the next scan, and closed windows forgotten")
    }

    // Closing the window in front is not use of the one behind it.
    @MainActor private static func testHandover() {
        let front = makeWindow(), behind = makeWindow(), other = makeWindow()
        front.window.title = "Front"
        behind.window.title = "Behind"
        other.window.title = "Other"
        TestWindow.fixtures = [front, behind, other]
        let inventory = Inventory<TestWindow>()
        let app = NSRunningApplication.current
        let start = Date().addingTimeInterval(-100)
        func entry(_ title: String?) -> Entry {
            inventory.scan([app], at: start, trusted: true, display: true)!.first { $0.windowTitle == title }!
        }
        func input(at seconds: TimeInterval, in window: TestWindow?) -> Date {
            TestWindow.focused = window
            let date = start.addingTimeInterval(seconds)
            inventory.record(app, event: date, trusted: true)
            return date
        }
        _ = entry(nil)
        let click = input(at: 10, in: front)
        precondition(entry("Front").activity.lastUsed == click)
        front.window.close()
        let commandW = input(at: 20, in: behind)
        precondition(entry("Behind").activity.lastUsed == nil && entry(nil).activity.lastUsed == commandW)
        let typing = input(at: 30, in: behind)
        precondition(entry("Behind").activity.lastUsed == typing)

        // Going to another window while this one stays open is use of that window.
        let choice = input(at: 40, in: other)
        precondition(entry("Other").activity.lastUsed == choice)

        // A look without input counts for nothing, but it notes what has the focus.
        TestWindow.focused = behind
        inventory.record(app, event: nil, trusted: true)
        precondition(entry("Behind").activity.lastUsed == typing)
        behind.window.close()
        _ = input(at: 50, in: other)
        precondition(entry("Other").activity.lastUsed == choice)

        // Closing a window from WindowShelf and then clicking another is a choice too.
        let last = makeWindow()
        last.window.title = "Last"
        TestWindow.fixtures?.append(last)
        _ = input(at: 60, in: other)
        inventory.record(nil, event: nil, trusted: true)
        other.window.close()
        let next = input(at: 70, in: last)
        precondition(entry("Last").activity.lastUsed == next)
        TestWindow.focused = nil
        last.window.close()
        print("PASS  Input credited to chosen windows, but not to a window uncovered by closing another")
    }

    @MainActor private static func testBatch() {
        let one = makeWindow(), two = makeWindow(), keep = makeWindow(), used = makeWindow()
        let changed = makeWindow(), gone = makeWindow()
        let windows = [one, two, keep, used, changed, gone]
        for (index, fixture) in windows.enumerated() { fixture.window.title = "Fixture \(index)" }
        TestWindow.fixtures = windows
        let inventory = Inventory<TestWindow>()
        let now = Date()
        let app = NSRunningApplication.current
        let entries = inventory.scan([app], at: now.addingTimeInterval(-90000), trusted: true, display: true)!
        let day = CloseThreshold(minutes: 1440)
        let review = CloseReview(visible: entries, threshold: day, date: now)
        precondition(review.candidates.count == 6)
        func attempt(_ entry: Entry, trusted: Bool = true) -> Bool {
            inventory.closeReviewed(entry, threshold: day, at: now, trusted: trusted)
        }
        precondition(!attempt(entries.first { $0.scope == .apps }!))
        precondition(!attempt(review.candidates.first!, trusted: false))
        let newer = makeWindow()
        TestWindow.fixtures?.append(newer)
        changed.window.title = "Renamed during review"
        TestWindow.focused = used
        inventory.record(app, event: now.addingTimeInterval(-1), trusted: true)
        TestWindow.focused = nil
        gone.window.close()
        let selection = Set(review.candidates.filter { $0.title != keep.title }.map(\.id))
        let sent = review.selected(selection).filter { attempt($0) }
        precondition(Set(sent.map(\.title)) == [one.title, two.title, "Fixture 4"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            precondition(!one.window.isVisible && !two.window.isVisible && !changed.window.isVisible)
            for kept in [keep, used, newer] {
                precondition(kept.window.isVisible)
                kept.window.close()
            }
            print("PASS  Bulk close requests for three windows, one of them renamed, skipping used, gone, new and deselected windows")
            NSApp.terminate(nil)
        }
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
