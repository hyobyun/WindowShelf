import AppKit
import ApplicationServices

// Each handle represents one live window. Titles and positions are not IDs.
protocol WindowHandle: Hashable {
    static func windows(of pid: pid_t) -> [Self]?
    static func focusedWindow(of pid: pid_t) -> Self?
    var exists: Bool { get }
    var title: String { get }
    var isMinimized: Bool { get }
    var canClose: Bool { get }
    func pressClose() -> Bool
    func raise() -> Bool
}

// All interprocess AX messages run on the monitor's serial queue.
struct LiveWindow: WindowHandle {
    private let element: AXUIElement

    static func configure() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
    }

    private static func value(_ object: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(object, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func child(_ object: AXUIElement, _ key: String) -> AXUIElement? {
        guard let result = value(object, key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    static func windows(of pid: pid_t) -> [LiveWindow]? {
        let app = AXUIElementCreateApplication(pid)
        guard let elements = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return elements.filter { $0 != app }.map(LiveWindow.init)
    }

    static func focusedWindow(of pid: pid_t) -> LiveWindow? {
        let app = AXUIElementCreateApplication(pid)
        guard let window = child(app, kAXFocusedWindowAttribute), window != app else { return nil }
        return LiveWindow(element: window)
    }

    // Only a closed window is invalid. A slow app or another desktop is not.
    var exists: Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) != .invalidUIElement
    }

    var title: String {
        let title = (Self.value(element, kAXTitleAttribute) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled window"
    }

    var isMinimized: Bool {
        Self.value(element, kAXMinimizedAttribute) as? Bool == true
    }

    private var closeButton: AXUIElement? {
        guard let button = Self.child(element, kAXCloseButtonAttribute),
              Self.value(button, kAXEnabledAttribute) as? Bool != false else { return nil }
        return button
    }

    var canClose: Bool { closeButton != nil }

    func pressClose() -> Bool {
        guard let button = closeButton else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    func raise() -> Bool {
        if isMinimized {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }
}
