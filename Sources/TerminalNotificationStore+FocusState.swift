import AppKit
import CmuxSettings
import Foundation

extension TerminalNotificationStore.NotificationFocusState {
    /// The notification targets the exact surface the user is looking at.
    var isFocusedSurfaceArrival: Bool {
        isAppFocused && isActiveTab && isFocusedSurface
    }
}

extension TerminalNotificationStore {
    private static let notificationsSettings = NotificationsCatalogSection()

    /// Opt-in `notifications.suppressWhenAppFocused` (issue #3126): when on,
    /// any notification that arrives while cmux is the active app skips the
    /// desktop banner, not only one for the focused surface.
    static func isSuppressWhenAppFocusedEnabled(defaults: UserDefaults = .standard) -> Bool {
        notificationsSettings.suppressWhenAppFocused.value(in: defaults)
    }

    static func shouldSuppressExternalDelivery(
        _ focusState: NotificationFocusState,
        suppressWhenAppFocused: Bool
    ) -> Bool {
        if suppressWhenAppFocused {
            return focusState.isAppFocused
        }
        return focusState.isFocusedSurfaceArrival
    }

    // Only the attached CMux application's policy settings apply in the
    // detached window graph. Standalone keeps its existing defaults domain.
    var notificationFocusPolicyDefaults: UserDefaults {
        if let owner = AppDelegate.shared, !owner.ownsStandaloneProcessLifecycle {
            return owner.sessionDefaults
        }
        return .standard
    }

    /// A foreign host window must not suppress CMux notifications merely by
    /// having the same identifier. Explicit inputs also permit a deterministic
    /// regression without activating the test application.
    static func detachedNotificationWindowIsFocused(
        owner: AppDelegate, keyWindow: NSWindow?, isApplicationActive: Bool
    ) -> Bool {
        guard !owner.ownsStandaloneProcessLifecycle,
              isApplicationActive, let keyWindow else { return false }
        return owner.ownsExactMainWindow(keyWindow)
    }

    func notificationFocusState(
        tabId: UUID,
        surfaceId: UUID?
    ) -> NotificationFocusState {
        let appDelegate = AppDelegate.shared
        let context = appDelegate?.contextContainingTabId(tabId)
        let tabManager = context?.tabManager
            ?? appDelegate?.tabManagerFor(tabId: tabId)
            ?? appDelegate?.tabManager
        let focusedSurfaceId = tabManager?.focusedSurfaceId(for: tabId)
        let isAppFocused: Bool
        if let owner = appDelegate, !owner.ownsStandaloneProcessLifecycle {
            let keyWindow = NSApp.keyWindow
            isAppFocused = Self.detachedNotificationWindowIsFocused(
                owner: owner,
                keyWindow: keyWindow?.isKeyWindow == true ? keyWindow : nil,
                isApplicationActive: NSApp.isActive
            )
        } else {
            isAppFocused = AppFocusState.isAppFocused()
        }
        return NotificationFocusState(
            isAppFocused: isAppFocused,
            isActiveTab: tabManager?.selectedTabId == tabId,
            isFocusedSurface: surfaceId == nil || focusedSurfaceId == surfaceId,
            workspace: tabManager?.workspacesById[tabId],
            cmuxConfigStore: context?.cmuxConfigStore
        )
    }

}
