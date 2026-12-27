// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
import ImageIO
@testable import WallspanCore

final class DynamicWallpaperTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DynamicWallpaperTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - helpers

    private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, size: Int = 64) -> CGImage {
        let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: SpanRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage()!
    }

    /// Frame i is red for even i and blue for odd, so frame order is observable.
    @discardableResult
    private func makeHEIC(_ name: String, frames: Int, tags: [String] = []) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let metadata = tags.isEmpty ? nil : DynamicWallpaper.metadata(for: tags.map {
            DynamicWallpaper.Tag(name: $0, value: "YnBsaXN0MDDSAQIDBFFsUWQQABAB" as CFString)
        })
        try WallpaperApplier.writeHEIC(frameCount: frames, metadata: metadata, to: url) { i in
            i % 2 == 0 ? solid(1, 0, 0) : solid(0, 0, 1)
        }
        return url
    }

    private func layout() throws -> PhysicalLayout {
        func entry(_ id: CGDirectDisplayID, _ x: CGFloat, w: CGFloat)
            -> (display: DisplayInfo, placement: Placement)
        {
            (DisplayInfo(id: id, name: "D\(id)", frame: CGRect(x: x, y: 0, width: w, height: 30), scale: 1),
             Placement(uuid: "uuid-\(id)", name: "D\(id)",
                       originMM: CGPoint(x: x, y: 0), sizeMM: CGSize(width: w, height: 30)))
        }
        return try PhysicalLayout(entries: [entry(1, 0, w: 40), entry(2, 40, w: 50)])
    }

    private func meanRedBlue(_ image: CGImage) -> (r: Int, b: Int) {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: SpanRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(px[0]), Int(px[2]))
    }

    // MARK: - detect

    func testDetectsTaggedMultiFrameHEIC() throws {
        let url = try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])
        let info = try XCTUnwrap(DynamicWallpaper.detect(url))
        XCTAssertEqual(info.frameCount, 2)
        XCTAssertEqual(info.tagNames, ["apr"])
    }

    func testDetectKeepsEveryKnownTag() throws {
        let url = try makeHEIC("dyn.heic", frames: 2, tags: ["solar", "h24"])
        XCTAssertEqual(try DynamicWallpaper.detect(url)?.tagNames, ["h24", "solar"])
    }

    func testRejectsMultiFrameWithoutTags() throws {
        XCTAssertNil(try DynamicWallpaper.detect(makeHEIC("plain.heic", frames: 2)))
    }

    func testRejectsSingleFrameEvenWhenTagged() throws {
        XCTAssertNil(try DynamicWallpaper.detect(makeHEIC("one.heic", frames: 1, tags: ["apr"])))
    }

    func testRejectsMissingAndNonImageFiles() throws {
        XCTAssertNil(try DynamicWallpaper.detect(dir.appendingPathComponent("nope.heic")))
        let junk = dir.appendingPathComponent("junk.heic")
        try Data("not an image".utf8).write(to: junk)
        XCTAssertNil(try DynamicWallpaper.detect(junk))
    }

    func testRejectsSourceOverTheFrameCeiling() throws {
        let url = try makeHEIC("huge.heic", frames: DynamicWallpaper.maxFrames + 1, tags: ["h24"])
        XCTAssertThrowsError(try DynamicWallpaper.detect(url)) {
            guard case WallpaperError.unsupported = $0 else { return XCTFail("\($0)") }
        }
        let atLimit = try makeHEIC("limit.heic", frames: DynamicWallpaper.maxFrames, tags: ["h24"])
        XCTAssertEqual(try DynamicWallpaper.detect(atLimit)?.frameCount, DynamicWallpaper.maxFrames)
    }

    // MARK: - render

    func testRenderKeepsFramesTagsAndFitsEachDisplay() throws {
        let source = try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])
        let info = try XCTUnwrap(DynamicWallpaper.detect(source))
        let layout = try layout()

        for entry in layout.entries {
            let out = dir.appendingPathComponent("out-\(entry.display.id).heic")
            try DynamicWallpaper.render(
                source: source, info: info, layout: layout, entry: entry,
                covering: CGSize(width: 90, height: 30), to: out)

            let written = try XCTUnwrap(DynamicWallpaper.detect(out))
            XCTAssertEqual(written.frameCount, 2)
            XCTAssertEqual(written.tagNames, ["apr"])

            let src = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
            let first = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            let second = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 1, nil))
            for frame in [first, second] {
                XCTAssertEqual(frame.width, entry.display.pixelWidth)
                XCTAssertEqual(frame.height, entry.display.pixelHeight)
            }
            XCTAssertGreaterThan(meanRedBlue(first).r, meanRedBlue(first).b, "frame 0 stays red")
            XCTAssertGreaterThan(meanRedBlue(second).b, meanRedBlue(second).r, "frame 1 stays blue")
        }
    }

    func testWriteHEICLeavesNoTempFileBehind() throws {
        try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["dyn.heic"])
    }

    func testWriteHEICFailureLeavesNoFile() throws {
        struct Boom: Error {}
        let url = dir.appendingPathComponent("never.heic")
        XCTAssertThrowsError(
            try WallpaperApplier.writeHEIC(frameCount: 2, metadata: nil, to: url) { _ in throw Boom() })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    // MARK: - cache identity

    func testOnlyDynamicRenderKeysAreSalted() throws {
        let layout = try layout()
        let src = dir.appendingPathComponent("x.heic")
        XCTAssertNotEqual(WallpaperApplier.renderKey(source: src, layout: layout, kind: .png),
                          WallpaperApplier.renderKey(source: src, layout: layout, kind: .heic))
        XCTAssertEqual(WallpaperApplier.renderKey(source: src, layout: layout),
                       WallpaperApplier.renderKey(source: src, layout: layout, kind: .png))
        XCTAssertEqual(WallpaperApplier.screenFile(in: dir, uuid: "u").lastPathComponent, "screen_u.png")
        XCTAssertEqual(WallpaperApplier.screenFile(in: dir, uuid: "u", kind: .heic).lastPathComponent,
                       "screen_u.heic")
    }

    func testOutputKindFollowsDetection() throws {
        XCTAssertEqual(OutputKind.of(try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])), .heic)
        XCTAssertEqual(OutputKind.of(try makeHEIC("plain.heic", frames: 2)), .png)
        XCTAssertEqual(OutputKind.of(dir.appendingPathComponent("missing.jpg")), .png)
    }
}
