// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit

extension NSScreen {
    /// The `CGDirectDisplayID` behind this screen. Optional, not 0: 0 looks valid, so
    /// substituting it defers an unidentifiable screen's failure downstream.
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// One physical display in the global (virtual desktop) coordinate space. `frame` is y-up
/// points, as `NSScreen.frame` reports it; a rotated panel already reports rotated dims.
public struct DisplayInfo: Equatable, Codable {
    public let id: CGDirectDisplayID
    public let name: String
    public let frame: CGRect
    public let scale: CGFloat
    /// The panel's own pixel grid, oriented like the backing store, which a scaled mode's
    /// backing store can exceed. Not part of any fingerprint: it only bounds how large a
    /// dynamic render is made.
    public var nativePixelSize: CGSize? = nil

    public var pixelWidth: Int { Int((frame.width * scale).rounded()) }
    public var pixelHeight: Int { Int((frame.height * scale).rounded()) }

    /// What a dynamic render draws at: the backing store scaled down to fit the native panel,
    /// at least 1x1. A non-finite size stays non-finite so the memory check refuses it.
    public var renderPixelSize: CGSize {
        let w = Double(frame.width * scale), h = Double(frame.height * scale)
        guard w.isFinite, h.isFinite else { return CGSize(width: Double.infinity, height: Double.infinity) }
        guard w > 0, h > 0 else { return CGSize(width: 1, height: 1) }
        var k = 1.0
        if let n = nativePixelSize, n.width > 0, n.height > 0 {
            k = min(1, Double(n.width) / w, Double(n.height) / h)
        }
        return CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
    }

    /// One CGDisplayMode as the native-size picker sees it.
    typealias Mode = (width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, ioFlags: UInt32)

    static let nativeModeFlag: UInt32 = 0x0200_0000

    /// The panel's native pixels from its mode list: the mode macOS flags native, else the
    /// largest 1x mode. A HiDPI mode is never taken for native, and nil means unknown.
    static func nativePixelSize(modes: [Mode]) -> CGSize? {
        func area(_ m: Mode) -> Int { m.pixelWidth.multipliedReportingOverflow(by: m.pixelHeight).partialValue }
        let usable = modes.filter { $0.pixelWidth > 0 && $0.pixelHeight > 0 }
        let pick = usable.filter { $0.ioFlags & nativeModeFlag != 0 }.max { area($0) < area($1) }
            ?? usable.filter { $0.pixelWidth == $0.width && $0.pixelHeight == $0.height }
                .max { area($0) < area($1) }
        return pick.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
    }

    /// Native pixels of an attached display, oriented to match its backing store. The mode
    /// list is already rotated on some Macs and not on others, so rotation is not consulted.
    static func nativePixelSize(of id: CGDirectDisplayID, backingPixels: CGSize) -> CGSize? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).map {
            Mode(width: $0.width, height: $0.height, pixelWidth: $0.pixelWidth,
                 pixelHeight: $0.pixelHeight, ioFlags: $0.ioFlags)
        }
        guard let native = nativePixelSize(modes: modes) else { return nil }
        let current = CGDisplayCopyDisplayMode(id).map {
            CGSize(width: $0.pixelWidth, height: $0.pixelHeight)
        }
        return orientedNative(native, currentModePixels: current, backingPixels: backingPixels)
    }

    /// `native` transposed only when the current mode is the backing store turned on its
    /// side, i.e. the mode list is unrotated while the screen is rotated. Whole pixels.
    static func orientedNative(
        _ native: CGSize, currentModePixels: CGSize?, backingPixels: CGSize
    ) -> CGSize {
        guard let mode = currentModePixels,
              let m = wholePixels(mode), let b = wholePixels(backingPixels),
              m != b, m == (width: b.height, height: b.width)
        else { return native }
        return CGSize(width: native.height, height: native.width)
    }

    private static func wholePixels(_ size: CGSize) -> (width: Int, height: Int)? {
        guard size.width.isFinite, size.height.isFinite,
              abs(size.width) < 1e9, abs(size.height) < 1e9 else { return nil }
        return (Int(size.width.rounded()), Int(size.height.rounded()))
    }
}

public enum LayoutError: Error, CustomStringConvertible {
    case noScreens

    public var description: String {
        switch self {
        case .noScreens: return "no displays found"
        }
    }
}

/// The full display arrangement plus the union rect that a spanned wallpaper maps onto.
public struct Layout {
    public let displays: [DisplayInfo]
    public let union: CGRect

    public init(displays: [DisplayInfo]) throws {
        guard let first = displays.first else { throw LayoutError.noScreens }
        self.displays = displays
        self.union = displays.dropFirst().reduce(first.frame) { $0.union($1.frame) }
    }

    /// Reads the arrangement macOS already knows from System Settings > Displays.
    public static func current() throws -> Layout {
        let infos = NSScreen.screens.compactMap { screen -> DisplayInfo? in
            guard let id = screen.displayID else { return nil }
            let backing = CGSize(
                width: (screen.frame.width * screen.backingScaleFactor).rounded(),
                height: (screen.frame.height * screen.backingScaleFactor).rounded())
            return DisplayInfo(
                id: id,
                name: screen.localizedName,
                frame: screen.frame,
                scale: screen.backingScaleFactor,
                nativePixelSize: DisplayInfo.nativePixelSize(of: id, backingPixels: backing)
            )
        }
        return try Layout(displays: infos)
    }

    /// One decode must satisfy the most demanding display, so source resolution is sized
    /// against the highest backing scale rather than per-screen.
    public var maxScale: CGFloat { displays.map(\.scale).max() ?? 1 }

    /// Fraction of the union rect covered by a display; the rest is never shown. Sums
    /// per-display areas, which would over-count on overlap — but `NSScreen.screens`
    /// reports a mirrored set as one screen. Clamped for safety.
    public var coverage: Double {
        let covered = displays.reduce(0.0) { $0 + Double($1.frame.width * $1.frame.height) }
        let total = Double(union.width * union.height)
        guard total > 0 else { return 0 }
        return min(1.0, covered / total)
    }

    /// Stable identity for the arrangement: a change of resolution, position, rotation or
    /// scale invalidates the render cache.
    public var fingerprint: String {
        let canonical = displays
            .map { "\($0.id):\($0.frame.minX),\($0.frame.minY),\($0.frame.width),\($0.frame.height)@\($0.scale)" }
            .sorted()
            .joined(separator: "|")
        return sha256Hex(canonical)
    }
}

extension Layout: CustomStringConvertible {
    public var description: String {
        var out = "displays: \(displays.count)\n"
        for (i, d) in displays.enumerated() {
            out += String(
                format: "  [%d] %@\n      frame  = (%.0f, %.0f, %.0f, %.0f) pt\n      pixels = %dx%d @%.1fx\n      id     = %u\n",
                i, d.name, d.frame.minX, d.frame.minY, d.frame.width, d.frame.height,
                d.pixelWidth, d.pixelHeight, d.scale, d.id
            )
        }
        out += String(
            format: "union: (%.0f, %.0f, %.0f, %.0f)  aspect %.4f\ncoverage: %.1f%% (%.1f%% of every source image falls in dead space)\nfingerprint: %@",
            union.minX, union.minY, union.width, union.height,
            union.width / union.height,
            coverage * 100, (1 - coverage) * 100,
            String(fingerprint.prefix(16))
        )
        return out
    }
}
