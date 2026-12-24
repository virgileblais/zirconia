import Foundation

/// The sidebar, Quick Open and inline links each own a search. Only the current request
/// may replace its rows, display an error, or act on a pending Return.
final class FileSearch {
    private let limit: Int
    private let delay: TimeInterval
    private(set) var query: String?
    private(set) var matches = [Entry]()
    private(set) var message = ""
    private var vault: Vault?
    private var names = false
    private var pending: DispatchWorkItem?
    private var generation = 0
    private var returnWhenReady = false
    private var needsRefresh = false
    var onChange: (() -> Void)?
    var onReturn: (() -> Void)?
    var isPending: Bool { pending != nil }

    init(limit: Int = 150, delay: TimeInterval = 0.055) {
        self.limit = limit
        self.delay = delay
    }

    func discard() {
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
        matches.removeAll()
        message = ""
        onChange?()
    }

    func search(_ text: String, vault: Vault, names: Bool) {
        guard text != query || self.vault !== vault || self.names != names else { return }
        cancel()
        self.vault = vault
        self.names = names
        query = text
        schedule()
        clearRows()
    }

    func refresh() {
        // Coalesce index updates without continually resetting the debounce
        // interval when a large folder is changing under a live search.
        if isPending { needsRefresh = true } else { schedule() }
    }

    func accept() {
        if isPending {
            returnWhenReady = true
        } else if query != nil {
            onReturn?()
        }
    }

    private func schedule() {
        guard let vault, let query else { return }
        let id = generation
        let job = DispatchWorkItem { [weak self, names, limit] in
            let result = Result { try vault.search(query, names: names, limit: limit) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                self.pending = nil
                switch result {
                case .success(let list):
                    self.matches = list
                    self.message = list.isEmpty ? "No matches" : ""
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
        vault.searching.asyncAfter(deadline: .now() + delay, execute: job)
    }
}
