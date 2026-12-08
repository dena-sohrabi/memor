import AppKit

// AppKit standing in for UIKit, for the few things the study pal's pen uses.

typealias UIColor = NSColor

extension NSColor {
    /// Like UIKit's: says whether it worked, and works for grays (an
    /// NSColor that isn't RGB throws an exception otherwise).
    @discardableResult
    func getHue(_ hue: UnsafeMutablePointer<CGFloat>, saturation: UnsafeMutablePointer<CGFloat>,
                brightness: UnsafeMutablePointer<CGFloat>, alpha: UnsafeMutablePointer<CGFloat>) -> Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        rgb.getHue(Optional(hue), saturation: Optional(saturation), brightness: Optional(brightness), alpha: Optional(alpha))
        return true
    }

    /// Like UIKit's, and works for grays.
    func getRed(_ red: UnsafeMutablePointer<CGFloat>, green: UnsafeMutablePointer<CGFloat>,
                blue: UnsafeMutablePointer<CGFloat>, alpha: UnsafeMutablePointer<CGFloat>) {
        guard let rgb = usingColorSpace(.sRGB) else { return }
        rgb.getRed(Optional(red), green: Optional(green), blue: Optional(blue), alpha: Optional(alpha))
    }
}
