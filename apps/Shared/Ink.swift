#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

extension NoteInk {
    #if os(macOS)
        static func hex(_ rgb: Int, alpha: CGFloat = 1) -> NoteInk {
            NoteInk(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        static func adaptive(_ light: Int, _ dark: Int) -> NoteInk {
            NoteInk(name: nil) { a in .hex(a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) }
        }
    #else
        static func hex(_ rgb: Int, alpha: CGFloat = 1) -> NoteInk {
            NoteInk(
                red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        static func adaptive(_ light: Int, _ dark: Int) -> NoteInk {
            NoteInk { .hex($0.userInterfaceStyle == .dark ? dark : light) }
        }
        static var secondaryLabelColor: NoteInk { .secondaryLabel }
        static var tertiaryLabelColor: NoteInk { .tertiaryLabel }
        static var separatorColor: NoteInk { .separator }
    #endif
    // A neutral accent for interactive text and symbols on light and dark paper.
    static let zircon = NoteInk.adaptive(0x324F64, 0xEFF9FF)
    static let page = NoteInk.adaptive(0xFFFFFF, 0x191B1E)
    static let ink = NoteInk.adaptive(0x202428, 0xEBEFF2)
    static let mutedInk = NoteInk.adaptive(0x616973, 0xB5BDC6)
    static let subtle = NoteInk.adaptive(0xF3F6F8, 0x272C30)
    static let hairline = NoteInk.separatorColor
    static let azure = NoteInk.adaptive(0x2673CB, 0x79BCFF)
    static let colors = ["yellow", "orange", "pink", "purple", "blue", "green"]
    static func named(_ name: String) -> NoteInk {
        let value = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if value.count == 6, let rgb = Int(value, radix: 16) { return .hex(rgb) }
        switch value {
        case "purple", "violet": return .systemPurple
        case "crystal", "silver": return .zircon
        case "indigo": return .systemIndigo
        case "blue": return .azure
        case "teal", "cyan": return .systemTeal
        case "green": return .adaptive(0x168656, 0x68DCA2)
        case "orange", "amber": return .systemOrange
        case "red": return .systemRed
        case "pink", "rose": return .systemPink
        case "yellow": return .systemYellow
        case "gray", "grey": return .mutedInk
        default: return .zircon
        }
    }
    static func mark(_ name: String) -> NoteInk {
        let color: NoteInk
        switch name {
        case "green": color = .hex(0x46D991)
        case "blue": color = .hex(0x62B2FF)
        case "pink": color = .hex(0xFF88B9)
        case "purple": color = .hex(0xB798FF)
        case "orange": color = .hex(0xFFAB51)
        default: color = name.hasPrefix("#") ? .named(name) : .hex(0xFFDA32)
        }
        return color.withAlphaComponent(0.36)
    }
}
