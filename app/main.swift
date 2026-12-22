import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspace: Workspace?
    var launchURL: URL?
    var checks: Verification?
    var stress: PerformanceChecks?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let testDirectory: URL?
        if args.count >= 3 && ["--self-test", "--stress-test"].contains(args[1]) {
            testDirectory = URL(fileURLWithPath: args[2], isDirectory: true)
        } else {
            testDirectory = nil
        }
        let app = Workspace(testDirectory: testDirectory)
        workspace = app
        Workspace.installMenu()
        if let testDirectory, args[1] == "--stress-test" {
            stress = PerformanceChecks(app, output: testDirectory)
            stress?.run()
        } else if let testDirectory {
            let harness = Verification(app, directory: testDirectory)
            checks = harness
            harness.run()
        } else {
            if args.count > 1, !args[1].hasPrefix("-") { launchURL = URL(fileURLWithPath: args[1]) }
            app.start(at: launchURL)
            NSApp.activate()
        }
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
app.setActivationPolicy(
    CommandLine.arguments.contains(where: { ["--self-test", "--stress-test"].contains($0) }) ? .accessory : .regular)
app.delegate = delegate
app.run()
