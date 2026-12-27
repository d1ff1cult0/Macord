import ServiceManagement

enum LaunchAtLogin {
    static var enabled: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { Alert.show("Couldn't change this", error.localizedDescription) } }
    }
}
