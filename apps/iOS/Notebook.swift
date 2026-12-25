import Foundation
import Observation
import UIKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

extension DispatchQueue {
    func perform<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            async { continuation.resume(with: Result { try work() }) }
        }
    }
    static let documents = DispatchQueue(label: "Zirconia.documents", qos: .userInitiated, attributes: .concurrent)
}

struct Location: Codable, Hashable {
    var bookmark: Data?
    var single = false
    var path = ""
    var newNote = false
    var windowID: UUID?
    var caret: NSRange?
    static let sample = "Research/The color of light.md"
    private static let testing: String? = {
        #if DEBUG && targetEnvironment(simulator)
            if let value = ProcessInfo.processInfo.environment["ZIRCONIA_TEST_NOTEBOOK"] {
                return UUID(uuidString: value)?.uuidString
            }
        #endif
        return nil
    }()
    private static func key(_ label: String) -> String { label + (testing ?? "") }

    static var recent: Self {
        guard let data = UserDefaults.standard.data(forKey: Self.key("recent")),
            let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self(path: sample) }
        return value
    }
    func remember() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key("recent"))
    }
    static func local() throws -> FileScope {
        let manager = FileManager.default
        let home =
            testing.map { URL.documentsDirectory.appendingPathComponent($0, isDirectory: true) }
            ?? URL.documentsDirectory
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        let url = home.appendingPathComponent("Notebook", isDirectory: true)
        if !manager.fileExists(atPath: url.path) {
            if !UserDefaults.standard.bool(forKey: key("starterInstalled")),
                let sample = Bundle.main.url(forResource: "Starter", withExtension: nil)
            {
                let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try manager.copyItem(at: sample, to: staging)
                defer { try? manager.removeItem(at: staging) }
                #if DEBUG && targetEnvironment(simulator)
                    if testing != nil, let raw = ProcessInfo.processInfo.environment["ZIRCONIA_TEST_FILES"] {
                        let files = try JSONDecoder().decode([String: Data].self, from: Data(raw.utf8))
                        for (name, data) in files where !name.hasPrefix(".") && !name.contains("/") {
                            try data.write(to: staging.appendingPathComponent(name), options: .withoutOverwriting)
                        }
                    }
                #endif
                try manager.moveItem(at: staging, to: url)
            } else {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
        UserDefaults.standard.set(true, forKey: key("starterInstalled"))
        return FileScope(url)
    }
}

// NSFileCoordinator retains presenters. Detach for the entire time the app
// is suspended so a provider never waits for a suspended operation queue.
private final class FolderPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let notify: (URL?) -> Void
    init(_ url: URL, notify: @escaping (URL?) -> Void) {
        self.notify = notify
        presentedItemURL = url
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }
    func presentedItemDidChange() { notify(nil) }
    func presentedItemDidMove(to newURL: URL) { notify(nil) }
    func presentedSubitemDidAppear(at url: URL) { notify(url) }
    func presentedSubitemDidChange(at url: URL) { notify(url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
        notify(oldURL)
        notify(newURL)
    }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        notify(url)
        completionHandler(nil)
    }
}

private final class WeakRef<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

@MainActor @Observable final class Notebook {
    private static var open = [String: WeakRef<Notebook>]()
    static func obtain(scope: FileScope, single: Bool, local: Bool) async throws -> Notebook {
        let key = (single ? "file-" : "folder-") + scope.url.standardizedFileURL.path
        if let book = open[key]?.value { return book }
        let vault: Vault? = try await DispatchQueue.documents.perform {
            if single { return nil }
            let cache = URL.cachesDirectory.appendingPathComponent("Indexes", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            return try Vault(root: scope.url, cache: cache, scope: scope)
        }
        if let book = open[key]?.value { return book }
        let book = Notebook(scope: scope, vault: vault, local: local)
        open = open.filter { $0.value.value != nil }
        open[key] = WeakRef(book)
        book.resume()
        return book
    }

    let scope: FileScope
    let vault: Vault?
    let local: Bool
    private(set) var state: IndexState?
    private(set) var generation = 0
    @ObservationIgnored private(set) var changedFolders = Set<String>()
    @ObservationIgnored private var listingChanges = Set<String>()
    private func invalidateListings(_ paths: [String]) {
        for path in paths {
            listingChanges.insert(path.parentPath)
            listingChanges.insert(path)
        }
    }
    private(set) var searching = false
    var indexError: String?
    var order: FileOrder {
        didSet {
            if let vault { UserDefaults.standard.set(try? JSONEncoder().encode(order), forKey: "order-" + vault.id) }
        }
    }
    var marks: [String: ItemMark] {
        didSet {
            if let vault { UserDefaults.standard.set(try? JSONEncoder().encode(marks), forKey: "marks-" + vault.id) }
        }
    }
    var favorites: [String] {
        didSet {
            if let vault { UserDefaults.standard.set(favorites, forKey: "favorites-" + vault.id) }
        }
    }
    @ObservationIgnored private var observer: FolderPresenter?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private var fullScan = false
    @ObservationIgnored private var tabs = [WeakRef<NoteTab>]()
    @ObservationIgnored private var notifications = [NSObjectProtocol]()
    var title: String { vault?.root.lastPathComponent ?? "Files" }
    var members: [NoteTab] { tabs.compactMap(\.value).filter { $0.book === self } }

    private init(scope: FileScope, vault: Vault?, local: Bool) {
        self.scope = scope
        self.vault = vault
        self.local = local
        let defaults = UserDefaults.standard
        let key = vault?.id ?? ""
        order =
            defaults.data(forKey: "order-" + key).flatMap { try? JSONDecoder().decode(FileOrder.self, from: $0) }
            ?? FileOrder()
        marks =
            defaults.data(forKey: "marks-" + key).flatMap {
                try? JSONDecoder().decode([String: ItemMark].self, from: $0)
            } ?? [:]
        favorites = defaults.stringArray(forKey: "favorites-" + key) ?? []
        let center = NotificationCenter.default
        notifications.append(
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.pause() }
            })
        notifications.append(
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
            })
    }
    deinit {
        vault?.cancel()
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        debounce?.cancel()
    }

    func attach(_ tab: NoteTab) {
        tabs.removeAll { $0.value == nil || $0.value === tab }
        tabs.append(WeakRef(tab))
    }

    func toggleFavorite(_ path: String) {
        if favorites.contains(path) { favorites.removeAll { $0 == path } } else { favorites.append(path) }
    }

    nonisolated func url(_ path: String) throws -> URL {
        if let vault {
            let file = vault.url(path)
            guard !path.isEmpty, vault.relative(file) == path else {
                throw AppError("Choose a file inside this folder.")
            }
            return file
        }
        guard path == scope.url.lastPathComponent else { throw StorageIssue.missing }
        return scope.url
    }

    private func pause() {
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
        observer = nil
        debounce?.cancel()
        vault?.cancel()
    }

    private func resume() {
        guard observer == nil else { return }
        let presenter = FolderPresenter(scope.url) { [weak self] url in
            Task { @MainActor in
                guard let self else { return }
                if let url, let path = self.vault?.relative(url) { self.schedule([path]) } else { self.schedule([]) }
            }
        }
        observer = presenter
        NSFileCoordinator.addFilePresenter(presenter)
        refresh()
    }

    func schedule(_ paths: [String], contentsOnly: Bool = false) {
        if !contentsOnly || order.key == .modified { invalidateListings(paths) }
        pending.formUnion(paths)
        if paths.isEmpty { fullScan = true }
        guard debounce == nil || debounce?.isCancelled == true else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self else { return }
            self.debounce = nil
            self.refresh()
        }
    }

    func refresh(_ paths: [String] = []) {
        if paths.isEmpty && pending.isEmpty { fullScan = true }
        pending.formUnion(paths)
        invalidateListings(paths)
        if fullScan || !listingChanges.isEmpty {
            changedFolders = fullScan || listingChanges.count > 1024 ? [] : listingChanges
            listingChanges.removeAll(keepingCapacity: true)
            generation &+= 1
        }
        for tab in members where fullScan || pending.contains(tab.path) { tab.checkExternal() }
        guard let vault, !searching else { return }
        let batch = fullScan || pending.count > 500 ? [] : Array(pending)
        pending.removeAll()
        fullScan = false
        searching = true
        indexError = nil
        let progress = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(330))
                guard !Task.isCancelled, let self else { return }
                self.state = try? vault.status()
            }
        }
        Task { [weak self] in
            let outcome: Result<IndexState, Error>
            do {
                let result = try await vault.indexing.perform {
                    if batch.isEmpty { return try vault.scan() }
                    try vault.refresh(batch)
                    return try vault.status()
                }
                outcome = .success(result)
            } catch { outcome = .failure(error) }
            progress.cancel()
            guard let self else { return }
            self.searching = false
            do { self.state = try outcome.get() } catch { self.indexError = error.localizedDescription }
            if self.observer != nil && (!self.pending.isEmpty || self.fullScan) { self.refresh() }
        }
    }
}
