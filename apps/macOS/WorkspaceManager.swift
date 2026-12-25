import AppKit
import ZirconiaCore

/// Owns the open windows, in most-recently-focused order (last is frontmost).
final class WorkspaceManager {
    private(set) var workspaces = [Workspace]()
    private var quitReply: ((Bool) -> Void)?
    let prefs: UserDefaults
    lazy var settings = SettingsPanel(preferences: prefs)
    lazy var clipboard = FileClipboard(testing: scratch != nil)
    private let testDomain: String?
    let scratch: URL?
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
        cache = cacheDir.appendingPathComponent("Zirconia/Index", isDirectory: true)
        // Earlier versions stored an automatically generated example folder
        // as the last workspace. Leave those files untouched on upgrade.
        if !testing && !prefs.bool(forKey: "migratedLaunchFolder") {
            let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let example = support.appendingPathComponent("Zirconia/Fieldbook").path
            if prefs.string(forKey: "lastFolder") == example { prefs.removeObject(forKey: "lastFolder") }
            prefs.removeObject(forKey: "recent")
            prefs.set(true, forKey: "migratedLaunchFolder")
        }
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
        // A duplicate should show the latest text. Opening a different file
        // should never force a save or a conflict decision in the first window.
        let duplicate = path == source.current
        if (path == nil || duplicate) && !source.flush() { return nil }
        let path = duplicate ? source.current : path
        if let path, source.fileURL(path, notify: true) == nil { return nil }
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

    @discardableResult
    func newTab(from source: Workspace, path: String? = nil) -> Workspace? {
        guard let vault = source.vault, source.window.attachedSheet == nil else { return nil }
        if let path, source.fileURL(path, notify: true) == nil { return nil }
        let duplicate = path == source.current
        if duplicate && !source.flush() { return nil }
        let path = duplicate ? source.current : path
        source.storeState()
        let next = makeWorkspace(beside: source)
        guard next.use(vault.root, path: path, copying: source, blank: path == nil) else {
            next.window.close()
            return nil
        }
        source.window.addTabbedWindow(next.window, ordered: .above)
        next.showWindow()
        source.window.tabGroup?.selectedWindow = next.window
        focused(next)
        return next
    }

    func closed(_ workspace: Workspace) {
        workspaces.removeAll { $0 === workspace }
    }

    func moveToTrash(_ url: URL) throws {
        if let scratch {
            // Deletion checks must never put fixture files in the user's Trash.
            try FileManager.default.moveItem(at: url, to: scratch.appendingPathComponent(UUID().uuidString))
        } else {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    // Finder can deliver a batch. Reveal an existing destination, otherwise
    // open a separate window and preserve the enclosing vault when possible.
    func open(_ urls: [URL]) {
        for url in urls {
            let target = url.standardizedFileURL.resolvingSymlinksInPath()
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &directory) else {
                if workspaces.isEmpty { makeWorkspace().start() }
                workspaces.last?.show(AppError("Couldn’t find \(target.lastPathComponent)."))
                continue
            }
            // Match Finder requests from our document state. Setting a
            // representedURL would also install a proxy icon in the title bar.
            if let existing = workspaces.last(where: { workspace in
                guard let vault = workspace.vault else { return false }
                return vault.root.path == target.path
                    || (!workspace.current.isEmpty && vault.url(workspace.current).path == target.path)
            }) {
                existing.showWindow()
            } else if !directory.boolValue,
                let source = workspaces.last(where: { $0.vault?.relative(target) != nil }),
                let path = source.vault?.relative(target)
            {
                newWindow(from: source, path: path)
            } else {
                makeWorkspace(beside: workspaces.last).start(at: target)
            }
        }
    }

    private var hasPendingOperations: Bool { workspaces.contains { $0.pendingFileOperations > 0 } }
    var waitingToQuit: Bool { quitReply != nil }

    func requestQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        if hasPendingOperations {
            quitReply = reply
            return .terminateLater
        }
        return prepareToQuit() ? .terminateNow : .terminateCancel
    }

    func fileOperationsFinished() {
        guard let reply = quitReply, !hasPendingOperations else { return }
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
