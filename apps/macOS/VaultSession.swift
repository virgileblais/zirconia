import AppKit
import ZirconiaCore

/// Windows viewing the same folder share a single index writer and event stream.
/// Only attached workspaces own the session. Background jobs retain the Rust
/// handle, so closing the last window can still cancel a running scan.
final class VaultSession {
    let vault: Vault
    private let observers = NSHashTable<Workspace>.weakObjects()
    var workspaces: [Workspace] { observers.allObjects }
    private var watcher: VaultWatcher?

    init(_ vault: Vault) {
        self.vault = vault
        watcher = VaultWatcher(root: vault.root) { [weak self] paths, full in self?.events(paths, full: full) }
        index([], full: true)
    }

    deinit { vault.cancel() }

    func attach(_ workspace: Workspace) {
        observers.add(workspace)
        if watcher == nil {
            workspace.view.notice("External file watching is unavailable. Use Refresh Index after external changes.")
        }
    }

    func detach(_ workspace: Workspace) { observers.remove(workspace) }

    func saved(in source: Workspace) {
        // Coordinated atomic writes give the note a new inode.
        for workspace in workspaces { workspace.creations.saved(source.current, in: vault) }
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
        vault.indexing.async { [weak self, vault] in
            let summary = Result<Void, Error> {
                if full { try vault.scan() } else { try vault.refresh(paths) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for workspace in self.workspaces {
                    switch summary {
                    case .success:
                        workspace.nav.refreshSearch()
                        workspace.quick.refreshSearch()
                        workspace.editor.refreshMissingEmbeds()
                    case .failure(let error):
                        workspace.view.notice("Index unavailable. \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}
