// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

@MainActor
final class TileViewTests: XCTestCase {
    private struct Harness: View {
        let tile: WallpaperChoice.Tile
        let library: WallpaperLibrary
        @FocusState private var focus: String?

        var body: some View {
            TileView(tile: tile, library: library, width: 176, focus: $focus, move: { _ in })
        }
    }

    private func tile(
        _ name: String, availability: WallpaperChoice.Availability = .notDownloaded,
        download: WallpaperChoice.Download = .none
    ) -> WallpaperChoice.Tile {
        WallpaperChoice.Tile(
            id: "system:\(name)", name: name, section: .dynamic, availability: availability,
            download: download, argument: "system:\(name)", canTick: true)
    }

    private func height(_ tile: WallpaperChoice.Tile) -> CGFloat {
        let library = WallpaperLibrary(queue: DispatchQueue(label: "test"))
        let host = NSHostingView(rootView: Harness(tile: tile, library: library))
        return host.fittingSize.height
    }

    func testATileKeepsItsHeightInEveryDownloadState() {
        let ready = height(tile("A", availability: .ready))
        XCTAssertGreaterThan(ready, 100)
        let states: [(String, WallpaperChoice.Tile)] = [
            ("not downloaded", tile("B")),
            ("offered", tile("C", download: .offered(bytes: 12_000_000))),
            ("downloading", tile("D", download: .inProgress)),
            ("failed", tile("E", download: .failed("The disk is full, so nothing could be saved here."))),
        ]
        for (name, state) in states {
            XCTAssertEqual(height(state), ready, accuracy: 0.5, "\(name) changed the tile's height")
        }
    }

    func testTheWindowNamesABuiltInByItsNameNotItsFileID() throws {
        let body = #"{"schema":1,"status":{"currentImage":"/d/0123-ABCD.heic","currentEntry":"system:Sonoma"}}"#
        struct Wrapper: Decodable { var status: Contract.Status }
        let status = try JSONDecoder().decode(Wrapper.self, from: Data(body.utf8)).status
        let library = WallpaperLibrary(queue: DispatchQueue(label: "test"))
        library.update(status: status, agent: nil, layout: nil)
        XCTAssertEqual(library.current?.name, "Sonoma")
    }
}
