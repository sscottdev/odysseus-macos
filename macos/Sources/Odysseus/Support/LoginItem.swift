import ServiceManagement

/// Launch Odysseus at login (System Settings › General › Login Items).
/// Only meaningful for the installed .app, not a `swift run` binary.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// `.requiresApproval` after enabling means the user must allow it in
    /// System Settings; `SMAppService.openSystemSettingsLoginItems()` opens it.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
