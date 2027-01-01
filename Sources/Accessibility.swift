import AppKit
import ApplicationServices

struct WindowDetails {
    let title: String
    let isMinimized: Bool
    let canClose: Bool
}

// Each handle represents one live window. Titles and positions are not IDs.
protocol WindowHandle: Hashable {
    static func windows(of pid: pid_t) -> [Self]?
    static func focusedWindow(of pid: pid_t) -> Self?
    var exists: Bool { get }
    var title: String { get }
    var isMinimized: Bool { get }
    var canClose: Bool { get }
    var details: WindowDetails? { get }
    var tabCount: Int { get }
    var position: CGPoint? { get }
    func pressClose() -> Bool
    func raise() -> Bool
}

extension WindowHandle {
    var details: WindowDetails? {
        WindowDetails(title: title, isMinimized: isMinimized, canClose: canClose)
    }
}

protocol WindowObservation {
    var reportsCreation: Bool { get }
    var reportsFocus: Bool { get }
}

// Listen only for changes to the window list and focus. The callback runs on
// the main run loop and carries no window contents or unretained Swift objects.
final class AXWindowObservation: WindowObservation {
    static let changed = Notification.Name("WindowShelf.windowChanged")
    private let observer: AXObserver?
    let reportsCreation: Bool
    let reportsFocus: Bool

    init(pid: pid_t) {
        var result: AXObserver?
        AXObserverCreate(pid, { _, element, _, _ in
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success {
                NotificationCenter.default.post(name: AXWindowObservation.changed, object: pid)
            }
        }, &result)
        observer = result
        guard let observer else {
            reportsCreation = false
            reportsFocus = false
            return
        }
        let app = AXUIElementCreateApplication(pid)
        reportsCreation = AXObserverAddNotification(observer, app, kAXWindowCreatedNotification as CFString, nil) == .success
        reportsFocus = AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, nil) == .success
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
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

    private static func element(_ result: CFTypeRef?) -> AXUIElement? {
        guard let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private static func children(_ object: AXUIElement) -> [AXUIElement] {
        value(object, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func windows(of pid: pid_t) -> [LiveWindow]? {
        let app = AXUIElementCreateApplication(pid)
        guard let elements = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return elements.filter { $0 != app }.map(LiveWindow.init)
    }

    static func focusedWindow(of pid: pid_t) -> LiveWindow? {
        let app = AXUIElementCreateApplication(pid)
        guard let window = element(value(app, kAXFocusedWindowAttribute)), window != app else { return nil }
        return LiveWindow(element: window)
    }

    // Only a closed window is invalid. A slow app or another desktop is not.
    var exists: Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) != .invalidUIElement
    }

    private static func displayTitle(_ value: CFTypeRef?) -> String {
        let title = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled window"
    }

    var title: String { Self.displayTitle(Self.value(element, kAXTitleAttribute)) }

    var isMinimized: Bool {
        Self.value(element, kAXMinimizedAttribute) as? Bool == true
    }

    private static func enabledButton(_ value: CFTypeRef?) -> AXUIElement? {
        guard let button = element(value),
              Self.value(button, kAXEnabledAttribute) as? Bool != false else { return nil }
        return button
    }

    private var closeButton: AXUIElement? {
        Self.enabledButton(Self.value(element, kAXCloseButtonAttribute))
    }

    var canClose: Bool { closeButton != nil }

    // One round trip for the three window attributes. The button's own
    // enabled state is separate. Actions always re-read the live controls.
    private static let attributes = [kAXTitleAttribute, kAXMinimizedAttribute, kAXCloseButtonAttribute] as CFArray

    var details: WindowDetails? {
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, Self.attributes, [], &result)
        // Don't follow a timeout or a stale handle with three more requests.
        if status == .cannotComplete || status == .invalidUIElement || status == .apiDisabled { return nil }
        guard status == .success, let values = result as? [AnyObject], values.count == 3 else {
            // Some apps only implement individual attribute reads.
            return WindowDetails(title: title, isMinimized: isMinimized, canClose: canClose)
        }
        // Unsupported attributes can be null or AX errors in their own slots.
        return WindowDetails(title: Self.displayTitle(values[0]), isMinimized: values[1] as? Bool == true,
                             canClose: Self.enabledButton(values[2]) != nil)
    }

    // The bar with native tabs is a direct child of the window. An app's own tab
    // bar can look the same. Reading it takes many requests, so only do it to close.
    var tabCount: Int {
        let bars = Self.children(element).filter { Self.value($0, kAXRoleAttribute) as? String == kAXTabGroupRole }
        let tabs = bars.flatMap(Self.children).filter {
            Self.value($0, kAXSubroleAttribute) as? String == NSAccessibility.Subrole.tabButtonSubrole.rawValue
        }
        return max(1, tabs.count)
    }

    var position: CGPoint? {
        guard let value = Self.value(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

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
