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

struct Entry: Identifiable, Equatable {
    let id: UUID
    let owner: UUID
    let appName: String
    let appURL: URL?
    let windowTitle: String?
    let minimized: Bool
    let windowCount: Int?
    let canDismiss: Bool
    let activity: Activity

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
