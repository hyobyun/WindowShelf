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

        let day = CloseThreshold(minutes: CloseThreshold.defaultMinutes)
        precondition(day.label == "24 hours" && day.minutes == 1440)
        precondition(CloseThreshold(minutes: -1) == day)
        precondition(CloseThreshold(minutes: 1).label == "1 minute")
        precondition(CloseThreshold(minutes: 10080).label == "7 days")
        precondition(CloseThreshold(amount: " 24 ", unit: .hours) == day)
        precondition(CloseThreshold(amount: "1", unit: .days) == day)
        precondition(CloseThreshold(amount: "90", unit: .minutes)?.minutes == 90)
        precondition(CloseThreshold(amount: "0", unit: .minutes) == nil)
        precondition(CloseThreshold(amount: "-4", unit: .hours) == nil)
        precondition(CloseThreshold(amount: "0.2", unit: .hours) == nil)
        precondition(CloseThreshold(amount: "999999999999999999", unit: .days) == nil)
        precondition(CloseThreshold(amount: "365", unit: .days)?.minutes == 525600)
        precondition(CloseThreshold(amount: "366", unit: .days) == nil)
        precondition(!day.includes(unknown, at: start.addingTimeInterval(86400)))
        precondition(day.includes(unknown, at: start.addingTimeInterval(86401)))
        let exactly = start.addingTimeInterval(60)
        let minute = CloseThreshold(minutes: 1)
        let quarter = start.addingTimeInterval(900)
        precondition(!unknown.activity.labelChanged(from: start, to: start.addingTimeInterval(59)))
        precondition(unknown.activity.labelChanged(from: start.addingTimeInterval(59), to: exactly))
        precondition(!unknown.activity.labelChanged(from: exactly, to: exactly.addingTimeInterval(0.1)))
        precondition(unknown.activity.labelChanged(from: now, to: start))
        precondition(!unknown.activity.labelChanged(from: now, to: now.addingTimeInterval(3599)))
        precondition(unknown.activity.labelChanged(from: now, to: now.addingTimeInterval(3600)))
        precondition(!unknown.crossesCutoff(from: start, to: exactly, idle: .all, close: minute))
        precondition(unknown.crossesCutoff(from: exactly, to: exactly.addingTimeInterval(0.1), idle: .all, close: minute))
        precondition(!unknown.crossesCutoff(from: exactly, to: exactly.addingTimeInterval(1), idle: .quarter, close: minute))
        precondition(unknown.crossesCutoff(from: start, to: quarter, idle: .quarter, close: day))
        precondition(unknown.crossesCutoff(from: quarter, to: start, idle: .quarter, close: day))
        precondition(app.crossesCutoff(from: start, to: quarter, idle: .quarter, close: day))
        precondition(!app.crossesCutoff(from: start, to: now, idle: .all, close: day))
        let disabled = Entry(id: UUID(), owner: UUID(), appName: "Notes", appURL: nil,
                             windowTitle: "Sheet", minimized: false, windowCount: nil,
                             canDismiss: false, activity: unknown.activity)
        let old = item("Also old", unknown.activity)
        precondition(!disabled.crossesCutoff(from: start, to: now, idle: .all, close: day))
        let visible = [app, unknown, recent, disabled, old]
        let review = CloseReview(visible: visible, threshold: day, date: now)
        precondition(review.candidates == [unknown, old])
        precondition(review.selected([app.id, recent.id, old.id]) == [old])
        precondition(review.selected([]).isEmpty)
        let search = visible.filter { $0.matches("untitled") }
        precondition(CloseReview(visible: search, threshold: day, date: now).candidates == [unknown])
        print("PASS  Close cutoff, custom units, selection, filtered scope, eligibility and strict boundary")

        var active = recent
        active.activity.record(now.addingTimeInterval(-10))
        var typed = active
        typed.activity.record(now.addingTimeInterval(-1))
        func continued(_ before: [Entry], _ after: [Entry]) -> Entry? {
            Entry.continuingUse(from: before, to: after, in: .windows, at: now)
        }
        precondition(continued([unknown, active], [unknown, typed]) == typed)
        precondition(continued([recent], [typed]) == nil) // An idle row became active.
        precondition(continued([typed], [active]) == nil)
        precondition(continued([active], [typed, unknown]) == nil)
        precondition(continued([active], [item("Renamed", typed.activity)]) == nil)
        var protected = typed
        protected.exclusion = Exclusion(entry: protected, scope: .windows)
        precondition(continued([active], [protected]) == nil)
        for seconds in [-10.0, -5] {
            var other = old
            other.activity.record(now.addingTimeInterval(seconds))
            precondition(continued([active, other], [typed, other]) == nil)
        }
        print("PASS  Continuing input updates the newest timestamp, ties and list changes require a refresh")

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
        func schedule(_ idle: Double, _ elapsed: Double, displaying: Bool = true,
                      changed: Bool = false, requested: Bool = false) -> RefreshSchedule {
            RefreshSchedule(secondsSinceInput: idle, sinceScan: elapsed, displaying: displaying,
                            changed: changed, requested: requested)
        }
        precondition(!schedule(0, 5).scan && schedule(0, 6).scan)
        precondition(!schedule(0, 6, displaying: false).scan && schedule(0, 30, displaying: false).scan)
        precondition(!schedule(60, 6).scan && schedule(60, 6, changed: true).scan)
        precondition(schedule(60, 30).scan && schedule(60, 1, requested: true).scan)
        precondition(schedule(60, 29).nextSample == 1 && schedule(60, -5).scan)
        let quiet = schedule(120, 0).nextSample
        precondition(quiet > schedule(1, 0).nextSample)
        let continuous = RefreshSchedule(secondsSinceInput: 0.1, sinceScan: 1, displaying: false,
                                         changed: false, requested: false, continuous: true).nextSample
        precondition(continuous > schedule(0.1, 1).nextSample)
        let settling = RefreshSchedule.settling
        let burst = continuous + RefreshSchedule.tolerance(for: continuous) + settling + RefreshSchedule.tolerance(for: settling)
        precondition(burst < 3)
        func quietScan(_ elapsed: TimeInterval, changed: Bool = false) -> RefreshSchedule {
            RefreshSchedule(secondsSinceInput: 200, sinceScan: elapsed, displaying: false,
                            changed: changed, requested: false, backgroundInterval: 120)
        }
        precondition(!quietScan(30).scan && quietScan(30, changed: true).scan)
        precondition(quietScan(119).nextSample == 1 && quietScan(120).scan)
        // An intermediate check while typing must not delay the next full scan.
        for age in [0.0, 600.0] {
            let partial = RefreshSchedule(secondsSinceInput: age, sinceScan: 1, displaying: true,
                                          changed: false, requested: false, sinceFullScan: 29.5)
            precondition(!partial.scan && partial.nextSample == 0.5)
            precondition(RefreshSchedule(secondsSinceInput: age, sinceScan: 2, displaying: true,
                                         changed: false, requested: false, sinceFullScan: 30).scan)
        }
        // First input just after a quiet tick must still count at maximum tolerance.
        let wait = quiet + RefreshSchedule.tolerance(for: quiet)
        precondition(wait < 3 && abs(quiet * 11 - RefreshSchedule.background) < 0.0001)
        precondition(sample(103 + wait, wait - 0.1) != nil)
        print("PASS  Adaptive input timing, visible and unattended scans, explicit refresh and clock changes")
        print("PASS  Idle labels, activity clock, stale input, search, thresholds and ordering")
    }
}
