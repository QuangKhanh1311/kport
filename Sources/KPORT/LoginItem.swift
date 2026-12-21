import Foundation
import ServiceManagement

@MainActor
public enum LoginItem {
    public static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public static var isEnabled: Bool { isBundled && SMAppService.mainApp.status == .enabled }

    public static var requiresApproval: Bool { isBundled && SMAppService.mainApp.status == .requiresApproval }

    public static func setEnabled(_ enabled: Bool) throws {
        guard isBundled else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }

    public static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
