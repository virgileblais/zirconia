import Foundation

/// The sidebar, Quick Open and inline links each own a search. Only the current request
/// may replace its rows, display an error, or act on a pending Return.
package final class FileSearch {
    private let limit: Int
    private let delay: TimeInterval
    package private(set) var query: String?
    package private(set) var matches = [Entry]()
    package private(set) var message = ""
    package private(set) var hasResponse = false
    private var vault: Vault?
    private var scope = SearchScope.all
    private var pending: BlockOperation?
    private var generation = 0
    private var returnWhenReady = false
    private var needsRefresh = false
    package var onChange: (() -> Void)?
    package var onReturn: (() -> Void)?
    package var isPending: Bool { pending != nil }

    package init(limit: Int = 150, delay: TimeInterval = 0.055) {
        self.limit = limit
        self.delay = delay
    }

    deinit { pending?.cancel() }

    package func discard() {
        guard query != nil else { return }
        cancel()
        vault = nil
        query = nil
        clearRows()
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        generation &+= 1
        returnWhenReady = false
        needsRefresh = false
    }

    private func clearRows() {
        hasResponse = false
        matches.removeAll()
        message = query == nil ? "" : "Searching…"
        onChange?()
    }

    package func search(_ text: String, vault: Vault, scope: SearchScope = .all) {
        guard text != query || self.vault !== vault || self.scope != scope else { return }
        cancel()
        self.vault = vault
        self.scope = scope
        query = text
        schedule()
        clearRows()
    }

    package func refresh() {
        // Coalesce index updates without continually resetting the debounce
        // interval when a large folder is changing under a live search.
        if isPending { needsRefresh = true } else { schedule() }
    }

    package func accept() {
        if isPending {
            returnWhenReady = true
        } else if query != nil {
            onReturn?()
        }
    }

    private func schedule() {
        guard let vault, let query else { return }
        generation &+= 1
        let id = generation
        let job = BlockOperation { [weak self, scope, limit] in
            let index = try? vault.status()
            let result = Result { try vault.search(query, scope: scope, limit: limit) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                self.pending = nil
                self.hasResponse = true
                switch result {
                case .success(let list):
                    self.matches = list
                    self.message = list.isEmpty ? "No matches" : ""
                    if let index, index.busy, list.count < limit {
                        if list.isEmpty { self.message = "Indexing…" }
                        self.awaitIndexChange(after: index.indexed, generation: id)
                    }
                case .failure(let error):
                    self.matches = []
                    self.message = error.localizedDescription
                }
                let accept = self.returnWhenReady
                self.returnWhenReady = false
                let refresh = self.needsRefresh
                self.needsRefresh = false
                self.onChange?()
                if accept { self.onReturn?() }
                if refresh && self.generation == id { self.schedule() }
            }
        }
        pending = job
        let queue = scope == .names || scope == .quickOpen ? vault.searchingNames : vault.searching
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak job] in
            guard let job, !job.isCancelled else { return }
            queue.addOperation(job)
        }
    }

    // A scan publishes batches before it finishes. Only re-query after a
    // commit, and stop watching as soon as this search changes or is dismissed.
    private func awaitIndexChange(after count: Int, generation id: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.generation == id, let index = try? self.vault?.status() else { return }
            if !index.busy || index.indexed != count {
                self.schedule()
            } else {
                self.awaitIndexChange(after: count, generation: id)
            }
        }
    }
}
