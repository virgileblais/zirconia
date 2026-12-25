import Foundation

/// Keep the original URL alive for the entire operation, including queued
/// index reads. Resolving a symlink can discard the URL's access token.
package final class FileScope: @unchecked Sendable {
    package let url: URL
    private let acquired: Bool

    package init(_ url: URL) {
        self.url = url
        // An app-owned file already has access and can return false here.
        acquired = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if acquired { url.stopAccessingSecurityScopedResource() }
    }

    package func bookmark() throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    package convenience init(bookmark: Data) throws {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        // Renew bookmarks after a successful open, including stale but resolvable ones.
        self.init(url)
    }

    /// Coordinate a directory read without asking the provider to materialize
    /// every child. Reject a move while the engine still holds the previous root.
    func reading<T>(_ body: () throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { location in
            result = Result {
                guard
                    location.standardizedFileURL.resolvingSymlinksInPath().path
                        == url.standardizedFileURL.resolvingSymlinksInPath().path
                else { throw AppError("The folder moved. Open it again in Files.") }
                return try body()
            }
        }
        if let error { throw error }
        guard let result else { throw AppError("The folder is no longer available.") }
        return try result.get()
    }
}
