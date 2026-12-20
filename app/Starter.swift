import Foundation

enum Starter {
    static let home = "Research/The color of light.md"
    static let pinned = ["Using Zirconia.md", "Projects/Prism study.md"]
    static let expanded = ["Research", "Journal"]
    static let icons = [
        "Using Zirconia.md": FileIcon(symbol: "sparkles", color: "purple"),
        "Projects/Prism study.md": FileIcon(symbol: "triangle", color: "orange"),
        home: FileIcon(symbol: "sun.max", color: "purple"),
        "Research/Visible spectrum.md": FileIcon(symbol: "rainbow", color: "teal"),
        "Research/Refraction.md": FileIcon(symbol: "arrow.triangle.branch", color: "blue"),
        "Journal/Field notes.md": FileIcon(symbol: "leaf", color: "green"),
        "Journal/Observations.md": FileIcon(symbol: "binoculars", color: "orange"),
        "Research": FileIcon(symbol: "folder", color: "purple"),
        "Projects": FileIcon(symbol: "folder", color: "blue"),
        "Journal": FileIcon(symbol: "folder", color: "blue"),
        "Attachments": FileIcon(symbol: "folder", color: "blue"),
    ]
    static func install(at url: URL) throws {
        guard let folder = Bundle.main.url(forResource: "Fieldbook", withExtension: nil) else {
            throw AppError("The bundled Fieldbook is missing.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: folder, to: url)
    }
}
