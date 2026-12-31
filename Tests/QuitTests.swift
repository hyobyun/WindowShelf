import AppKit

// A child created for this test is the only application we may ask to quit.
@main
enum QuitTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.last == "--fixture" {
            // Exit on our own even if the parent fails.
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { NSApp.terminate(nil) }
            app.run()
            return
        }

        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--fixture"]
        try child.run()
        let deadline = Date().addingTimeInterval(5)
        while child.isRunning && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            guard let target = NSRunningApplication(processIdentifier: child.processIdentifier),
                  target.isFinishedLaunching, let binary = target.executableURL,
                  binary.resolvingSymlinksInPath() == child.executableURL?.resolvingSymlinksInPath() else { continue }
            let inventory = Inventory<LiveWindow>()
            let rows = inventory.scan([target], at: Date(), trusted: false, display: true)!
            precondition(rows.count == 1 && rows[0].scope == .apps)
            let appRule = Exclusion(entry: rows[0], scope: .apps)
            let window = Entry(id: UUID(), owner: rows[0].owner, appName: rows[0].appName, appURL: rows[0].appURL,
                               windowTitle: "Protected", minimized: false, windowCount: nil,
                               canDismiss: true, activity: rows[0].activity, bundleID: rows[0].bundleID)
            for rule in [appRule, Exclusion(entry: window, scope: .windows)] {
                inventory.setExclusions([rule])
                precondition(inventory.perform(.dismiss, on: rows[0], trusted: false).error != nil)
                precondition(child.isRunning)
            }
            inventory.setExclusions([])
            print("PASS  App and window exclusions both prevent Quit, including without Accessibility")
            precondition(inventory.perform(.dismiss, on: rows[0], trusted: false).error == nil)
            let timeout = Date().addingTimeInterval(3)
            while child.isRunning && Date() < timeout {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            precondition(!child.isRunning && child.terminationStatus == 0)
            print("PASS  Normal quit of a disposable child app")
            return
        }
        fatalError("The test child did not launch")
    }
}
