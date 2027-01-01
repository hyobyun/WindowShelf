import AppKit
import ApplicationServices
import CoreGraphics

private struct WindowRecord {
    let id = UUID()
    var activity: Activity
    var listed = true
    var exclusionID: UUID?
}

private final class AppRecord<Window: WindowHandle> {
    let id = UUID()
    let app: NSRunningApplication
    var activity: Activity
    var windows: [Window: WindowRecord] = [:]
    private(set) var windowCount: Int?
    private var observation: WindowObservation?
    private var lastScan = Date.distantPast
    private var usedSinceScan = false
    let appKey: String
    let name: String

    init(_ app: NSRunningApplication, firstSeen: Date) {
        self.app = app
        name = app.localizedName ?? app.bundleIdentifier ?? "Application"
        appKey = Exclusion.key(bundleID: app.bundleIdentifier, url: app.bundleURL, name: name)
        activity = Activity(firstSeen: firstSeen)
    }

    var canQuit: Bool { app.bundleIdentifier != "com.apple.finder" }
    var reportsFocus: Bool { observation?.reportsFocus == true }

    func record(_ date: Date, in window: Window) {
        usedSinceScan = true
        windows[window, default: WindowRecord(activity: .init(firstSeen: date))].activity.record(date)
    }

    // Pin a title match to this live handle until it closes or the rule is
    // removed. Dynamic titles must not silently cancel an exclusion.
    func exclusion(for window: Window, title: String? = nil, rules: [Exclusion]) -> Exclusion? {
        if let id = windows[window]?.exclusionID, let pinned = rules.first(where: { $0.id == id }) {
            return pinned
        }
        if rules.contains(where: { $0.windowTitle != nil }) {
            let title = title ?? window.title
            if let match = rules.first(where: { $0.windowTitle == title }) {
                windows[window]?.exclusionID = match.id
                return match
            }
        }
        return rules.first { $0.windowTitle == nil }
    }

    func scan(at now: Date, trusted: Bool, refresh: Bool,
              backgroundRules: [Exclusion], observe: ((pid_t) -> WindowObservation)?) {
        guard trusted else {
            windows.removeAll()
            windowCount = nil
            observation = nil
            return
        }
        // Quiet apps with creation notifications can wait between background
        // checks. Reconcile periodically even if the app misses a notification.
        let trackTitles = backgroundRules.contains { $0.windowTitle != nil }
        if !refresh, !usedSinceScan, !trackTitles, windowCount != nil,
           observation?.reportsCreation == true, (0..<120).contains(now.timeIntervalSince(lastScan)) { return }

        // A timeout should neither erase the history nor offer stale actions.
        windowCount = nil
        guard let current = Window.windows(of: app.processIdentifier) else { return }
        if observation == nil { observation = observe?(app.processIdentifier) }
        lastScan = now
        usedSinceScan = false
        // Keep the dictionaries in place. Rebuilding them randomizes the order
        // of otherwise identical snapshots and makes SwiftUI redraw the list.
        let listed = Set(current)
        windowCount = listed.count
        for window in current where windows[window]?.listed != true {
            windows[window, default: WindowRecord(activity: .init(firstSeen: now))].listed = true
        }
        // Apps leave out windows on other desktops and tabs behind the front one.
        // Keep their history until they close, but don't show them or act on them.
        for (window, info) in windows where !listed.contains(window) {
            if !window.exists { windows[window] = nil }
            else if info.listed { windows[window]?.listed = false }
        }
        // Remember matches even while the panel is closed.
        if trackTitles {
            for window in current { _ = exclusion(for: window, rules: backgroundRules) }
        }
    }

    func entries(scope: Scope, rules: [Exclusion]) -> [Entry] {
        // A hidden tab or another Space may contain a protected window.
        // A saved window rule therefore also prevents quitting the whole app.
        let summary = Entry(
            id: id, owner: id, appName: name, appURL: app.bundleURL,
            windowTitle: nil, minimized: false,
            windowCount: windowCount,
            canDismiss: canQuit, activity: activity, bundleID: app.bundleIdentifier,
            exclusion: rules.first { $0.windowTitle == nil } ?? rules.first
        )
        guard scope == .windows, windowCount != nil else { return [summary] }
        return [summary] + windows.compactMap { window, info in
            guard info.listed, let details = window.details else { return nil }
            return Entry(
                id: info.id, owner: id, appName: name, appURL: summary.appURL,
                windowTitle: details.title, minimized: details.isMinimized,
                windowCount: nil, canDismiss: details.canClose,
                activity: info.activity, bundleID: summary.bundleID,
                exclusion: exclusion(for: window, title: details.title, rules: rules)
            )
        }
    }
}

// What had the focus at the last look.
private struct Focus<Window: WindowHandle> {
    let owner: AppRecord<Window>
    let window: Window?

    // Closed, minimized, hidden or quit since then.
    var isGone: Bool {
        if owner.app.isTerminated || owner.app.isHidden { return true }
        guard let window else { return false }
        return !window.exists || window.isMinimized
    }
}

enum ShelfAction { case show, dismiss }

struct ActionResult {
    var activate: NSRunningApplication?
    var error: String?
}

// Confined to one worker queue. Only immutable snapshots cross to the UI.
final class Inventory<Window: WindowHandle> {
    private var apps: [pid_t: AppRecord<Window>] = [:]
    private var focus: Focus<Window>?
    private var exclusions: [String: [Exclusion]]
    private let observe: ((pid_t) -> WindowObservation)?

    var needsFocusPolling: Bool { focus?.owner.reportsFocus == false }

    init(exclusions: [Exclusion] = [], observe: ((pid_t) -> WindowObservation)? = nil) {
        self.exclusions = Dictionary(grouping: exclusions, by: \.appKey)
        self.observe = observe
    }

    private func rules(for owner: AppRecord<Window>) -> [Exclusion] {
        exclusions[owner.appKey] ?? []
    }

    func setExclusions(_ rules: [Exclusion], pinning entry: Entry? = nil) {
        exclusions = Dictionary(grouping: rules, by: \.appKey)
        // The title may have changed between opening the menu and confirming.
        guard let entry, let title = entry.windowTitle,
              let rule = rules.first(where: { $0.appKey == entry.appKey && $0.windowTitle == title }),
              let owner = apps.values.first(where: { $0.id == entry.owner }),
              let window = owner.windows.first(where: { $0.value.id == entry.id })?.key else { return }
        owner.windows[window]?.exclusionID = rule.id
    }

    private func item(_ app: NSRunningApplication, at date: Date) -> AppRecord<Window> {
        let pid = app.processIdentifier
        if let existing = apps[pid], existing.app.isEqual(app), !existing.app.isTerminated {
            return existing
        }
        let created = AppRecord<Window>(app, firstSeen: date)
        apps[pid] = created
        return created
    }

    // Without an event, this only notes what has the focus. Without an app, such
    // as while WindowShelf is in front, the next window is a new choice.
    func record(_ app: NSRunningApplication?, event: Date?, trusted: Bool) {
        guard let app, !app.isTerminated else {
            focus = nil
            return
        }
        let owner = item(app, at: event ?? Date())
        let window = trusted ? Window.focusedWindow(of: app.processIdentifier) : nil
        let previous = focus
        focus = Focus(owner: owner, window: window)
        guard let event else { return }
        // Closing, minimizing, hiding or quitting brings whatever is behind
        // forward. That input was not use of the window it uncovered.
        if let previous, previous.owner !== owner || previous.window != window, previous.isGone {
            if previous.owner === owner { owner.activity.record(event) }
            return
        }
        owner.activity.record(event)
        if let window { owner.record(event, in: window) }
    }

    func scan(_ running: [NSRunningApplication], at date: Date, trusted: Bool, display: Bool,
              scope: Scope = .windows, changed: Set<pid_t> = []) -> [Entry]? {
        let live = Set(running.map(\.processIdentifier))
        for (pid, owner) in apps where !live.contains(pid) || owner.app.isTerminated { apps[pid] = nil }
        for app in running where !app.isTerminated {
            let owner = item(app, at: date)
            owner.scan(at: date, trusted: trusted, refresh: display || changed.contains(app.processIdentifier),
                       backgroundRules: display && scope == .windows ? [] : rules(for: owner), observe: observe)
        }
        return display ? apps.values.flatMap { $0.entries(scope: scope, rules: rules(for: $0)) } : nil
    }

    func closeReviewed(_ entry: Entry, threshold: CloseThreshold, at date: Date, trusted: Bool) -> Bool {
        guard trusted, threshold.includes(entry, at: date),
              let owner = apps.values.first(where: { $0.id == entry.owner }),
              owner.windowCount != nil, !owner.app.isTerminated,
              let (window, current) = owner.windows.first(where: { $0.value.id == entry.id }),
              current.activity == entry.activity else { return false }
        if owner.app.isActive, Window.focusedWindow(of: owner.app.processIdentifier) == window {
            return false
        }
        // The normal close path re-reads membership and the close button. A tab
        // behind this window may have been used more recently, so check those too.
        return perform(.dismiss, on: entry, trusted: trusted) { threshold.includes($0, at: date) }.error == nil
    }

    func perform(_ action: ShelfAction, on entry: Entry, trusted: Bool,
                 closingTabs include: (Activity) -> Bool = { _ in true }) -> ActionResult {
        let stale = ActionResult(error: "This item is no longer available. The list will refresh.")
        guard let owner = apps.values.first(where: { $0.id == entry.owner }),
              !owner.app.isTerminated else { return stale }
        let applicable = rules(for: owner)
        let protected = ActionResult(error: "WindowShelf is protecting this item. Review Exclusions to allow closing it.")
        if entry.scope == .apps {
            guard owner.id == entry.id else { return stale }
            if action == .show { return ActionResult(activate: owner.app) }
            guard applicable.isEmpty else { return protected }
            guard owner.canQuit, owner.app.terminate() else {
                return ActionResult(error: "\(entry.appName) declined the quit request.")
            }
            return ActionResult()
        }
        let pid = owner.app.processIdentifier
        guard trusted,
              let window = owner.windows.first(where: { $0.value.id == entry.id })?.key,
              let listed = Window.windows(of: pid), listed.contains(window) else { return stale }
        switch action {
        case .show:
            let raised = window.raise()
            return ActionResult(activate: owner.app, error: raised ? nil : "The app couldn’t bring this window forward.")
        case .dismiss:
            // Recheck even when the selection predates a rule or a title change.
            guard owner.exclusion(for: window, rules: applicable) == nil else { return protected }
            // The handle identifies the window. Terminals, players and web pages
            // change their titles all the time without being used.
            guard window.canClose,
                  close(window, tabs: entry.minimized ? 1 : window.tabCount, of: owner, listed: listed, include: include) else {
                return ActionResult(error: "The app didn’t close this window or some of its tabs. Check for an open dialog or use Show.")
            }
            return ActionResult()
        }
    }

    // Each native tab is a window of its own, and only the front one is listed. A
    // click on its close button closes all tabs, but a press through Accessibility
    // closes just that one. Repeat it for each tab that comes forward in its place.
    // Minimized windows list every tab, so there each one closes on its own.
    private func close(_ window: Window, tabs: Int, of owner: AppRecord<Window>, listed: [Window],
                       include: (Activity) -> Bool) -> Bool {
        guard tabs > 1, let position = window.position else { return window.pressClose() }
        let pid = owner.app.processIdentifier
        var front = window, known = listed
        for _ in 1..<tabs {
            _ = front.pressClose()
            // A tab that stays open may be asking about unsaved changes.
            guard wait(2, for: { Window.windows(of: pid)?.contains(front) == false ? true : nil }) != nil else { return false }
            // Nothing comes forward if the app closes all its tabs at once.
            guard let next = wait(0.5, for: {
                Window.windows(of: pid)?.first { !known.contains($0) && $0.position == position }
            }) else { return true }
            // A protected native tab can first appear halfway through closing
            // a group. Never press its button, even if it has no history yet.
            guard owner.exclusion(for: next, rules: rules(for: owner)) == nil else { return false }
            if let info = owner.windows[next], !include(info.activity) { return false }
            known.append(next)
            front = next
        }
        return front.pressClose()
    }

    private func wait<Result>(_ seconds: TimeInterval, for look: () -> Result?) -> Result? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let result = look() { return result }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return nil
    }
}

final class Monitor: NSObject, ObservableObject {
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var exclusions: [Exclusion]
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var refreshing = false
    @Published private(set) var acting = false
    @Published private(set) var now = Date()
    @Published var error: String?
    @Published var scope = Scope.windows {
        didSet { if oldValue != scope { refresh() } }
    }

    let started: Date

    init(started: Date = Date(), exclusions: [Exclusion] = Exclusion.load()) {
        self.started = started
        self.exclusions = exclusions
        inventory = Inventory(exclusions: exclusions, observe: AXWindowObservation.init)
    }

    private static let inputTypes: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                   .leftMouseDragged, .rightMouseDragged, .scrollWheel]
    private let queue = DispatchQueue(label: "WindowShelf.activity", qos: .utility)
    private let inventory: Inventory<LiveWindow>
    private var input = InputSample(start: Date())
    private var timer: Timer?
    private var busy = false
    private var pending = false
    private var focusChanged = true
    private var pollFocus = false
    private var spaceChanged = false
    private var changedApps = Set<pid_t>()
    private var paused = Set<Notification.Name>()
    private var lastScan = Date.distantPast
    weak var window: NSWindow?

    private var displaying: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    #if PREVIEW
    func preview(_ sample: [Entry], trusted: Bool) {
        self.trusted = trusted
        entries = sample
    }
    #endif

    func start() {
        queue.async { LiveWindow.configure() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowChanged),
                                               name: AXWindowObservation.changed, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(workspaceChanged), name: name, object: nil)
        }
        // Let the opening window settle so launch and becoming key share one scan.
        schedule(after: 0.05)
    }

    deinit { timer?.invalidate() }

    @objc private func windowChanged(_ note: Notification) {
        guard paused.isEmpty, let pid = note.object as? pid_t else { return }
        changedApps.insert(pid)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { checkFocusSoon() }
    }

    @objc private func workspaceChanged(_ note: Notification) {
        switch note.name {
        case NSWorkspace.didActivateApplicationNotification:
            checkFocusSoon()
            return
        case NSWorkspace.activeSpaceDidChangeNotification:
            // A Space can reveal existing windows without a creation event.
            spaceChanged = true
            checkFocusSoon()
            return
        case NSWorkspace.screensDidWakeNotification: paused.remove(NSWorkspace.screensDidSleepNotification)
        case NSWorkspace.didWakeNotification: paused.remove(NSWorkspace.willSleepNotification)
        case NSWorkspace.sessionDidBecomeActiveNotification: paused.remove(NSWorkspace.sessionDidResignActiveNotification)
        case NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
             NSWorkspace.sessionDidResignActiveNotification:
            paused.insert(note.name)
            timer?.invalidate()
            timer = nil
            return
        default: return
        }
        if paused.isEmpty {
            ignoreInputSoFar()
            refresh()
        }
    }

    private func checkFocusSoon() {
        focusChanged = true
        if let timer, timer.fireDate.timeIntervalSinceNow > RefreshSchedule.settling {
            schedule(after: RefreshSchedule.settling)
        }
    }

    func panelPresented() {
        guard displaying else { return }
        pending = true
        schedule(after: 0.05)
    }

    // Only one wakeup is outstanding, including the delay for a fresh click.
    private func schedule(after delay: TimeInterval, settled: Bool = false) {
        guard !busy, paused.isEmpty else { return }
        timer?.invalidate()
        let timer = Timer(fire: Date().addingTimeInterval(delay), interval: 0, repeats: false) { [weak self] _ in
            self?.tick(settled: settled)
        }
        timer.tolerance = delay * RefreshSchedule.tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func exclude(_ entry: Entry, scope: Scope) {
        let rule = Exclusion(entry: entry, scope: scope)
        guard !exclusions.contains(where: { $0.appKey == rule.appKey && $0.windowTitle == rule.windowTitle }) else { return }
        updateExclusions(exclusions + [rule], pinning: scope == .windows ? entry : nil)
    }

    func remove(_ rule: Exclusion) {
        updateExclusions(exclusions.filter { $0.id != rule.id })
    }

    private func updateExclusions(_ rules: [Exclusion], pinning entry: Entry? = nil) {
        guard !acting else { return }
        do { try Exclusion.save(rules) } catch {
            self.error = "Couldn’t save the exclusions."
            return
        }
        exclusions = rules
        queue.async { [inventory] in inventory.setExclusions(rules, pinning: entry) }
        refresh()
    }

    func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func refresh() {
        pending = true
        tick()
    }

    // Input for WindowShelf is not use of the window that comes forward next.
    func ignoreInputSoFar() {
        input = InputSample(start: Date())
        focusChanged = true
    }

    private static func include(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != getpid()
    }

    private func advanceClock(to date: Date) {
        // Coalesce crossings when many windows have slightly different ages.
        guard !(0..<5).contains(date.timeIntervalSince(now)) else { return }
        if entries.contains(where: { $0.scope == scope && $0.activity.crossedMinute(from: now, to: date) }) {
            now = date
        }
    }

    private func tick(settled: Bool = false) {
        guard !busy, paused.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        let date = Date()
        // Read elapsed times only. No event taps, key codes, or pointer locations.
        let since = Self.inputTypes.reduce(TimeInterval.infinity) {
            min($0, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $1))
        }
        // A click or key press takes a moment to bring something else forward.
        // Look after that, so it isn't credited to the window it leaves behind.
        if since < RefreshSchedule.settling, !settled, !pending {
            schedule(after: RefreshSchedule.settling, settled: true)
            return
        }
        let display = displaying
        let allowed = AXIsProcessTrusted()
        if allowed != trusted {
            trusted = allowed
            if !allowed { entries.removeAll() }
            pending = true
        }
        let timing = RefreshSchedule(secondsSinceInput: since, sinceScan: date.timeIntervalSince(lastScan),
                                     displaying: display, changed: spaceChanged || !changedApps.isEmpty, requested: pending)
        if display && !timing.scan { advanceClock(to: date) }
        let event = input.consume(at: date, secondsSinceInput: since)
        // Idle ticks don't need a worker dispatch or a focused-window AX call.
        guard timing.scan || focusChanged || pollFocus || event != nil else {
            schedule(after: timing.nextSample)
            return
        }
        focusChanged = false
        let workspace = NSWorkspace.shared
        let app = workspace.frontmostApplication.flatMap { Self.include($0) ? $0 : nil }
        let running = timing.scan ? workspace.runningApplications.filter(Self.include) : []
        let changed = !display && (pending || spaceChanged) ? Set(running.map(\.processIdentifier)) : changedApps
        let scope = self.scope
        if timing.scan {
            lastScan = date
            changedApps.removeAll()
            spaceChanged = false
            if pending && display && !refreshing { refreshing = true }
            pending = false
        }
        busy = true
        queue.async { [inventory] in
            inventory.record(app?.isActive == true ? app : nil, event: event, trusted: allowed)
            let result = timing.scan ? inventory.scan(running, at: date, trusted: allowed, display: display,
                                                      scope: scope, changed: changed) : nil
            let pollFocus = allowed && inventory.needsFocusPolling
            DispatchQueue.main.async {
                self.pollFocus = pollFocus
                if let result, self.displaying, self.paused.isEmpty, scope == self.scope {
                    if result != self.entries {
                        self.now = date
                        self.entries = result
                    } else {
                        self.advanceClock(to: date)
                    }
                }
                self.busy = false
                if self.refreshing { self.refreshing = false }
                if self.pending {
                    self.tick()
                } else {
                    let remaining = max(0.1, timing.nextSample + min(0, date.timeIntervalSinceNow))
                    self.schedule(after: self.focusChanged ? RefreshSchedule.settling : remaining)
                }
            }
        }
    }

    func close(_ review: CloseReview, selected: Set<UUID>) {
        let targets = review.selected(selected)
        guard !acting, !targets.isEmpty else { return }
        acting = true
        closeNext(targets[...], threshold: review.threshold)
    }

    // Return to the main run loop between requests. This lets activity samples
    // and permission changes reach the worker in the middle of a long batch.
    private func closeNext(_ targets: ArraySlice<Entry>, threshold: CloseThreshold,
                           skipped: [Entry] = [], closed: Bool = false) {
        guard let entry = targets.first else {
            // Once a tab of a minimized window closes, the others are listed only
            // while they are in front. Go through them again as long as that helps.
            if closed, !skipped.isEmpty { return closeNext(skipped[...], threshold: threshold) }
            acting = false
            if !skipped.isEmpty {
                let count = skipped.count == 1 ? "1 window" : "\(skipped.count) windows"
                error = "Skipped \(count). Some windows were used in the meantime or could no longer be closed."
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.refresh() }
            return
        }
        queue.async { [inventory] in
            let accepted = inventory.closeReviewed(entry, threshold: threshold, at: Date(),
                                                   trusted: AXIsProcessTrusted())
            DispatchQueue.main.async {
                self.closeNext(targets.dropFirst(), threshold: threshold,
                               skipped: accepted ? skipped : skipped + [entry], closed: closed || accepted)
            }
        }
    }

    func perform(_ action: ShelfAction, on entry: Entry) {
        guard !acting else { return }
        acting = true
        queue.async { [inventory] in
            let result = inventory.perform(action, on: entry, trusted: AXIsProcessTrusted())
            DispatchQueue.main.async {
                self.acting = false
                if let app = result.activate {
                    self.ignoreInputSoFar()
                    app.unhide()
                    NSApp.yieldActivation(to: app)
                    if !app.activate(options: []) {
                        self.error = "Couldn’t activate \(entry.appName)."
                    }
                }
                if let error = result.error { self.error = error }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.refresh() }
            }
        }
    }
}
