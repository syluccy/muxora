import SwiftUI

@MainActor
final class MuxoraDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !model.running, !model.scanning, !model.comparing else {
            let alert = NSAlert()
            alert.messageText = "Muxora is busy"
            alert.informativeText = "Cancel or finish the current task before quitting."
            alert.runModal()
            return .terminateCancel
        }
        model.cancelSleep()
        model.persist()
        return .terminateNow
    }
}

@main
struct MuxoraApp: App {
    @NSApplicationDelegateAdaptor(MuxoraDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Muxora", id: "workspace") {
            ContentView(model: model)
                .onAppear { delegate.model = model }
                .onOpenURL { model.add([$0]) }
        }
        .defaultSize(width: 1180, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Media…", action: model.pickSource)
                    .keyboardShortcut("o")
                    .disabled(model.running || model.scanning || model.comparing)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: model.checkUpdates)
            }
        }
    }
}
