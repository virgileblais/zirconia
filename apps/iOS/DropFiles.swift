import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

extension ItemActions {
    static let localType = "com.virgileblais.zirconia.selection"
    func dragProviders(_ entry: Entry, in vault: Vault?) -> [NSItemProvider] {
        dragging = nil
        guard let vault else { return [] }
        let list = selected[entry.path] == nil ? [entry] : selection
        guard let group = try? FileBundle(list, in: vault) else { return [] }
        dragging = group
        let token = group.token
        return group.targets.map { item in
            let provider = NSItemProvider()
            // Other apps receive one real file per selected root. The local drop
            // handler recognizes the entire selection using a process-only token.
            provider.registerDataRepresentation(forTypeIdentifier: Self.localType, visibility: .ownProcess) {
                callback in
                callback(Data(token.utf8), nil)
                return nil
            }
            provider.suggestedName = item.url.lastPathComponent
            let type = item.directory ? UTType.folder : UTType(filenameExtension: item.url.pathExtension) ?? .data
            provider.registerFileRepresentation(
                forTypeIdentifier: type.identifier, fileOptions: [.openInPlace], visibility: .all
            ) { callback in
                guard item.isCurrent else {
                    callback(nil, false, StorageIssue.missing)
                    return nil
                }
                callback(item.url, true, nil)
                return nil
            }
            return provider
        }
    }

    func receiveLocal(_ providers: [NSItemProvider], action: @escaping (FileBundle) -> Void) -> Bool {
        guard let group = dragging,
            let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Self.localType) })
        else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.localType) { data, _ in
            guard data == Data(group.token.utf8) else { return }
            Task { @MainActor in action(group) }
        }
        return true
    }
}

/// Install a single drag interaction on each visible row so UIKit can transfer
/// every selected item without covering taps, context menus or swipe actions.
struct FileDrag: UIViewRepresentable {
    let space: Workspace
    let entry: Entry

    func makeUIView(context: Context) -> Source { Source() }
    func updateUIView(_ source: Source, context: Context) {
        source.space = space
        source.entry = entry
    }

    final class Source: UIView, UIDragInteractionDelegate {
        weak var space: Workspace?
        var entry: Entry?
        private lazy var drag = UIDragInteraction(delegate: self)
        private var token: String?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            drag.view?.removeInteraction(drag)
            guard window != nil else { return }
            var row = superview
            while let view = row {
                if view is UICollectionViewCell || view is UITableViewCell {
                    drag.isEnabled = true
                    view.addInteraction(drag)
                    return
                }
                row = view.superview
            }
        }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem]
        {
            guard let entry, let space else { return [] }
            let providers = space.files.dragProviders(entry, in: space.book?.vault)
            token = space.files.dragging?.token
            return providers.map { UIDragItem(itemProvider: $0) }
        }

        func dragInteraction(
            _ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation
        ) {
            if let token, space?.files.dragging?.token == token { space?.files.dragging = nil }
            token = nil
        }
    }
}

struct FolderDrop: ViewModifier {
    let space: Workspace
    let path: String
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(hovering ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .onDrop(of: [ItemActions.localType], isTargeted: $hovering) { providers in
                space.files.receiveLocal(providers) { space.move($0, into: path) }
            }
    }
}

extension WritingView: UIDropInteractionDelegate, UITextDropDelegate {
    private func handlesFiles(_ session: UIDropSession) -> Bool {
        guard buffer?.markdown == true, tab?.book.vault != nil else { return false }
        return session.items.contains { item in
            let p = item.itemProvider
            return p.hasItemConformingToTypeIdentifier(ItemActions.localType)
                || p.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                || p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || (p.suggestedName?.ext.isEmpty == false
                    && p.hasItemConformingToTypeIdentifier(UTType.data.identifier))
        }
    }
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: UITextDropRequest)
        -> UITextDropProposal
    {
        handlesFiles(drop.dropSession) ? UITextDropProposal(operation: .cancel) : drop.suggestedProposal
    }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        handlesFiles(session)
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard let tab, let vault = tab.book.vault, let buffer else { return }
        if let position = closestPosition(to: session.location(in: self)) {
            let offset = offset(from: beginningOfDocument, to: position)
            selectedRange = NSRange(location: offset, length: 0)
        }
        let providers = session.items.map(\.itemProvider)
        if space?.files.receiveLocal(
            providers,
            action: { group in
                guard group.vault === vault, tab.buffer === buffer else { return }
                tab.attach(group.targets.filter { !$0.directory && $0.isCurrent }.map { .file($0.url) })
            }) == true
        {
            return
        }
        let stamp = buffer.revision
        let range = buffer.sourceSelection
        Task {
            var paths = [String]()
            for provider in providers {
                do {
                    let path = try await Self.saveDrop(provider, in: vault)
                    paths.append(path)
                } catch { tab.error = error.localizedDescription }
            }
            guard !paths.isEmpty else { return }
            tab.book.schedule(paths)
            guard tab.buffer === buffer else { return }
            let target = stamp == buffer.revision ? range : NSRange(location: buffer.sourceSelection.end, length: 0)
            buffer.insertBlock(paths.map { "![[/\($0.wikiComponent)]]" }.joined(separator: "\n\n"), at: target)
        }
    }

    private static func saveDrop(_ provider: NSItemProvider, in vault: Vault) async throws -> String {
        guard
            let type = provider.registeredContentTypes.first(where: {
                $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .directory)
            })
        else { throw AppError("Choose a regular file to attach.") }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                continuation.resume(
                    with: Result {
                        if let error { throw error }
                        guard let url else { throw StorageIssue.missing }
                        // Provider URLs are only valid until this callback returns.
                        return try AttachmentStore.store(.file(url), into: vault)
                    })
            }
        }
    }
}
