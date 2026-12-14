import AppKit
import SwiftUI

extension HeadroomStatus {
    var color: Color {
        switch self {
        case .good: .green
        case .caution: .yellow
        case .critical: .red
        }
    }

    var nsColor: NSColor {
        switch self {
        case .good: .systemGreen
        case .caution: .systemYellow
        case .critical: .systemRed
        }
    }

    var accessibilityName: String {
        switch self {
        case .good: "plenty of room"
        case .caution: "getting tight"
        case .critical: "critical"
        }
    }
}

/// Colours for the stacked bar and its legend.
enum SegmentColor {
    static let llm = Color.purple
    static let apps = Color.blue
    static let system = Color.orange
    static let compressed = Color.pink
    static let free = Color.secondary.opacity(0.25)
}

/// A coloured dot for the menu bar. MenuBarExtra renders SF Symbols as templates (monochrome),
/// so the dot is drawn into a non-template NSImage to keep its colour.
enum StatusDot {
    @MainActor
    static func image(for status: HeadroomStatus, diameter: CGFloat = 8) -> NSImage {
        let color = status.nsColor
        let image = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
