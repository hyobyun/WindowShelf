import AppKit
import SwiftUI

// Renders only sample data to an offscreen view. No access to user windows.
@main
enum Preview {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let sample: [(String, String, Int, Bool, String)] = [
            ("Preview", "Cabin plans.pdf", 291600, false, "/System/Applications/Preview.app"),
            ("Safari", "Getting around Kyoto", 108800, true, "/Applications/Safari.app"),
            ("Notes", "Packing list", 30000, false, "/System/Applications/Notes.app"),
            ("Finder", "Downloads", 7300, true, "/System/Library/CoreServices/Finder.app"),
            ("Safari", "National Park Service", 2700, true, "/Applications/Safari.app"),
            ("TextEdit", "Meeting notes.txt", 30, true, "/System/Applications/TextEdit.app")
        ]
        for (name, trusted, dark) in [("windows", true, false), ("dark", true, true), ("onboarding", false, false)] {
            let monitor = Monitor()
            let entries = sample.map { app, title, seconds, used, path in
                let date = monitor.now.addingTimeInterval(TimeInterval(-seconds))
                var activity = Activity(firstSeen: date)
                if used { activity.record(date) }
                return Entry(id: UUID(), owner: UUID(), appName: app, appURL: URL(fileURLWithPath: path),
                             windowTitle: title, minimized: app == "Notes", windowCount: nil,
                             canDismiss: true, activity: activity)
            }
            monitor.preview(entries, trusted: trusted)
            let host = NSHostingView(rootView: ShelfView(monitor: monitor)
                .background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = URL(fileURLWithPath: ".build/\(name).png")
            try rep.representation(using: .png, properties: [:])!.write(to: file)
        }
    }
}
