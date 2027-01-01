import AppKit
import ApplicationServices
import Combine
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
    private(set) var lastScan = Date.distantPast
    private var usedSinceScan = false
    let appKey: String
    let name: String
    let bundleID: String?
    let appURL: URL?

    init(_ app: NSRunningApplication, firstSeen: Date) {
        self.app = app
        bundleID = app.bundleIdentifier
        appURL = app.bundleURL
        name = app.localizedName ?? bundleID ?? "Application"
        appKey = Exclusion.key(bundleID: bundleID, url: appURL, name: name)
        activity = Activity(firstSeen: firstSeen)
    }

    var canQuit: Bool { bundleID != "com.apple.finder" }
    var reportsFocus: Bool { observation?.reportsFocus == true }
    var reportsCreation: Bool { windowCount != nil && observation?.reportsCreation == true }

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
        if !refresh, !usedSinceScan, !trackTitles, reportsCreation,
           (0..<RefreshSchedule.reconciliation).contains(now.timeIntervalSince(lastScan)) { return }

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

    func entries(scope: Scope, rules: [Exclusion], reusing previous: [UUID: Entry], focused: Window?) -> [Entry] {
        // A hidden tab or another Space may contain a protected window.
        // A saved window rule therefore also prevents quitting the whole app.
        let summary = Entry(
            id: id, owner: id, appName: name, appURL: appURL,
            windowTitle: nil, minimized: false,
            windowCount: windowCount,
            canDismiss: canQuit, activity: activity, bundleID: bundleID,
            exclusion: rules.first { $0.windowTitle == nil } ?? rules.first
        )
        guard scope == .windows, windowCount != nil else { return [summary] }
        return [summary] + windows.compactMap { window, info in
            guard info.listed else { return nil }
            if let row = previous[info.id], window != focused, row.activity == info.activity,
               row.exclusion == summary.exclusion { return row }
            guard let details = window.details else { return nil }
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
    private(set) var backgroundInterval = RefreshSchedule.background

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
        // Callers already checked that the incoming application is alive.
        // Compare the process identities too, since macOS can reuse a PID.
        if let existing = apps[pid], existing.app.isEqual(app) {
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
              scope: Scope = .windows, changed: Set<pid_t> = [], reusing previous: [Entry] = []) -> [Entry]? {
        var live = Set<pid_t>()
        backgroundInterval = RefreshSchedule.reconciliation
        for app in running where !app.isTerminated {
            live.insert(app.processIdentifier)
            let owner = item(app, at: date)
            let rules = rules(for: owner)
            owner.scan(at: date, trusted: trusted, refresh: display || changed.contains(app.processIdentifier),
                       backgroundRules: display && scope == .windows ? [] : rules, observe: observe)
            // Without Accessibility, workspace notifications still cover
            // app launches and exits. A permission change forces a fresh scan.
            guard trusted else { continue }
            // Even a skipped app has a deadline. Other apps' notifications
            // must not keep pushing its recovery scan into the future.
            let next = owner.reportsCreation && !rules.contains(where: { $0.windowTitle != nil })
                ? RefreshSchedule.reconciliation - date.timeIntervalSince(owner.lastScan)
                : RefreshSchedule.background
            backgroundInterval = min(backgroundInterval, next)
        }
        for pid in apps.keys where !live.contains(pid) { apps[pid] = nil }
        guard display else { return nil }
        let rows = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        return apps.values.flatMap { owner in
            let rules = rules(for: owner)
            // Between full passes, still read membership and the active window.
            // A missing notification or focus, or a title rule, needs fresh details.
            let active = focus?.owner === owner
            let reuse = !rows.isEmpty && owner.reportsCreation && owner.reportsFocus &&
                !changed.contains(owner.app.processIdentifier) && (!active || focus?.window != nil) &&
                !rules.contains(where: { $0.windowTitle != nil })
            return owner.entries(scope: scope, rules: rules, reusing: reuse ? rows : [:],
                                 focused: active ? focus?.window : nil)
        }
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
            // A minimized row represents just one tab. A later restore must
            // never expand that selection to include its siblings.
            guard window.canClose,
                  close(window, tabs: entry.minimized || window.isMinimized ? 1 : window.tabCount,
                        of: owner, listed: listed, include: include) else {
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

// Only the elapsed-time labels observe this clock. Notify the whole panel
// when elapsed time changes which rows or close candidates it should offer.
final class ShelfClock: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private(set) var now = Date()
    private(set) var latest: Entry?
    var idle = IdleFilter.all
    var threshold = CloseThreshold(minutes: CloseThreshold.defaultMinutes)

    func advance(to date: Date, latest: Entry?, labelsChanged: Bool) {
        if labelsChanged { objectWillChange.send() }
        now = date
        self.latest = latest
    }
}

final class Monitor: NSObject, ObservableObject {
    private(set) var entries: [Entry] = []
    @Published private(set) var exclusions: [Exclusion]
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var refreshing = false
    @Published private(set) var acting = false
    let clock = ShelfClock()
    var now: Date { clock.now }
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
    // Read elapsed times only. No event taps, key codes, or pointer locations.
    private static func inputAge() -> TimeInterval {
        inputTypes.reduce(TimeInterval.infinity) {
            min($0, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $1))
        }
    }

    // While the panel is hidden and focus notifications are available, the
    // worker can check for new input without waking the AppKit run loop.
    private final class IdleTimer {
        private let source: DispatchSourceTimer

        init(queue: DispatchQueue, trusted: Bool, lastScan: Date, interval: TimeInterval,
             wake: @escaping (IdleTimer) -> Void) {
            let period = RefreshSchedule.quiet
            source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let elapsed = Date().timeIntervalSince(lastScan)
                // Return to the main scheduler in time for the scan deadline.
                guard elapsed < 0 || elapsed + period >= interval ||
                      Monitor.inputAge() < 5 || AXIsProcessTrusted() != trusted else { return }
                self.source.cancel()
                DispatchQueue.main.async { wake(self) }
            }
            let leeway = DispatchTimeInterval.milliseconds(Int(RefreshSchedule.tolerance(for: period) * 1000))
            source.schedule(deadline: .now() + period, repeating: period, leeway: leeway)
            source.activate()
        }

        deinit { source.cancel() }
    }

    private let queue = DispatchQueue(label: "WindowShelf.activity", qos: .utility)
    private let inventory: Inventory<LiveWindow>
    private var input = InputSample(start: Date())
    private var timer: Timer?
    private var idleTimer: IdleTimer?
    private var busy = false
    private var pending = false
    private var focusChanged = true
    private var pollFocus = false
    private var spaceChanged = false
    private var changedApps = Set<pid_t>()
    private var paused = Set<Notification.Name>()
    private var lastScan = Date.distantPast
    private var lastFullScan = Date.distantPast
    private var backgroundInterval = RefreshSchedule.background
    weak var window: NSWindow?

    private var displaying: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    #if PREVIEW
    func preview(_ sample: [Entry], trusted: Bool) {
        self.trusted = trusted
        applySnapshot(sample, at: Date())
    }
    #endif

    func start() {
        queue.async { LiveWindow.configure() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowChanged),
                                               name: AXWindowObservation.changed, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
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
        else if idleTimer != nil { schedule(after: RefreshSchedule.settling) }
    }

    @objc private func workspaceChanged(_ note: Notification) {
        switch note.name {
        case NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification:
            backgroundInterval = min(backgroundInterval, RefreshSchedule.background)
            if idleTimer != nil { schedule(after: RefreshSchedule.settling) }
            return
        case NSWorkspace.didActivateApplicationNotification:
            backgroundInterval = min(backgroundInterval, RefreshSchedule.background)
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
            idleTimer = nil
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
        if idleTimer != nil || (timer?.fireDate.timeIntervalSinceNow ?? 0) > RefreshSchedule.settling {
            schedule(after: RefreshSchedule.settling)
        }
    }

    func panelPresented() {
        guard displaying else { return }
        pending = true
        schedule(after: 0.05)
    }

    // Keep the quiet timer installed across idle ticks. A scan, input or
    // earlier deadline replaces it, so there is only ever one timer.
    private func schedule(after delay: TimeInterval, settled: Bool = false) {
        guard !busy, paused.isEmpty else { return }
        idleTimer = nil
        let repeatable = delay == RefreshSchedule.quiet
        if repeatable, !pollFocus, !focusChanged, !pending, changedApps.isEmpty, !spaceChanged, !displaying {
            timer?.invalidate()
            timer = nil
            idleTimer = IdleTimer(queue: queue, trusted: trusted, lastScan: lastScan,
                                  interval: backgroundInterval) { [weak self] fired in
                // A manual refresh, focus change or sleep may have superseded it.
                guard let self, self.idleTimer === fired else { return }
                self.tick()
            }
            return
        }
        if repeatable, let timer, timer.isValid, timer.timeInterval == delay { return }
        timer?.invalidate()
        let timer = Timer(fire: Date().addingTimeInterval(delay), interval: delay, repeats: repeatable) { [weak self] _ in
            self?.tick(settled: settled)
        }
        timer.tolerance = RefreshSchedule.tolerance(for: delay)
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
        app.activationPolicy == .regular && app.processIdentifier != getpid()
    }

    func applySnapshot(_ result: [Entry], at date: Date) {
        guard entries != result else { return advanceClock(to: date) }
        let latest = Entry.continuingUse(from: entries, to: result, in: scope, at: date)
        if latest == nil { objectWillChange.send() }
        // Always retain exact timestamps for sorting, filters and reviews.
        entries = result
        if let latest {
            advanceClock(to: date, latest: latest)
        } else {
            clock.advance(to: date, latest: nil, labelsChanged: true)
        }
    }

    private func advanceClock(to date: Date, latest: Entry? = nil) {
        // Coalesce crossings when many windows have slightly different ages.
        let before = now
        guard latest != nil || !(0..<5).contains(date.timeIntervalSince(before)) else { return }
        let scope = self.scope
        let cutoff = entries.contains { entry in
            entry.scope == scope && entry.crossesCutoff(from: before, to: date, idle: clock.idle, close: clock.threshold)
        }
        if cutoff { objectWillChange.send() }
        let labelsChanged = latest != nil || entries.contains {
            $0.scope == scope && $0.activity.labelChanged(from: before, to: date)
        }
        clock.advance(to: date, latest: latest ?? clock.latest, labelsChanged: labelsChanged)
    }

    private func tick(settled: Bool = false) {
        guard !busy, paused.isEmpty else { return }
        idleTimer = nil
        let date = Date()
        let since = Self.inputAge()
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
            if !allowed { applySnapshot([], at: date) }
            pending = true
        }
        let event = input.consume(at: date, secondsSinceInput: since)
        if event != nil && allowed { backgroundInterval = min(backgroundInterval, RefreshSchedule.background) }
        let continuous = settled && since < RefreshSchedule.settling && !pollFocus && !focusChanged
        let sinceFullScan = date.timeIntervalSince(lastFullScan)
        let timing = RefreshSchedule(secondsSinceInput: since, sinceScan: date.timeIntervalSince(lastScan),
                                     displaying: display, changed: spaceChanged || !changedApps.isEmpty,
                                     requested: pending, continuous: continuous, backgroundInterval: backgroundInterval,
                                     sinceFullScan: sinceFullScan)
        if display && !timing.scan { advanceClock(to: date) }
        // Idle ticks don't need a worker dispatch or a focused-window AX call.
        guard timing.scan || focusChanged || pollFocus || event != nil else {
            schedule(after: timing.nextSample)
            return
        }
        timer?.invalidate()
        timer = nil
        let workspace = NSWorkspace.shared
        let app = workspace.frontmostApplication
        focusChanged = false
        let running = timing.scan ? workspace.runningApplications : []
        let refreshAll = !display && (pending || spaceChanged)
        let changed = changedApps
        let scope = self.scope
        let reuse = timing.scan && display && scope == .windows && !pending && !spaceChanged &&
            window?.isKeyWindow == false && (0..<RefreshSchedule.background).contains(sinceFullScan)
        let previous = reuse ? entries : []
        if timing.scan {
            lastScan = date
            if !reuse { lastFullScan = display ? date : .distantPast }
            backgroundInterval = RefreshSchedule.reconciliation
            changedApps.removeAll()
            spaceChanged = false
            if pending && display && !refreshing { refreshing = true }
            pending = false
        }
        busy = true
        queue.async { [inventory] in
            // Inspect the running applications once on the worker. Recheck
            // activation here in case focus changed while this was queued.
            let active = app?.isActive == true ? app : nil
            inventory.record(active.flatMap { Self.include($0) ? $0 : nil }, event: event, trusted: allowed)
            let result: [Entry]?
            if timing.scan {
                let apps = running.filter(Self.include)
                let dirty = refreshAll ? Set(apps.map(\.processIdentifier)) : changed
                result = inventory.scan(apps, at: date, trusted: allowed, display: display,
                                        scope: scope, changed: dirty, reusing: previous)
            } else {
                result = nil
            }
            let pollFocus = allowed && inventory.needsFocusPolling
            let interval = inventory.backgroundInterval
            DispatchQueue.main.async {
                self.pollFocus = pollFocus
                if timing.scan { self.backgroundInterval = min(self.backgroundInterval, interval) }
                if let result, self.displaying, self.paused.isEmpty, scope == self.scope {
                    self.applySnapshot(result, at: date)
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
