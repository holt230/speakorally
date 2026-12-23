import AppKit
import Foundation

enum AppArtwork {
    // Read the bundled icon directly so Launch Services' cache for older
    // development builds cannot supply an outdated application image.
    static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }()
}
