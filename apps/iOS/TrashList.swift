import SwiftUI
import ZirconiaCore
import ZirconiaStorage

struct TrashList: View {
    let book: Notebook
    let vault: Vault
    @State private var items: [RecoveredItem]?
    @State private var problem: String?
    @State private var restoring = false
    var body: some View {
        List {
            Section {
                if let items {
                    if items.isEmpty { Text("No items in notebook trash.").foregroundStyle(.secondary) }
                    ForEach(items) { item in
                        HStack {
                            Image(systemName: item.target.directory ? "folder" : FileKind(item.original).symbol)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading) {
                                Text(item.original).font(.callout).lineLimit(2)
                                Text(item.date, format: .dateTime.month().day().hour().minute()).font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { restore(item) }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                } else {
                    ProgressView()
                }
            } footer: {
                Text(
                    "Files normally go to Recently Deleted in Files. If a provider has no Trash, Zirconia moves items to .Zirconia-Trash in this notebook. Restore returns an item to its original folder, or to the notebook root if that folder is missing."
                )
            }
        }.navigationTitle("Notebook Trash")
            .task {
                do {
                    items = try await DispatchQueue.documents.perform { try NotebookItems(vault).recentlyRemoved() }
                } catch {
                    problem = error.localizedDescription
                    items = []
                }
            }
            .disabled(restoring)
            .alert("Notebook Trash", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }
    private func restore(_ item: RecoveredItem) {
        restoring = true
        Task {
            defer { restoring = false }
            do {
                let path = try await DispatchQueue.documents.perform { try NotebookItems(vault).restore(item) }
                book.refresh([path])
                items?.removeAll { $0.id == item.id }
            } catch { problem = error.localizedDescription }
        }
    }
}
