import SwiftUI

@main
struct RamRaiderApp: App {
    @State private var settings: AppSettings
    @State private var model: HeadroomModel

    init() {
        let settings = AppSettings()
        let model = HeadroomModel(settings: settings)
        // Unit tests are hosted inside the app; don't start timers or ask for notifications there.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            #if RAMRAIDER_STORE_SMOKE
            if let directory = SnapshotRenderer.directoryArgument() {
                SnapshotRenderer.run(model: model, into: directory)
            } else {
                model.start()
            }
            #else
            model.start()
            #if !RAMRAIDER_APP_STORE
            if let directory = SnapshotRenderer.directoryArgument() {
                SnapshotRenderer.run(model: model, into: directory)
            }
            #endif
            #endif
        }
        _settings = State(initialValue: settings)
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(settings: settings, model: model)
        }

        #if !RAMRAIDER_APP_STORE
        Window("Connect AI Assistants", id: MCPHelpView.windowID) {
            MCPHelpView()
        }
        .windowResizability(.contentSize)
        #endif
    }
}
