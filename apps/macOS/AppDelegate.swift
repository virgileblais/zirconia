import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var manager: WorkspaceManager?
    private var launchURLs = [URL]()
    private var checks: Verification?
    private var stress: PerformanceChecks?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let testDirectory: URL?
        if args.count >= 3 && ["--self-test", "--stress-test"].contains(args[1]) {
            testDirectory = URL(fileURLWithPath: args[2], isDirectory: true)
        } else {
            testDirectory = nil
            if let logo = NSImage.zirconiaLogo { NSApp.applicationIconImage = logo }
        }
        let manager = WorkspaceManager(testing: testDirectory != nil)
        (NSApp as? ZirconiaApplication)?.preferences = manager.prefs
        self.manager = manager
        Workspace.installMenu()
        if let testDirectory, args[1] == "--stress-test" {
            stress = PerformanceChecks(manager.makeWorkspace(), output: testDirectory)
            stress?.run()
        } else if let testDirectory {
            let harness = Verification(manager.makeWorkspace(), directory: testDirectory)
            checks = harness
            harness.run()
        } else {
            if args.count > 1, !args[1].hasPrefix("-") { launchURLs.append(URL(fileURLWithPath: args[1])) }
            if launchURLs.isEmpty { manager.makeWorkspace().start() } else { manager.open(launchURLs) }
            launchURLs.removeAll()
            NSApp.activate()
        }
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        if let manager { manager.open(urls) } else { launchURLs.append(contentsOf: urls) }
    }
    @objc func showSettings(_ sender: Any?) {
        manager?.settings.makeKeyAndOrderFront(nil)
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        // The Dock can invoke these while another app owns the key window.
        let menu = NSMenu()
        menu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Note", action: #selector(newNote(_:)), keyEquivalent: "").target = self
        return menu
    }
    @objc func newWindow(_ sender: Any?) {
        guard let manager, !manager.waitingToQuit else { return }
        if manager.scratch == nil { NSApp.activate() }
        if let source = manager.workspaces.last {
            manager.newWindow(from: source)
        } else {
            manager.makeWorkspace().start()
        }
    }
    @objc private func newNote(_ sender: Any?) {
        guard let manager, !manager.waitingToQuit, NSApp.modalWindow == nil else { return }
        if manager.scratch == nil { NSApp.activate() }
        if manager.workspaces.isEmpty { manager.makeWorkspace().start() }
        guard let workspace = manager.workspaces.last else { return }
        workspace.showWindow()
        guard workspace.window.attachedSheet == nil else { return }
        if workspace.vault == nil { workspace.chooseFolder() }
        workspace.create()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        manager?.requestQuit { sender.reply(toApplicationShouldTerminate: $0) } ?? .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
