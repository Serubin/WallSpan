// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What the calibration window says and which state it is in, kept apart from the view so a
/// rule can be tested without one.
enum CalibrationText {
    enum Mode: Equatable {
        /// No layout yet and no failure: the first read is still running.
        case loading
        /// No layout and the read failed.
        case unreadable
        /// A layout that lists no displays.
        case noDisplays
        case single
        case several
    }

    /// With a layout, a later failure shows as a banner and leaves the mode alone.
    static func mode(layout: Contract.Layout?, failure: String?) -> Mode {
        guard let layout else { return failure == nil ? .loading : .unreadable }
        switch layout.displays.count {
        case 0: return .noDisplays
        case 1: return .single
        default: return .several
        }
    }

    static func role(for uuid: String, anchor: String?) -> String {
        uuid == anchor ? "Held still as the reference" : "You’re moving its picture"
    }

    static func gapTitle(_ gap: Contract.Gap, count: Int) -> String {
        count == 1 ? "Gap between the screens" : "Gap between \(gap.left) and \(gap.right)"
    }

    /// Millimetres, then pixels of the panel on the gap's left: two panels of differing density
    /// disagree on what a pixel is worth, so it is measured against one of them.
    static func gapDescription(_ gap: Contract.Gap, displays: [Contract.Display]) -> String {
        guard let left = displays.first(where: { $0.uuid == gap.leftUUID }) else {
            return String(format: "%.1f mm", gap.gapMM)
        }
        return String(format: "%.1f mm (%.0f px)", gap.gapMM, gap.gapMM * left.densityX)
    }

    static func sizeLine(for display: Contract.Display) -> String {
        String(format: "%.1f × %.1f mm", display.widthMM, display.heightMM)
    }
}
