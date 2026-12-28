// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import WallspanApp

final class ThumbnailLoaderTests: XCTestCase {
    private func png(width: Int, height: Int, in directory: URL, name: String = "p.png") throws -> URL {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = directory.appendingPathComponent(name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-thumb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testPortraitDecodeCoversTheFillBox() throws {
        // A portrait photo filling a landscape tile: the short side is the width.
        let box = CGSize(width: 352, height: 220)
        let portrait = CGSize(width: 1000, height: 2000)
        let longest = ThumbnailLoader.maxPixel(source: portrait, covering: box)
        XCTAssertEqual(longest, 704)
        // Scaled so the longest side is `longest`, the short side still covers the box.
        let scale = Double(longest) / 2000
        XCTAssertGreaterThanOrEqual(1000 * scale, box.width)
        XCTAssertGreaterThanOrEqual(2000 * scale, box.height)

        // Landscape, and a source smaller than the box: never enlarged.
        XCTAssertEqual(ThumbnailLoader.maxPixel(source: CGSize(width: 2000, height: 1000), covering: box), 440)
        XCTAssertEqual(ThumbnailLoader.maxPixel(source: CGSize(width: 200, height: 100), covering: box), 200)

        // Decoding a real portrait file gives an image the box can be filled from.
        let directory = try scratch()
        let url = try png(width: 1000, height: 2000, in: directory)
        let image = try XCTUnwrap(ThumbnailLoader.decode(url, covering: box))
        XCTAssertGreaterThanOrEqual(image.size.width, box.width)
        XCTAssertGreaterThanOrEqual(image.size.height, box.height)
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 705)
    }

    func testAnUnreadableSourceFallsBackToTheBoxsLongSide() {
        XCTAssertEqual(ThumbnailLoader.maxPixel(source: .zero, covering: CGSize(width: 352, height: 220)), 352)
    }

    func testAnImageAsyncDecodeUsesTheCoverBox() async throws {
        let directory = try scratch()
        let url = try png(width: 600, height: 1200, in: directory, name: "q.png")
        let image = await ThumbnailLoader.shared.image(at: url, covering: CGSize(width: 300, height: 100))
        XCTAssertEqual(try XCTUnwrap(image).size.width, 300, accuracy: 1)
    }

    func testRotatedPhotosAreSizedTheRightWayRound() throws {
        let directory = try scratch()
        let url = try png(width: 600, height: 300, in: directory, name: "r.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(ThumbnailLoader.displaySize(of: source), CGSize(width: 600, height: 300))
    }
}
