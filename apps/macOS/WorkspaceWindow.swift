import AppKit

final class WorkspaceWindow: NSWindow {
    private var workspace: Workspace? { delegate as? Workspace }

    @objc func performWorkspaceCommand(_ item: WorkspaceCommand) {
        guard let workspace, validateMenuItem(item) else { return }
        item.run(workspace)
    }

    @objc func goBackInVault(_ sender: Any?) { workspace?.navigate(back: true) }
    @objc func goForwardInVault(_ sender: Any?) { workspace?.navigate(back: false) }

    @IBAction override func newWindowForTab(_ sender: Any?) {
        if let workspace { workspace.manager.newTab(from: workspace) }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let command = item as? WorkspaceCommand {
            guard let workspace, attachedSheet == nil, NSApp.modalWindow == nil else { return false }
            return command.available(workspace)
        }
        switch item.action {
        case #selector(goBackInVault(_:)): return workspace?.canNavigate(back: true) == true
        case #selector(goForwardInVault(_:)): return workspace?.canNavigate(back: false) == true
        default: return super.validateMenuItem(item)
        }
    }

    // Handle these before hit testing so the sidebar, editor and native previews
    // all navigate the window that received the event.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            workspace?.nav.prepareForClick(event)
        }
        switch event.type {
        case .keyDown
        where event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "+"
            && event.modifierFlags.intersection([.option, .control]).isEmpty:
            if let workspace, workspace.canZoom, attachedSheet == nil, NSApp.modalWindow == nil {
                workspace.zoom(1)
                return
            }
        case .rightMouseDown,
            .leftMouseDown where event.modifierFlags.contains(.control):
            if let strip = workspace?.view.toolbar, strip.window === self, attachedSheet == nil,
                let menu = strip.highlightMenu(at: strip.convert(event.locationInWindow, from: nil))
            {
                NSMenu.popUpContextMenu(menu, with: event, for: strip.highlight)
                return
            }
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            // AppKit numbers the primary buttons 0 and 1, and the middle button 2.
            if event.buttonNumber == 3 || event.buttonNumber == 4 {
                if event.type == .otherMouseDown {
                    workspace?.navigate(back: event.buttonNumber == 3)
                }
                return
            }
        case .swipe where abs(event.deltaX) > abs(event.deltaY):
            // Mouse utilities can translate the thumb buttons into discrete swipes.
            workspace?.navigate(back: event.deltaX > 0)
            return
        default: break
        }
        super.sendEvent(event)
    }
}
