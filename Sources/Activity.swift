import Foundation

enum Scope: String, CaseIterable, Identifiable {
    case windows = "Windows"
    case apps = "Apps"
    var id: Self { self }
}

enum IdleFilter: String, CaseIterable, Identifiable {
    case all = "Any time"
    case quarter = "15 minutes"
    case hour = "1 hour"
    case afternoon = "4 hours"
    case day = "1 day"
    case week = "1 week"

    var id: Self { self }
    var seconds: TimeInterval {
        switch self {
        case .all: return 0
        case .quarter: return 900
        case .hour: return 3600
        case .afternoon: return 14400
        case .day: return 86400
        case .week: return 604800
        }
    }
}

struct Activity: Equatable {
    let firstSeen: Date
    private(set) var lastUsed: Date?

    var reference: Date { lastUsed ?? firstSeen }

    mutating func record(_ date: Date) {
        if date >= reference { lastUsed = date }
    }

    func idle(at now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(reference))
    }

    func labelChanged(from previous: Date, to now: Date) -> Bool {
        let before = idle(at: previous), after = idle(at: now)
        let unit: TimeInterval = min(before, after) < 86400 ? 60 : 3600
        return (before / unit).rounded(.down) != (after / unit).rounded(.down)
    }

    func label(at now: Date) -> String {
        let seconds = Int(idle(at: now))
        let duration: String
        switch seconds {
        case ..<60: return lastUsed == nil ? "Just seen" : "Just now"
        case ..<3600: duration = "\(seconds / 60)m"
        case ..<86400: duration = "\(seconds / 3600)h \(seconds % 3600 / 60)m"
        default: duration = "\(seconds / 86400)d \(seconds % 86400 / 3600)h"
        }
        return lastUsed == nil ? "≥ \(duration)" : "\(duration) ago"
    }

    var detail: String {
        let date = reference.formatted(date: .abbreviated, time: .standard)
        return lastUsed == nil ? "No use observed since first seen on \(date)" : "Last used on \(date)"
    }
}

// Only titles explicitly chosen for an exclusion are saved. A bundle ID
// survives app updates and moves. Unbundled apps fall back to path or name.
struct Exclusion: Identifiable, Codable, Equatable {
    let id: UUID
    let appKey: String
    let appName: String
    let windowTitle: String?

    init(entry: Entry, scope: Scope) {
        id = UUID()
        appKey = entry.appKey
        appName = entry.appName
        windowTitle = scope == .windows ? entry.windowTitle : nil
    }

    static func key(bundleID: String?, url: URL?, name: String) -> String {
        if let bundleID, !bundleID.isEmpty { return "bundle/" + bundleID }
        if let url { return "path/" + url.standardizedFileURL.path }
        return "name/" + name
    }

    private static let storageKey = "windowShelfExclusions"
    static func load(from defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        return (try? PropertyListDecoder().decode([Self].self, from: data)) ?? []
    }

    static func save(_ rules: [Self], to defaults: UserDefaults = .standard) throws {
        defaults.set(try PropertyListEncoder().encode(rules), forKey: storageKey)
    }
}

struct Entry: Identifiable, Equatable {
    let id: UUID
    let owner: UUID
    let appName: String
    let appURL: URL?
    let windowTitle: String?
    let minimized: Bool
    let windowCount: Int?
    let canDismiss: Bool
    var activity: Activity

    var bundleID: String?
    var exclusion: Exclusion?
    var appKey: String { Exclusion.key(bundleID: bundleID, url: appURL, name: appName) }
    var allowsDismiss: Bool { canDismiss && exclusion == nil }

    var scope: Scope { windowTitle == nil ? .apps : .windows }
    var title: String { windowTitle ?? appName }
    var subtitle: String {
        if scope == .windows { return minimized ? "\(appName) · Minimized" : appName }
        guard let count = windowCount else { return "Window count unavailable" }
        return count == 1 ? "1 window" : "\(count) windows"
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query) || appName.localizedStandardContains(query)
    }

    func visible(in scope: Scope, query: String, idle: IdleFilter, now: Date) -> Bool {
        self.scope == scope && matches(query) && activity.idle(at: now) >= idle.seconds
    }

    // Idle filters are inclusive. Close cutoffs are strict and can change
    // eligibility even between two identical age labels.
    func crossesCutoff(from previous: Date, to now: Date, idle: IdleFilter, close: CloseThreshold) -> Bool {
        let before = activity.idle(at: previous) >= idle.seconds
        let after = activity.idle(at: now) >= idle.seconds
        return before != after || (after && close.includes(self, at: previous) != close.includes(self, at: now))
    }

    // Continuing to type in the newest row can't change its position or
    // eligibility while it stays younger than the shortest cutoff (one minute).
    // Fall back to a full list update for ties, new targets or metadata changes.
    static func continuingUse(from old: [Self], to new: [Self], in scope: Scope, at date: Date) -> Self? {
        guard old.count == new.count else { return nil }
        var latestOther = Date.distantPast
        var previous: Date?
        var changed: Self?
        for (before, after) in zip(old, new) {
            guard before.id == after.id else { return nil }
            guard before.scope == scope else { continue }
            if before == after {
                latestOther = max(latestOther, before.activity.reference)
                continue
            }
            var updated = before
            updated.activity = after.activity
            guard changed == nil, updated == after, let used = before.activity.lastUsed,
                  let next = after.activity.lastUsed, next > used, before.activity.idle(at: date) < 60 else { return nil }
            previous = used
            changed = after
        }
        guard let previous, previous > latestOther else { return nil }
        return changed
    }

    static func ordered(_ entries: [Self], oldestFirst: Bool) -> [Self] {
        entries.sorted { a, b in
            if a.activity.reference != b.activity.reference {
                return oldestFirst ? a.activity.reference < b.activity.reference
                                   : a.activity.reference > b.activity.reference
            }
            let name = a.appName.localizedStandardCompare(b.appName)
            if name != .orderedSame { return name == .orderedAscending }
            let title = a.title.localizedStandardCompare(b.title)
            if title != .orderedSame { return title == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
    }
}

// Input timing and inventory scans share one timer. A visible but unattended
// panel can advance its clock without re-reading every window's controls.
struct RefreshSchedule {
    static let settling: TimeInterval = 0.3
    static let background: TimeInterval = 30
    static let reconciliation: TimeInterval = 120
    // Fit eleven checks into a background scan period. Ten would leave
    // no room for scheduling delays before an input sample becomes stale.
    static let quiet = background / 11
    static func tolerance(for delay: TimeInterval) -> TimeInterval { min(0.125, delay * 0.1) }
    let scan: Bool
    let nextSample: TimeInterval

    init(secondsSinceInput age: TimeInterval, sinceScan elapsed: TimeInterval,
         displaying: Bool, changed: Bool, requested: Bool, continuous: Bool = false,
         backgroundInterval: TimeInterval = background, sinceFullScan full: TimeInterval = 0) {
        let remaining: TimeInterval
        if displaying {
            let period: TimeInterval = age < 15 || changed ? 6 : Self.background
            remaining = min(period - elapsed, Self.background - full)
        } else {
            let period = changed ? min(Self.background, backgroundInterval) : backgroundInterval
            remaining = period - elapsed
        }
        scan = requested || elapsed < 0 || remaining <= 0
        // Leave room for tolerance and the extra settling check within the
        // three-second freshness limit, even during sustained input.
        let interval: TimeInterval = age >= 5 ? Self.quiet : (continuous ? Self.quiet - Self.settling : 1)
        nextSample = scan ? interval : min(interval, remaining)
    }
}

// Events that predate launch, or arrive after a long gap such as sleep, are
// poor evidence of use of the currently focused window.
struct InputSample {
    private var previous: Date

    init(start: Date) { previous = start }

    mutating func consume(at now: Date, secondsSinceInput: TimeInterval) -> Date? {
        defer { previous = now }
        guard secondsSinceInput.isFinite, (0...3).contains(secondsSinceInput) else { return nil }
        let event = now.addingTimeInterval(-secondsSinceInput)
        return event > previous ? event : nil
    }
}

// Persist just the cutoff in minutes. An invalid preference falls back to a day.
struct CloseThreshold: Equatable {
    enum Unit: String, CaseIterable {
        case minutes, hours, days
        var multiplier: Int {
            switch self {
            case .minutes: return 1
            case .hours: return 60
            case .days: return 1440
            }
        }
    }

    static let defaultMinutes = 24 * 60
    static let presets = [15, 60, 240, 720, defaultMinutes, 2880, 10080]
    static let range = 1...(365 * 1440)
    let minutes: Int

    init(minutes: Int) {
        self.minutes = Self.range.contains(minutes) ? minutes : Self.defaultMinutes
    }

    init?(amount: String, unit: Unit) {
        guard let value = Int(amount.trimmingCharacters(in: .whitespacesAndNewlines)),
              value > 0, value <= Self.range.upperBound / unit.multiplier else { return nil }
        minutes = value * unit.multiplier
    }

    var unit: Unit {
        if minutes > 2880 && minutes.isMultiple(of: 1440) { return .days }
        return minutes.isMultiple(of: 60) ? .hours : .minutes
    }
    var amount: Int { minutes / unit.multiplier }
    var label: String {
        let plural = unit.rawValue
        return "\(amount) \(amount == 1 ? String(plural.dropLast()) : plural)"
    }

    func includes(_ activity: Activity, at now: Date) -> Bool {
        activity.idle(at: now) > Double(minutes * 60)
    }

    func includes(_ entry: Entry, at now: Date) -> Bool {
        entry.scope == .windows && entry.allowsDismiss && includes(entry.activity, at: now)
    }
}

// Freeze both the cutoff and the exact set shown. A later refresh cannot
// silently add newly eligible windows to a confirmation already in progress.
struct CloseReview: Identifiable {
    let id = UUID()
    let threshold: CloseThreshold
    let date: Date
    let candidates: [Entry]

    init(visible: [Entry], threshold: CloseThreshold, date: Date) {
        self.threshold = threshold
        self.date = date
        candidates = visible.filter { threshold.includes($0, at: date) }
    }

    func selected(_ ids: Set<UUID>) -> [Entry] {
        candidates.filter { ids.contains($0.id) }
    }
}
