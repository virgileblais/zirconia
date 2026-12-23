import Foundation

// A temporary, writable notebook created only by the native test harness.
enum NotebookFixture {
    static let home = "Research/The color of light.md"
    static let pinned = ["Using Zirconia.md", "Projects/Prism study.md"]
    static let expanded = ["Research", "Journal"]
    static let icons = [
        "Using Zirconia.md": FileIcon(symbol: "sparkles", color: "gray"),
        "Projects/Prism study.md": FileIcon(symbol: "triangle", color: "orange"),
        home: FileIcon(symbol: "sun.max", color: "gray"),
        "Research/Visible spectrum.md": FileIcon(symbol: "rainbow", color: "teal"),
        "Research/Refraction.md": FileIcon(symbol: "arrow.triangle.branch", color: "blue"),
        "Journal/Field notes.md": FileIcon(symbol: "leaf", color: "green"),
        "Journal/Observations.md": FileIcon(symbol: "binoculars", color: "orange"),
        "Research": FileIcon(symbol: "folder", color: "gray"),
        "Projects": FileIcon(symbol: "folder", color: "blue"),
        "Journal": FileIcon(symbol: "folder", color: "blue"),
        "Attachments": FileIcon(symbol: "folder", color: "blue"),
    ]
}

extension Workspace {
    var fixture: URL {
        precondition(testing)
        return scratch!.appendingPathComponent("Research notes", isDirectory: true)
    }
}
