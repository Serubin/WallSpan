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

    private func height(_ tile: WallpaperChoice.Tile, library: WallpaperLibrary? = nil) -> CGFloat {
        let library = library ?? WallpaperLibrary(queue: DispatchQueue(label: "test"))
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

    func testATileKeepsItsHeightWhileItIsBeingApplied() throws {
        let fixture = try ApplyingFixture()
        defer { fixture.remove() }
        try fixture.open()
        let dunes = fixture.tile("Dunes")
        let ready = height(dunes, library: fixture.library)
        XCTAssertGreaterThan(ready, 100)
        fixture.library.click(dunes)
        XCTAssertEqual(fixture.library.applying?.target, dunes.id)
        XCTAssertEqual(height(dunes, library: fixture.library), ready, accuracy: 0.5,
                       "the applying overlay changed the tile's height")
        fixture.library.windowDidClose()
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
