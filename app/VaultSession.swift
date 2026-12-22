import AppKit

/// Windows viewing the same folder share a single index writer and event stream.
/// Only attached workspaces own the session. Background jobs retain the Rust
/// handle, so closing the last window can still cancel a running scan.
final class VaultSession {
    let vault: Vault
    private let observers = NSHashTable<Workspace>.weakObjects()
    var workspaces: [Workspace] { observers.allObjects }
    private var watcher: VaultWatcher?
    private var indexTimer: Timer?
    private var pendingScans = 0

    init(_ vault: Vault) {
        self.vault = vault
        watcher = VaultWatcher(root: vault.root) { [weak self] paths, full in self?.events(paths, full: full) }
        index([], full: true)
    }

    deinit {
        indexTimer?.invalidate()
        vault.cancel()
    }

    func attach(_ workspace: Workspace) {
        observers.add(workspace)
        if let state = try? vault.status() { workspace.nav.showStatus(state) }
        if watcher == nil {
            workspace.view.notice("External file watching is unavailable. Use Refresh Index after external changes.")
        }
    }

    func detach(_ workspace: Workspace) { observers.remove(workspace) }

    func saved(in source: Workspace) {
        if watcher == nil {
            events([source.current])
        } else {
            // Don't wait for FSEvents to catch up when a sibling shows the same file.
            for workspace in workspaces where workspace !== source && workspace.current == source.current {
                workspace.checkExternalChange()
            }
        }
    }

    func events(_ paths: [String], full: Bool = false) {
        for workspace in workspaces {
            if full {
                workspace.nav.refreshRoot()
            } else {
                workspace.nav.refreshFolders(for: paths)
            }
            if full || paths.contains(workspace.current) { workspace.checkExternalChange() }
        }
        index(paths, full: full)
    }

    private func index(_ paths: [String], full: Bool) {
        if full {
            pendingScans += 1
            if indexTimer == nil {
                indexTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    guard let self, let state = try? self.vault.status(), state.busy else { return }
                    for workspace in self.workspaces { workspace.nav.showStatus(state) }
                }
            }
        }
        vault.indexing.async { [weak self, vault] in
            let summary = Result {
                if full { return try vault.scan() }
                try vault.refresh(paths)
                return try vault.status()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if full {
                    self.pendingScans -= 1
                    if self.pendingScans == 0 {
                        self.indexTimer?.invalidate()
                        self.indexTimer = nil
                    }
                }
                for workspace in self.workspaces {
                    switch summary {
                    case .success(let state):
                        workspace.nav.showStatus(state)
                        workspace.view.inspector.refreshLinks()
                        workspace.editor.refreshMissingEmbeds()
                    case .failure(let error): workspace.nav.showError(error)
                    }
                }
            }
        }
    }
}
