import AppKit

extension NSAccessibility {
    /// Speak a change VoiceOver would otherwise miss, without moving its focus.
    public static func announce(_ message: String, from element: Any) {
        post(
            element: element, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
