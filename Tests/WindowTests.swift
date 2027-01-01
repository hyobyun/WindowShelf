import AppKit
import Combine

// Use AppKit directly against two windows we own. No Accessibility grant,
// interaction with other processes or inspection of other windows is needed.
private struct TestWindow: WindowHandle {
    let window: NSWindow
    static var fixtures: [TestWindow]?
    static var focused: TestWindow?
    static var minimized = false // which lists every tab, not just the front one
    static var lists = 0, titles = 0, buttons = 0

    static func windows(of pid: pid_t) -> [TestWindow]? {
        precondition(pid == getpid())
        lists += 1
        return MainActor.assumeIsolated { fixtures?.filter { $0.window.isVisible || (minimized && $0.exists) } }
    }
    static func focusedWindow(of pid: pid_t) -> TestWindow? { focused }
    var exists: Bool { MainActor.assumeIsolated { window.isVisible || window.tabbedWindows != nil } }
    var title: String {
        Self.titles += 1
        return MainActor.assumeIsolated { window.title }
    }
    var isMinimized: Bool { Self.minimized }
    var canClose: Bool {
        Self.buttons += 1
        return MainActor.assumeIsolated { window.standardWindowButton(.closeButton)?.isEnabled == true }
    }
    // The tab bar as AppKit offers it to other apps.
    var tabCount: Int {
        MainActor.assumeIsolated {
            let bars = Self.children(window).filter { $0.accessibilityRole() == .tabGroup }
            return max(1, bars.flatMap(Self.children).filter { $0.accessibilitySubrole() == .tabButtonSubrole }.count)
        }
    }
    @MainActor private static func children(_ item: NSAccessibilityProtocol) -> [NSAccessibilityProtocol] {
        (item.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
    }
    var position: CGPoint? { MainActor.assumeIsolated { CGPoint(x: window.frame.minX, y: window.frame.maxY) } }
    // Like a press through Accessibility, this leaves the tabs behind it open.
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
                testScanCosts()
                testPassivePanel()
                testDisplayClock()
                testExclusions()
                testUnlisted()
                testHandover()
                testTabs()
                testBatch()
            }
        }
        application.run()
    }

    @MainActor private static func testDisplayClock() {
        let monitor = Monitor(exclusions: [])
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        func row(_ title: String) -> Entry {
            Entry(id: UUID(), owner: UUID(), appName: "Fixture", appURL: nil, windowTitle: title,
                  minimized: false, windowCount: nil, canDismiss: true, activity: Activity(firstSeen: start))
        }
        var active = row("Active")
        active.activity.record(start.addingTimeInterval(1))
        let other = row("Other")
        monitor.clock.threshold = CloseThreshold(minutes: 1)
        monitor.applySnapshot([active, other], at: start.addingTimeInterval(2))
        var lists = 0, labels = 0
        let list = monitor.objectWillChange.sink { lists += 1 }
        let clock = monitor.clock.objectWillChange.sink { labels += 1 }
        defer { list.cancel(); clock.cancel() }
        active.activity.record(start.addingTimeInterval(10))
        let entries = [active, other]
        monitor.applySnapshot(entries, at: start.addingTimeInterval(11))
        precondition(lists == 0 && labels == 1 && monitor.clock.latest == active)
        precondition(monitor.entries == entries)
        monitor.applySnapshot(entries, at: start.addingTimeInterval(60))
        precondition(lists == 0 && labels == 2 && other.activity.label(at: monitor.now) == "≥ 1m")
        monitor.applySnapshot(entries, at: start.addingTimeInterval(66))
        precondition(lists == 1 && labels == 2)
        let review = CloseReview(visible: monitor.entries, threshold: monitor.clock.threshold, date: monitor.now)
        precondition(review.candidates == [other])
        monitor.clock.idle = .quarter
        monitor.applySnapshot(entries, at: start.addingTimeInterval(900))
        precondition(lists == 2 && labels == 3 && review.candidates == [other])
        monitor.applySnapshot([other], at: start.addingTimeInterval(905))
        precondition(lists == 3 && monitor.clock.latest == nil)
        print("PASS  Clock-only updates, exact review timestamps and full updates at filter and close boundaries")
    }

    @MainActor private static func testPassivePanel() {
        struct Observation: WindowObservation {
            let reportsCreation = true, reportsFocus = true
        }
        let active = makeWindow(), other = makeWindow(), added = makeWindow()
        defer {
            TestWindow.focused = nil
            active.window.close()
            other.window.close()
            added.window.close()
        }
        active.window.title = "Active"
        other.window.title = "Quiet"
        added.window.title = "New"
        TestWindow.fixtures = [active, other]
        TestWindow.focused = active
        let inventory = Inventory<TestWindow>(observe: { _ in Observation() })
        inventory.record(.current, event: nil, trusted: true)
        func scan(_ previous: [Entry] = [], changed: Set<pid_t> = []) -> [Entry] {
            TestWindow.titles = 0
            TestWindow.buttons = 0
            return inventory.scan([.current], at: Date(), trusted: true, display: true,
                                  changed: changed, reusing: previous)!
        }
        let first = scan()
        precondition(TestWindow.titles == 2 && TestWindow.buttons == 2)
        active.window.title = "Typing"
        other.window.title = "Renamed"
        TestWindow.fixtures?.append(added)
        let next = scan(first)
        precondition(TestWindow.titles == 2 && TestWindow.buttons == 2)
        precondition(Set(next.compactMap(\.windowTitle)) == ["Typing", "Quiet", "New"])
        let notified = scan(next, changed: [getpid()])
        precondition(TestWindow.titles == 3 && notified.contains { $0.title == "Renamed" })
        TestWindow.focused = other
        inventory.record(.current, event: Date(), trusted: true)
        TestWindow.focused = active
        inventory.record(.current, event: nil, trusted: true)
        let used = scan(notified)
        precondition(TestWindow.titles == 2 && used.first { $0.title == "Renamed" }?.activity.lastUsed != nil)
        TestWindow.focused = nil
        inventory.record(.current, event: nil, trusted: true)
        _ = scan(used)
        precondition(TestWindow.titles == 3)
        TestWindow.focused = active
        inventory.record(.current, event: nil, trusted: true)
        let rule = Exclusion(entry: first.first { $0.title == "Quiet" }!, scope: .windows)
        inventory.setExclusions([rule])
        other.window.title = "Quiet"
        let protected = scan(used)
        precondition(TestWindow.titles == 3 && protected.first { $0.title == "Quiet" }?.exclusion == rule)
        TestWindow.fixtures = [active, other]
        precondition(!scan(protected).contains { $0.title == "New" })
        print("PASS  Passive panel checks membership, focus, new windows, recent use, notifications and title rules")
    }

    @MainActor private static func testScanCosts() {
        struct Observation: WindowObservation {
            let reportsCreation: Bool
            let reportsFocus: Bool
        }
        let first = makeWindow(), second = makeWindow()
        defer {
            TestWindow.focused = nil
            first.window.close()
            second.window.close()
        }
        first.window.title = "Keep"
        TestWindow.fixtures = [first, second]
        TestWindow.lists = 0
        TestWindow.titles = 0
        TestWindow.buttons = 0
        let start = Date()
        var observations = 0
        let inventory = Inventory<TestWindow>(observe: { _ in
            observations += 1
            return Observation(reportsCreation: true, reportsFocus: true)
        })
        @discardableResult
        func scan(_ seconds: Double, _ scope: Scope? = nil, changed: Set<pid_t> = [], trusted: Bool = true) -> [Entry]? {
            inventory.scan([.current], at: start.addingTimeInterval(seconds), trusted: trusted,
                           display: scope != nil, scope: scope ?? .windows, changed: changed)
        }
        precondition(scan(0) == nil && inventory.backgroundInterval == 120)
        precondition(scan(30) == nil && inventory.backgroundInterval == 90)
        precondition(scan(60) == nil && scan(90) == nil && inventory.backgroundInterval == 30)
        precondition(TestWindow.lists == 1 && observations == 1)
        scan(120) // Periodic recovery even if no notification arrived.
        precondition(inventory.backgroundInterval == 120)
        scan(150, changed: [getpid()])
        TestWindow.focused = first
        inventory.record(.current, event: start.addingTimeInterval(160), trusted: true)
        precondition(!inventory.needsFocusPolling)
        scan(180)
        precondition(TestWindow.lists == 4)
        let apps = scan(181, .apps)!
        precondition(apps.count == 1 && apps.first?.windowCount == 2)
        precondition(TestWindow.lists == 5 && TestWindow.titles == 0 && TestWindow.buttons == 0)
        let rows = scan(182, .windows)!
        TestWindow.fixtures = [second, first]
        precondition(scan(183, .windows) == rows)
        precondition(TestWindow.titles == 4 && TestWindow.buttons == 4)
        let keep = rows.first { $0.windowTitle == "Keep" }!
        precondition(keep.activity.firstSeen == start && keep.activity.lastUsed == start.addingTimeInterval(160))
        let rule = Exclusion(entry: keep, scope: .windows)
        inventory.setExclusions([rule])
        scan(210) // A title exclusion still needs to find and pin its matches.
        precondition(inventory.backgroundInterval == 30)
        precondition(TestWindow.titles == 6 && TestWindow.buttons == 4)
        first.window.title = "Changed"
        second.window.title = "Keep"
        scan(211, .apps)
        precondition(TestWindow.titles == 7 && TestWindow.buttons == 4)
        second.window.title = "Also changed"
        precondition(scan(212, .windows)!.allSatisfy { !$0.allowsDismiss })
        precondition(observations == 1)
        scan(213, trusted: false)
        precondition(inventory.backgroundInterval == 120)
        precondition(scan(214, .windows)!.filter { $0.scope == .windows }.allSatisfy { $0.activity.lastUsed == nil })
        precondition(observations == 2)

        let fallback = Inventory<TestWindow>(observe: { _ in Observation(reportsCreation: false, reportsFocus: false) })
        let before = TestWindow.lists
        for offset in [0.0, 30.0, 60.0] {
            _ = fallback.scan([.current], at: start.addingTimeInterval(offset), trusted: true, display: false)
        }
        precondition(TestWindow.lists == before + 3)
        precondition(fallback.backgroundInterval == 30)
        fallback.record(.current, event: nil, trusted: true)
        precondition(fallback.needsFocusPolling)
        fallback.record(nil, event: nil, trusted: true)
        precondition(!fallback.needsFocusPolling)
        let full = fallback.scan([.current], at: start, trusted: true, display: true)!
        let buttons = TestWindow.buttons
        _ = fallback.scan([.current], at: start.addingTimeInterval(6), trusted: true, display: true, reusing: full)
        precondition(TestWindow.buttons == buttons + 2)
        print("PASS  Quiet apps, missed notifications, stable snapshots, Apps view, title pinning and permission changes")
    }

    @MainActor private static func testExclusions() {
        let first = makeWindow(), other = makeWindow(), duplicate = makeWindow()
        defer { for fixture in [first, other, duplicate] { fixture.window.close() } }
        first.window.title = "Project"
        other.window.title = "Private unrelated title"
        duplicate.window.title = "Project"
        let now = Date()
        let day = CloseThreshold(minutes: 1440)
        let inventory = Inventory<TestWindow>()
        TestWindow.fixtures = [first, other, duplicate]
        func scan(_ inventory: Inventory<TestWindow>) -> [Entry] {
            inventory.scan([.current], at: now.addingTimeInterval(-90000), trusted: true, display: true)!
        }
        let before = scan(inventory)
        let stale = before.first { $0.windowTitle == "Project" }!
        let app = before.first { $0.scope == .apps }!
        let windowRule = Exclusion(entry: stale, scope: .windows)
        let appRule = Exclusion(entry: app, scope: .apps)
        let suite = "WindowShelfTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try! Exclusion.save([windowRule, appRule], to: defaults)
        let restored = Exclusion.load(from: UserDefaults(suiteName: suite)!)
        precondition(restored == [windowRule, appRule])
        precondition(restored.compactMap(\.windowTitle) == ["Project"])
        let relaunched = Inventory<TestWindow>(exclusions: restored)
        let allProtected = scan(relaunched)
        precondition(allProtected.allSatisfy { !$0.allowsDismiss })
        precondition(CloseReview(visible: allProtected, threshold: day, date: now).candidates.isEmpty)

        inventory.setExclusions([windowRule], pinning: stale)
        let after = scan(inventory)
        precondition(after.filter { $0.scope == .windows && $0.exclusion == windowRule }.count == 2)
        precondition(after.first { $0.scope == .apps }?.allowsDismiss == false)
        precondition(CloseReview(visible: after, threshold: day, date: now).candidates.map(\.title) == [other.title])
        precondition(!inventory.closeReviewed(stale, threshold: day, at: now, trusted: true))
        precondition(inventory.perform(.dismiss, on: stale, trusted: true).error != nil)
        precondition(inventory.perform(.show, on: stale, trusted: true).error == nil)
        TestWindow.focused = nil

        // A different Space, a rename and an old confirmation cannot defeat a rule.
        TestWindow.fixtures = [other]
        _ = scan(inventory)
        first.window.title = "Changed"
        duplicate.window.title = "Changed again"
        TestWindow.fixtures = [first, other, duplicate]
        precondition(scan(inventory).filter { $0.allowsDismiss }.map(\.title) == [other.title])
        precondition(inventory.perform(.dismiss, on: stale, trusted: true).error != nil)
        // A window that started matching *after* the review must stay open too.
        let oldOther = after.first { $0.title == other.title }!
        other.window.title = "Project"
        precondition(!inventory.closeReviewed(oldOther, threshold: day, at: now, trusted: true))
        precondition([first, other, duplicate].allSatisfy(\.exists))
        inventory.setExclusions([])
        precondition(scan(inventory).filter { $0.scope == .windows && $0.allowsDismiss }.count == 3)

        // Pin the selected handle even if the title changed during confirmation.
        inventory.setExclusions([windowRule], pinning: stale)
        precondition(inventory.perform(.dismiss, on: stale, trusted: true).error != nil)
        inventory.setExclusions([appRule])
        precondition(inventory.perform(.dismiss, on: stale, trusted: true).error != nil)
        precondition(!inventory.closeReviewed(stale, threshold: day, at: now, trusted: true))
        // An identically named window in a different bundle remains actionable.
        var unrelated = stale
        unrelated.bundleID = "org.example.unrelated"
        inventory.setExclusions([Exclusion(entry: unrelated, scope: .windows)])
        precondition(scan(inventory).allSatisfy { $0.exclusion == nil })
        try! Exclusion.save([], to: defaults)
        precondition(Exclusion.load(from: defaults).isEmpty)
        print("PASS  Exclusions persist, follow live windows, block stale requests and stay scoped to one app")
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

    // All windows here are in the same place, so only the right ones may close.
    @MainActor private static func testTabs() {
        final class Unsaved: NSObject, NSWindowDelegate {
            func windowShouldClose(_ sender: NSWindow) -> Bool { false }
        }
        let inventory = Inventory<TestWindow>()
        let other = makeWindow()
        func makeTabs() -> [TestWindow] {
            let tabs = [makeWindow(), makeWindow(), makeWindow()]
            for tab in tabs.dropFirst() {
                tab.window.orderOut(nil)
                tabs[0].window.addTabbedWindow(tab.window, ordered: .above)
            }
            precondition(tabs.map(\.window.isVisible) == [true, false, false] && tabs[0].tabCount == 3)
            return tabs
        }
        func rows(_ windows: [TestWindow], seen date: Date = Date()) -> [Entry] {
            TestWindow.fixtures = windows + [other]
            for (index, fixture) in windows.enumerated() { fixture.window.title = "Row \(index)" }
            let entries = inventory.scan([.current], at: date, trusted: true, display: true)!
            return entries.filter { $0.title.hasPrefix("Row") }.sorted { $0.title < $1.title }
        }
        func close(_ entry: Entry) -> Bool { inventory.perform(.dismiss, on: entry, trusted: true).error == nil }

        let tabs = makeTabs(), front = rows(tabs)
        precondition(front.map(\.title) == ["Row 0"] && close(front[0]))
        precondition(!tabs.contains(where: \.exists) && other.window.isVisible)

        // Minimized after the last refresh. Never expand a single-tab close.
        let minimized = makeTabs(), previous = rows(minimized)[0]
        TestWindow.minimized = true
        precondition(close(previous) && minimized.map(\.exists) == [false, true, true])
        TestWindow.minimized = false
        for tab in minimized.dropFirst() { tab.window.close() }

        // A tab that stays open keeps those behind it.
        let unsaved = Unsaved(), mixed = makeTabs()
        for tab in mixed.dropFirst() { tab.window.delegate = unsaved }
        precondition(!close(rows(mixed)[0]) && mixed.map(\.exists) == [false, true, true])
        for tab in mixed.dropFirst() { tab.window.close() }

        // A bulk close keeps a tab that was used since the cutoff.
        let recent = makeTabs(), idle = rows(recent, seen: Date().addingTimeInterval(-90000))[0]
        for tab in recent.dropFirst() {
            TestWindow.focused = tab
            inventory.record(.current, event: Date().addingTimeInterval(-300), trusted: true)
        }
        TestWindow.focused = nil
        precondition(!inventory.closeReviewed(idle, threshold: CloseThreshold(minutes: 1440), at: Date(), trusted: true))
        precondition(recent.map(\.exists) == [false, true, true])
        for tab in recent.dropFirst() { tab.window.close() }

        // A tab behind the front one must remain protected even when it was
        // hidden during the last scan and comes forward during a close loop.
        let protectedTabs = makeTabs()
        TestWindow.minimized = true
        let tabEntries = rows(protectedTabs)
        TestWindow.minimized = false
        inventory.setExclusions(tabEntries.dropFirst().map { Exclusion(entry: $0, scope: .windows) })
        let unprotected = rows(protectedTabs)[0]
        precondition(!close(unprotected) && protectedTabs.map(\.exists) == [false, true, true])
        inventory.setExclusions([])
        for tab in protectedTabs.dropFirst() { tab.window.close() }
        print("PASS  An excluded background tab cannot be closed through its front tab")

        // A minimized window has a row for each tab. Closing one brings the window
        // back, and then the others have to wait until they are in front.
        let separate = makeTabs()
        TestWindow.minimized = true
        let each = rows(separate)
        TestWindow.minimized = false
        precondition(each.count == 3 && close(each[0]) && separate.map(\.exists) == [false, true, true])
        let shown = separate.firstIndex(where: \.window.isVisible)!, waiting = 3 - shown
        precondition(!close(each[waiting]) && close(each[shown]) && separate[waiting].exists)
        precondition(close(each[waiting]) && !separate.contains(where: \.exists) && other.window.isVisible)

        // An app's own tab bar can look the same, but its window closes at once.
        let custom = makeWindow(), bar = NSView()
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.tabGroup)
        bar.setAccessibilityChildren((1...3).map { _ in
            let tab = NSAccessibilityElement()
            tab.setAccessibilitySubrole(.tabButtonSubrole)
            return tab
        })
        custom.window.contentView?.addSubview(bar)
        precondition(custom.tabCount == 3 && close(rows([custom])[0]))
        precondition(!custom.window.isVisible && other.window.isVisible)
        other.window.close()
        print("PASS  Closing all native tabs of a window, except recently used ones, stopping at an open one, minimized windows, and custom tab bars")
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
