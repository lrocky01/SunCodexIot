import Foundation
import ServiceManagement

enum LaunchAtLogin {
    static var installed: Bool {
        let current=Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let user=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/SunCodexIot.app")
        return [user,URL(fileURLWithPath:"/Applications/SunCodexIot.app")].contains {
            $0.resolvingSymlinksInPath().standardizedFileURL==current
        }
    }
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var pending: Bool { SMAppService.mainApp.status == .requiresApproval }
    static var summary: String {
        guard installed else { return "登录启动：请从应用程序目录运行正式版" }
        switch SMAppService.mainApp.status {
        case .enabled:return "登录启动：已开启"
        case .requiresApproval:return "登录启动：等待系统设置确认"
        case .notRegistered:return "登录启动：已关闭"
        case .notFound:return "登录启动：系统未找到此应用"
        @unknown default:return "登录启动：状态未知"
        }
    }
    static func setEnabled(_ value: Bool) throws {
        guard installed else {
            throw NSError(domain:"StickCStartup",code:1,userInfo:[NSLocalizedDescriptionKey:"请先安装到应用程序目录"])
        }
        if value {
            if SMAppService.mainApp.status == .notRegistered || SMAppService.mainApp.status == .notFound {
                try SMAppService.mainApp.register()
            }
        } else if SMAppService.mainApp.status != .notRegistered {
            try SMAppService.mainApp.unregister()
        }
    }
    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
