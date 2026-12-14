import SwiftUI

// Warstwa zgodności: wspólny silnik (odtwarzacz, miniatury, logotypy, okładki) używa nazw z UIKit.
// Na Apple TV ten plik nic nie dodaje; na macOS podstawia odpowiedniki z AppKit pod tymi samymi nazwami.

#if os(macOS)
import AppKit

typealias UIImage = NSImage

extension NSImage {
    convenience init(cgImage: CGImage) { self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)) }
    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    func pngData() -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
    func jpegData(compressionQuality q: CGFloat) -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: q])
    }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

/// Widok z warstwą (jak UIView): tło ustawiane kolorem, układ współrzędnych od góry.
class UIView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }
    var backgroundColor: NSColor? {
        didSet { layer?.backgroundColor = backgroundColor?.cgColor }
    }
    override var isFlipped: Bool { true }
}

extension NSView.AutoresizingMask {
    static let flexibleWidth: NSView.AutoresizingMask = .width
    static let flexibleHeight: NSView.AutoresizingMask = .height
}

/// Odświeżanie ekranu, na którym jest okno (do raportu: liczba klatek obrazu a ekran).
struct UIScreen {
    static var main: UIScreen { UIScreen() }
    var maximumFramesPerSecond: Int { NSScreen.main?.maximumFramesPerSecond ?? 60 }
}
#endif
