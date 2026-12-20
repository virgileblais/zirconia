import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspace: Workspace?
    var launchURL: URL?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let app = Workspace()
        workspace = app
        app.installMenu()
        if args.count > 1, !args[1].hasPrefix("-") { launchURL = URL(fileURLWithPath: args[1]) }
        app.start(at: launchURL)
        NSApp.activate()
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if let workspace { workspace.openURL(url) } else { launchURL = url }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let workspace, workspace.importsInProgress > 0 {
            workspace.afterImports = { [weak workspace] in
                sender.reply(toApplicationShouldTerminate: workspace?.prepareToQuit() ?? true)
            }
            return .terminateLater
        }
        return workspace?.prepareToQuit() == false ? .terminateCancel : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
