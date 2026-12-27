import Foundation
import ServiceManagement

/// Обёртка над нативным macOS SMAppService.mainApp для автозапуска ThumbBar при входе в систему.
enum LaunchAtLogin {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static var isEnabled: Bool {
        status == .enabled
    }

    static var requiresApproval: Bool {
        status == .requiresApproval
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                let current = SMAppService.mainApp.status
                if current == .enabled || current == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
            }
            ThumbBarLog.shared.log("APP", "launchAtLogin set=\(enabled) status=\(SMAppService.mainApp.status.rawValue)")
            return nil
        } catch {
            ThumbBarLog.shared.log("APP", "launchAtLogin set=\(enabled) failed: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
