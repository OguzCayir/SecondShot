import SwiftUI

@main
struct SecondShotApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("SecondShot", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 940, minHeight: 600)
                .onOpenURL { model.open($0) }
                .dropDestination(for: URL.self) { urls, _ in
                    if let u = urls.first { model.open(u) }
                    return !urls.isEmpty
                }
                .onAppear {
                    delegate.model = model
                    #if DEBUG
                    // for screenshots
                    if let p = ProcessInfo.processInfo.environment["SECONDSHOT_OPEN"] {
                        model.open(URL(fileURLWithPath: p))
                        model.start()
                    }
                    #endif
                }
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Disk Image...") { model.openImage() }.keyboardShortcut("o").disabled(model.busy)
                Divider()
                Button("Recover Selected...") { model.recover() }.keyboardShortcut("s").disabled(model.selected.isEmpty || model.scanning)
                Button("Select All Shown") { model.selectShown() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(model.files.isEmpty)
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.busy else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Still working"
        a.informativeText = "Quit and stop what's running?"
        a.addButton(withTitle: "Keep Going")
        a.addButton(withTitle: "Quit")
        if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        model.stop()
        return .terminateNow
    }
}
