import Foundation

@main
enum ActivityTests {
    static func main() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let now = start.addingTimeInterval(90000)
        var age = Activity(firstSeen: start)

        precondition(age.lastUsed == nil)
        precondition(age.reference == start)
        precondition(age.label(at: start) == "Just seen")
        precondition(age.label(at: now) == "≥ 1d 1h")
        precondition(age.idle(at: start.addingTimeInterval(-100)) == 0)
        age.record(start.addingTimeInterval(-1))
        precondition(age.lastUsed == nil)

        func item(_ title: String?, _ age: Activity) -> Entry {
            Entry(id: UUID(), owner: UUID(), appName: "Notes", appURL: nil, windowTitle: title,
                  minimized: false, windowCount: nil, canDismiss: true, activity: age)
        }
        let unknown = item("An untitled note", age)
        let app = item(nil, age)
        let last = now.addingTimeInterval(-3600)
        age.record(last)
        age.record(start)
        precondition(age.lastUsed == last)
        precondition(age.label(at: now) == "1h 0m ago")
        let recent = item("Another note", age)

        precondition(unknown.visible(in: .windows, query: "untitled", idle: .day, now: now))
        precondition(!unknown.visible(in: .windows, query: "", idle: .week, now: now))
        precondition(!unknown.visible(in: .apps, query: "", idle: .all, now: now))
        precondition(app.visible(in: .apps, query: "NOTES", idle: .day, now: now))
        precondition(!app.visible(in: .windows, query: "", idle: .all, now: now))
        precondition(recent.visible(in: .windows, query: "notes", idle: .hour, now: now))
        precondition(!recent.visible(in: .windows, query: "abc", idle: .hour, now: now))
        precondition(!recent.visible(in: .windows, query: "", idle: .afternoon, now: now))
        precondition(!recent.visible(in: .windows, query: "", idle: .hour, now: now.addingTimeInterval(-1)))
        precondition(Entry.ordered([recent, unknown], oldestFirst: true) == [unknown, recent])
        precondition(Entry.ordered([unknown, recent], oldestFirst: false) == [recent, unknown])
        precondition(Entry.ordered([unknown, item("A", app.activity)], oldestFirst: true).first?.title == "A")

        var input = InputSample(start: start)
        func sample(_ interval: Double, _ seconds: Double) -> Date? {
            input.consume(at: start.addingTimeInterval(interval), secondsSinceInput: seconds)
        }
        precondition(sample(1, 2) == nil) // no history before launch
        precondition(sample(2, 0.5) == start.addingTimeInterval(1.5))
        precondition(sample(3, 1.5) == nil) // same event
        precondition(sample(4, 0) == start.addingTimeInterval(4))
        precondition(sample(100, 15) == nil) // long gap
        precondition(sample(101, .infinity) == nil)
        precondition(sample(102, .nan) == nil)
        precondition(sample(103, -1) == nil)
        print("PASS  Idle labels, activity clock, stale input, search, thresholds and ordering")
    }
}
