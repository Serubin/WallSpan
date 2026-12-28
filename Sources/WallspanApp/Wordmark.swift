// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import SwiftUI

/// "Wall", the accent seam, then a raised "span", redrawn from `brand/wallspan-lockup-horizontal.svg`.
/// The app draws it rather than loading an image; see brand/README.md.
struct Wordmark: View {
    struct Metrics {
        let size: CGFloat
        let seamWidth: CGFloat
        let seamHeight: CGFloat
        let gap: CGFloat
        let raise: CGFloat

        static let band = Metrics(size: 18, seamWidth: 2, seamHeight: 20, gap: 3, raise: 2)
        static let about = Metrics(size: 26, seamWidth: 2, seamHeight: 30, gap: 4, raise: 3)
    }

    static let accent = Color(red: 0x3D / 255, green: 0x7B / 255, blue: 0xE8 / 255)

    let metrics: Metrics
    let ink: Color

    var body: some View {
        HStack(alignment: .center, spacing: metrics.gap) {
            word("Wall")
            Capsule()
                .fill(Self.accent)
                .frame(width: metrics.seamWidth, height: metrics.seamHeight)
            // An offset moves the word without changing the row's height.
            word("span").offset(y: -metrics.raise)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wallspan")
    }

    private func word(_ text: String) -> some View {
        Text(text)
            .font(.system(size: metrics.size, weight: .semibold))
            .tracking(-metrics.size * 2.4 / 72)
            .foregroundStyle(ink)
            .lineLimit(1)
            .fixedSize()
    }
}
