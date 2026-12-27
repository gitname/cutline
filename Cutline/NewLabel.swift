// The "New" label before the name of a feature that just arrived (owner's request, 26/12/2026), so it stands out after an
// update. It shows in one version only: the next update takes it away by itself.
//
// Every new feature gets a case here, with the version it comes out in, and its menu items use `NewLabel`. A version
// that isn't out yet (a feature in the queue) shows the label too, in the builds made before it.
import AppKit
import SwiftUI

enum NewFeature: CaseIterable {
    case puzzle

    /// The version whose copies show the label.
    var version: String {
        switch self {
        // Came out in 1.12.0, hours before the label existed.
        case .puzzle: "1.12.1"
        }
    }

    var isNew: Bool {
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return version.compare(app, options: .numeric) != .orderedAscending
    }
}

/// A menu item's name in the menu bar, with the label before it while the feature is new.
struct NewLabel: View {
    let title: LocalizedStringKey
    let feature: NewFeature

    init(_ title: LocalizedStringKey, _ feature: NewFeature) {
        self.title = title
        self.feature = feature
    }

    var body: some View {
        if feature.isNew {
            Text(Image(nsImage: Self.pill)).baselineOffset(Self.drop) + Text(verbatim: "  ") + Text(title)
        } else {
            Text(title)
        }
    }

    /// The same for an AppKit menu (the canvas's right click).
    @MainActor static func apply(to item: NSMenuItem, _ feature: NewFeature) {
        guard feature.isNew else { return }
        let attachment = NSTextAttachment()
        attachment.image = pill
        attachment.bounds = CGRect(origin: CGPoint(x: 0, y: drop), size: pill.size)
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: "  " + item.title))
        text.addAttribute(.font, value: NSFont.menuFont(ofSize: 0), range: NSRange(location: 0, length: text.length))
        item.attributedTitle = text
    }

    /// How far below the text's baseline the pill goes, to sit in the middle of the line.
    private static let drop: CGFloat = -3

    /// White on the accent color. A bitmap at 3×: the menu bar keeps a drawn image at 1× and it would look jagged.
    @MainActor static let pill: NSImage = {
        let word = String(localized: "New")
        let text = NSAttributedString(string: word, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let textSize = text.size()
        let size = NSSize(width: ceil(textSize.width) + 12, height: 15)
        let image = NSImage(size: size)
        image.accessibilityDescription = word
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 3, pixelsHigh: Int(size.height) * 3,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: size.height / 2, yRadius: size.height / 2).fill()
        text.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(bitmap)
        return image
    }()
}
