import AppKit

/// Owns the open windows, in most-recently-focused order (last is frontmost).
final class WorkspaceManager {
    private(set) var workspaces = [Workspace]()
    private var quitReply: ((Bool) -> Void)?
    let prefs: UserDefaults
    private let testDomain: String?
    let scratch: URL?
    let starter: URL
    private let cache: URL

    init(testing: Bool) {
        let files = FileManager.default
        testDomain = testing ? "Zirconia.Tests.\(UUID().uuidString)" : nil
        if let testDomain {
            prefs = UserDefaults(suiteName: testDomain)!
        } else {
            prefs = .standard
        }
        scratch =
            testing
            ? files.temporaryDirectory.appendingPathComponent("ZirconiaVerify-" + UUID().uuidString, isDirectory: true)
            : nil
        let cacheDir = scratch ?? files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let support = scratch ?? files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        cache = cacheDir.appendingPathComponent("Zirconia/Index", isDirectory: true)
        starter = support.appendingPathComponent("Zirconia/Fieldbook", isDirectory: true)
    }

    func session(for root: URL) throws -> VaultSession {
        let path = root.standardizedFileURL.resolvingSymlinksInPath().path
        if let open = workspaces.first(where: { $0.vault?.root.path == path })?.session { return open }
        return try VaultSession(Vault(root: root, cache: cache))
    }

    func makeWorkspace(beside source: Workspace? = nil) -> Workspace {
        let workspace = Workspace(manager: self, beside: source)
        workspaces.append(workspace)
        return workspace
    }

    @discardableResult
    func newWindow(from source: Workspace, path: String? = nil) -> Workspace? {
        guard source.flush() else { return nil }
        source.storeState()
        let workspace = makeWorkspace(beside: source)
        if let vault = source.vault {
            guard workspace.use(vault.root, path: path, copying: source) else {
                workspace.window.close()
                return nil
            }
            workspace.showWindow()
        } else {
            workspace.start()
        }
        return workspace
    }

    func focused(_ workspace: Workspace) {
        guard workspaces.last !== workspace, let index = workspaces.firstIndex(of: workspace) else { return }
        workspaces.remove(at: index)
        workspaces.append(workspace)
    }

    func closed(_ workspace: Workspace) {
        workspaces.removeAll { $0 === workspace }
    }

    // Finder can deliver a batch. Reveal an existing destination, otherwise
    // open a separate window and preserve the enclosing vault when possible.
    func open(_ urls: [URL]) {
        for url in urls {
            let target = url.standardizedFileURL.resolvingSymlinksInPath()
            if let existing = workspaces.last(where: {
                $0.vault?.root.path == target.path || $0.window.representedURL?.path == target.path
            }) {
                existing.showWindow()
            } else if !target.hasDirectoryPath,
                let source = workspaces.last(where: { $0.vault?.relative(target) != nil }),
                let path = source.vault?.relative(target)
            {
                newWindow(from: source, path: path)
            } else {
                makeWorkspace(beside: workspaces.last).start(at: target)
            }
        }
    }

    private var importing: Bool { workspaces.contains { $0.importsInProgress > 0 } }
    var waitingToQuit: Bool { quitReply != nil }

    func requestQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        if importing {
            quitReply = reply
            return .terminateLater
        }
        return prepareToQuit() ? .terminateNow : .terminateCancel
    }

    func importsFinished() {
        guard let reply = quitReply, !importing else { return }
        quitReply = nil
        reply(prepareToQuit())
    }

    func prepareToQuit() -> Bool {
        // A cancelled save must leave every window and file watcher operational.
        for workspace in workspaces where !workspace.flush() {
            if scratch == nil { workspace.window.makeKeyAndOrderFront(nil) }
            return false
        }
        for workspace in workspaces {
            workspace.storeState()
            workspace.shutdown()
        }
        workspaces.removeAll()
        if let testDomain { prefs.removePersistentDomain(forName: testDomain) }
        return true
    }
}
