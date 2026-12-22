import Foundation
import ServiceManagement

/// Opens the app when the user logs in. macOS lists it under System Settings, Login Items.
enum Startup {
    #if TEST_GUARD
    static var enabled = false
    static func set(_ on: Bool) throws { enabled = on }
    #else
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if !on { try SMAppService.mainApp.unregister(); return }
        try SMAppService.mainApp.register()
        if !enabled {
            SMAppService.openSystemSettingsLoginItems()
            throw Issue("Please allow Defense in Login Items, in the window that just opened.")
        }
    }
    #endif
}
