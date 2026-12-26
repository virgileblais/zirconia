import AppKit

let delegate = AppDelegate()
let app = ZirconiaApplication.shared
// New Window must stay independent even when the system prefers tabs.
// Explicit New Tab commands use AppKit's native window groups.
NSWindow.allowsAutomaticWindowTabbing = false
app.setActivationPolicy(
    CommandLine.arguments.contains(where: { ["--self-test", "--stress-test"].contains($0) }) ? .accessory : .regular)
app.delegate = delegate
app.run()
