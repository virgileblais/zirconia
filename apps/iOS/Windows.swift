import SwiftUI

/// The scene value is a restorable URL bookmark, never an unsaved document.
/// A live handoff also carries the tab and its in-memory undo and navigation
/// history. Leave the tab where it is until the destination actually appears.
@MainActor private final class SceneTransfer {
    weak var source: Workspace?
    weak var tab: NoteTab?
    init(_ source: Workspace, _ tab: NoteTab) {
        self.source = source
        self.tab = tab
    }
    static var pending = [UUID: SceneTransfer]()
}

extension Workspace {
    func presentWindow(open: OpenWindowAction, move: Bool = false) {
        guard let tab = active else { return }
        Task {
            guard await tab.save(), !tab.dirty, tabs.contains(where: { $0 === tab }) else { return }
            let id = UUID()
            var launch = tab.location
            launch.windowID = id
            launch.caret = tab.buffer?.sourceSelection
            if move {
                SceneTransfer.pending[id] = SceneTransfer(self, tab)
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(30))
                    SceneTransfer.pending[id] = nil
                }
            }
            open(value: launch)
        }
    }

    func acceptWindow(_ location: Location) -> Bool {
        guard let id = location.windowID, let pending = SceneTransfer.pending.removeValue(forKey: id),
            let source = pending.source, source !== self, let tab = pending.tab,
            let index = source.tabs.firstIndex(where: { $0 === tab })
        else { return false }
        tab.focus?(false)
        source.detach(at: index)
        bind(tab)
        tabs.append(tab)
        activate(tab)
        return true
    }

    func detach(at index: Int) {
        let tab = tabs.remove(at: index)
        if tabs.isEmpty {
            let empty = makeTab(in: tab.book)
            tabs = [empty]
            activate(empty)
        } else if active === tab {
            activate(tabs[min(index, tabs.count - 1)])
        }
    }

    func cycle(_ delta: Int) {
        guard let active, tabs.count > 1, let i = tabs.firstIndex(where: { $0 === active }) else { return }
        activate(tabs[(i + delta + tabs.count) % tabs.count])
    }
}
