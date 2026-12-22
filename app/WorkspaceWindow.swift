import AppKit

final class WorkspaceWindow: NSWindow {
    // Handle these before hit testing so the sidebar, editor and native previews
    // all navigate the window that received the event.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            // AppKit numbers the primary buttons 0 and 1, and the middle button 2.
            if event.buttonNumber == 3 || event.buttonNumber == 4 {
                if event.type == .otherMouseDown {
                    (delegate as? Workspace)?.navigate(back: event.buttonNumber == 3)
                }
                return
            }
        case .swipe where abs(event.deltaX) > abs(event.deltaY):
            // Mouse utilities can translate the thumb buttons into discrete swipes.
            (delegate as? Workspace)?.navigate(back: event.deltaX > 0)
            return
        default: break
        }
        super.sendEvent(event)
    }
}
