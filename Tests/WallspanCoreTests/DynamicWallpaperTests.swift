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

    func testFollowsMapsTagsToTimeOrAppearance() {
        XCTAssertEqual(DynamicWallpaper.follows(tagNames: ["h24"]), .time)
        XCTAssertEqual(DynamicWallpaper.follows(tagNames: ["solar"]), .time)
        XCTAssertEqual(DynamicWallpaper.follows(tagNames: ["apr", "solar"]), .time)
        XCTAssertEqual(DynamicWallpaper.follows(tagNames: ["apr"]), .appearance)
        XCTAssertNil(DynamicWallpaper.follows(tagNames: []))
    }

    func testFollowsReadsTheFileMetadata() throws {
        XCTAssertEqual(DynamicWallpaper.follows(try makeHEIC("a.heic", frames: 2, tags: ["apr"])), .appearance)
        XCTAssertEqual(DynamicWallpaper.follows(try makeHEIC("t.heic", frames: 2, tags: ["h24"])), .time)
        XCTAssertNil(DynamicWallpaper.follows(try makeHEIC("p.heic", frames: 2)))
        XCTAssertNil(DynamicWallpaper.follows(try makeHEIC("one.heic", frames: 1, tags: ["apr"])))
        XCTAssertNil(DynamicWallpaper.follows(dir.appendingPathComponent("missing.heic")))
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

    func testDynamicRenderKeyDropsPreFixRenders() throws {
        let layout = try layout()
        let src = dir.appendingPathComponent("x.heic")
        let attrs = try? FileManager.default.attributesOfItem(atPath: src.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let base = "\(WallpaperApplier.renderer)|\(src.path)|\(mtime)|\(size)|\(layout.fingerprint)"
        XCTAssertNotEqual(WallpaperApplier.renderKey(source: src, layout: layout, kind: .heic),
                          sha256Hex(base + "|dynamic-heic-v2"))
        XCTAssertEqual(WallpaperApplier.renderKey(source: src, layout: layout, kind: .png), sha256Hex(base))
    }

    func testOutputKindFollowsDetection() throws {
        XCTAssertEqual(OutputKind.of(try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])), .heic)
        XCTAssertEqual(OutputKind.of(try makeHEIC("plain.heic", frames: 2)), .png)
        XCTAssertEqual(OutputKind.of(dir.appendingPathComponent("missing.jpg")), .png)
    }
}

// MARK: - memory bound

extension DynamicWallpaperTests {
    private func display(
        w: CGFloat, h: CGFloat, scale: CGFloat = 1, native: CGSize? = nil
    ) throws -> PhysicalLayout {
        let frame = CGRect(x: 0, y: 0, width: w / scale, height: h / scale)
        return try PhysicalLayout(entries: [(
            DisplayInfo(id: 1, name: "P", frame: frame, scale: scale, nativePixelSize: native),
            Placement(uuid: "u", name: "P", originMM: .zero, sizeMM: CGSize(width: w, height: h)))])
    }

    private func info(_ frames: Int, side: CGFloat = 6016) -> DynamicWallpaper.Info {
        DynamicWallpaper.Info(
            frameCount: frames, tags: [],
            frameSizes: Array(repeating: CGSize(width: side, height: side), count: frames))
    }

    private var sixK: CGSize { CGSize(width: 6016, height: 3384) }

    private func estimate(
        _ info: DynamicWallpaper.Info, _ layout: PhysicalLayout, bytes: Int = 300 << 20
    ) -> Int {
        DynamicWallpaper.estimatedPeak(
            info: info, layout: layout, decodeTarget: sixK, sourceBytes: bytes)
    }

    func testSixKPanelAllowsSixteenFrames() throws {
        let layout = try display(w: 6016, h: 3384, native: sixK)
        XCTAssertLessThanOrEqual(estimate(info(16), layout), DynamicWallpaper.memoryLimit)
        let scaled = try display(w: 7680, h: 4320, scale: 2, native: sixK)
        XCTAssertLessThanOrEqual(estimate(info(16), scaled), DynamicWallpaper.memoryLimit)
    }

    func testLargeSourceFileIsRefused() throws {
        let layout = try display(w: 6016, h: 3384, native: sixK)
        XCTAssertGreaterThan(estimate(info(16), layout, bytes: 2 << 30), DynamicWallpaper.memoryLimit)
    }

    func testEightKThirtyTwoFramesIsRefused() throws {
        let eightK = CGSize(width: 7680, height: 4320)
        let layout = try display(w: 7680, h: 4320, native: eightK)
        XCTAssertGreaterThan(
            DynamicWallpaper.estimatedPeak(
                info: info(32, side: 7680), layout: layout, decodeTarget: eightK, sourceBytes: 0),
            DynamicWallpaper.memoryLimit)
    }

    func testSymlinkedSourceIsChargedItsTargetSize() throws {
        let url = try makeHEIC("real.heic", frames: 4, tags: ["h24"])
        let link = dir.appendingPathComponent("link.heic")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let info = try XCTUnwrap(DynamicWallpaper.detect(url))
        let layout = try display(w: 6016, h: 3384, native: sixK)
        let direct = try DynamicWallpaper.checkMemory(source: url, info: info, layout: layout, decodeTarget: sixK)
        let viaLink = try DynamicWallpaper.checkMemory(source: link, info: info, layout: layout, decodeTarget: sixK)
        XCTAssertEqual(viaLink, direct)
        XCTAssertEqual(try DynamicWallpaper.sourceStat(link).size, try DynamicWallpaper.sourceStat(url).size)
    }

    func testUnreadableSourceFailsClosed() throws {
        let info = info(4)
        let layout = try display(w: 6016, h: 3384, native: sixK)
        XCTAssertThrowsError(try DynamicWallpaper.checkMemory(
            source: dir.appendingPathComponent("missing.heic"), info: info, layout: layout, decodeTarget: sixK))
    }

    func testRefusedSourceIsUnsupported() throws {
        let url = try makeHEIC("many.heic", frames: 32, tags: ["h24"])
        let source = try XCTUnwrap(DynamicWallpaper.detect(url))
        let eightK = CGSize(width: 7680, height: 4320)
        let layout = try display(w: 7680, h: 4320, native: eightK)
        XCTAssertThrowsError(try DynamicWallpaper.checkMemory(
            source: url, info: source, layout: layout, decodeTarget: eightK)
        ) {
            guard case WallpaperError.unsupported = $0 else { return XCTFail("\($0)") }
        }
    }

    func testScaledBackingStoreIsCappedAtNativePixels() throws {
        let scaled = try display(w: 7680, h: 4320, scale: 2, native: sixK)
        XCTAssertEqual(scaled.entries[0].display.renderPixelSize, sixK)
        let native = try display(w: 3456, h: 2234, native: CGSize(width: 3456, height: 2234))
        XCTAssertEqual(native.entries[0].display.renderPixelSize, CGSize(width: 3456, height: 2234))
        let unknown = try display(w: 7680, h: 4320, scale: 2)
        XCTAssertEqual(unknown.entries[0].display.renderPixelSize, CGSize(width: 7680, height: 4320))
        let small = try display(w: 100, h: 50, native: sixK)
        XCTAssertEqual(small.entries[0].display.renderPixelSize, CGSize(width: 100, height: 50))
    }

    private func oriented(
        native: CGSize, mode: CGSize?, backing: CGSize
    ) -> CGSize {
        DisplayInfo.orientedNative(native, currentModePixels: mode, backingPixels: backing)
    }

    private func rendered(frame: CGSize, scale: CGFloat, native: CGSize) throws -> CGSize {
        try display(w: frame.width * scale, h: frame.height * scale, scale: scale, native: native)
            .entries[0].display.renderPixelSize
    }

    func testNativeOrientationFollowsCurrentMode() throws {
        let portrait = CGSize(width: 1440, height: 2560), landscape = CGSize(width: 2560, height: 1440)
        // Modes already rotated: the reported Dell, rotation 270.
        let rotated = oriented(native: portrait, mode: portrait, backing: portrait)
        XCTAssertEqual(rotated, portrait)
        XCTAssertEqual(try rendered(frame: portrait, scale: 1, native: rotated), portrait)
        // Modes reported unrotated.
        let unrotated = oriented(native: landscape, mode: landscape, backing: portrait)
        XCTAssertEqual(unrotated, portrait)
        XCTAssertEqual(try rendered(frame: portrait, scale: 1, native: unrotated), portrait)
        // Rotated HiDPI: backing 2880x5120, unrotated mode list.
        let hiDPI = oriented(native: landscape, mode: CGSize(width: 5120, height: 2880),
                             backing: CGSize(width: 2880, height: 5120))
        XCTAssertEqual(hiDPI, portrait)
        XCTAssertEqual(try rendered(frame: portrait, scale: 2, native: hiDPI), portrait)
        // Everything else keeps native as reported.
        let wide = CGSize(width: 3440, height: 1440)
        XCTAssertEqual(oriented(native: wide, mode: wide, backing: wide), wide)
        let square = CGSize(width: 1000, height: 1000)
        XCTAssertEqual(oriented(native: landscape, mode: square, backing: square), landscape)
        XCTAssertEqual(oriented(native: landscape, mode: nil, backing: portrait), landscape)
        XCTAssertEqual(oriented(native: landscape, mode: CGSize(width: 1000, height: 700), backing: portrait),
                       landscape)
        XCTAssertEqual(oriented(native: landscape, mode: .zero, backing: .zero), landscape)
        XCTAssertEqual(oriented(native: landscape, mode: CGSize(width: CGFloat.nan, height: 1), backing: portrait),
                       landscape)
    }

    func testLetterboxedNearSquarePanelKeepsNativeCap() throws {
        let native = CGSize(width: 2560, height: 2880)
        let upright = oriented(native: native, mode: CGSize(width: 5120, height: 2880),
                               backing: CGSize(width: 5120, height: 2880))
        XCTAssertEqual(upright, native)
        XCTAssertEqual(try rendered(frame: CGSize(width: 2560, height: 1440), scale: 2, native: upright),
                       CGSize(width: 2560, height: 1440))
        let turned = oriented(native: native, mode: CGSize(width: 5120, height: 2880),
                              backing: CGSize(width: 2880, height: 5120))
        XCTAssertEqual(turned, CGSize(width: 2880, height: 2560))
        XCTAssertEqual(try rendered(frame: CGSize(width: 1440, height: 2560), scale: 2, native: turned),
                       CGSize(width: 1440, height: 2560))
    }

    func testNativeModeWinsOverLargerModes() {
        let modes: [DisplayInfo.Mode] = [
            (1728, 1117, 3456, 2234, DisplayInfo.nativeModeFlag),
            (2056, 1329, 4112, 2658, 0),
        ]
        XCTAssertEqual(DisplayInfo.nativePixelSize(modes: modes), CGSize(width: 3456, height: 2234))
    }

    func testNativeFallbackIgnoresHiDPIModes() {
        let hiDPI: DisplayInfo.Mode = (2056, 1329, 4112, 2658, 0)
        let oneX: DisplayInfo.Mode = (3456, 2234, 3456, 2234, 0)
        XCTAssertEqual(DisplayInfo.nativePixelSize(modes: [hiDPI, oneX]), CGSize(width: 3456, height: 2234))
        XCTAssertNil(DisplayInfo.nativePixelSize(modes: [hiDPI]))
        XCTAssertNil(DisplayInfo.nativePixelSize(modes: []))
    }

    func testRenderWritesNativeSizedFrames() throws {
        let source = try makeHEIC("dyn.heic", frames: 3, tags: ["apr"])
        let info = try XCTUnwrap(DynamicWallpaper.detect(source))
        let backing = CGRect(x: 0, y: 0, width: 45, height: 15)
        let layout = try PhysicalLayout(entries: [(
            DisplayInfo(id: 1, name: "P", frame: backing, scale: 2,
                        nativePixelSize: CGSize(width: 60, height: 20)),
            Placement(uuid: "u", name: "P", originMM: .zero, sizeMM: CGSize(width: 90, height: 30)))])
        let out = dir.appendingPathComponent("native.heic")
        try DynamicWallpaper.render(
            source: source, info: info, layout: layout, entry: layout.entries[0],
            covering: CGSize(width: 90, height: 30), to: out)
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(src), 3)
        for i in 0..<3 {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, i, nil))
            XCTAssertEqual(frame.width, 60)
            XCTAssertEqual(frame.height, 20)
        }
    }

    func testCompressedHEICKeepsMetadataAndOrder() throws {
        let url = dir.appendingPathComponent("compressed.heic")
        let metadata = DynamicWallpaper.metadata(for: [
            DynamicWallpaper.Tag(name: "h24", value: "YnBsaXN0MDDSAQIDBFFsUWQQABAB" as CFString)])
        try WallpaperApplier.writeHEICCompressed(frameCount: 5, metadata: metadata, to: url) { i in
            i % 2 == 0 ? solid(1, 0, 0) : solid(0, 0, 1)
        }
        let info = try XCTUnwrap(DynamicWallpaper.detect(url))
        XCTAssertEqual(info.frameCount, 5)
        XCTAssertEqual(info.tagNames, ["h24"])
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        for i in 0..<5 {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, i, nil))
            let (r, b) = meanRedBlue(frame)
            if i % 2 == 0 { XCTAssertGreaterThan(r, b, "frame \(i) red") } else { XCTAssertGreaterThan(b, r, "frame \(i) blue") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["compressed.heic"])
    }

    func testEstimateScalesWithFrames() throws {
        let layout = try display(w: 6016, h: 3384, native: sixK)
        let crop = 6016.0 * 3384.0 * 4
        let delta = Double(estimate(info(32), layout) - estimate(info(16), layout))
        XCTAssertEqual(delta, DynamicWallpaper.cPerFrame * crop * 16, accuracy: 2)
    }

    func testEstimateCountsSourceBytes() throws {
        let layout = try display(w: 6016, h: 3384, native: sixK)
        XCTAssertEqual(
            estimate(info(16), layout, bytes: 700 << 20) - estimate(info(16), layout, bytes: 300 << 20),
            400 << 20)
    }

    func testDownsamplingDecodeIsWeighted() throws {
        let layout = try display(w: 6016, h: 3384, native: sixK)
        let atNative = estimate(info(4), layout)
        let downsampled = estimate(info(4, side: 12032), layout)
        // 12032x12032 decodes at 6016 on its long side: 6016x6016x4, weighted by the factor.
        let decoded = 6016.0 * 6016.0 * 4
        XCTAssertEqual(Double(downsampled - atNative),
                       decoded * (DynamicWallpaper.downsampleFactor - 1), accuracy: 16)
    }

    func testEstimateOverflowIsRefused() throws {
        let huge = try display(w: 1e200, h: 1e200)
        XCTAssertEqual(estimate(info(16), huge), Int.max)
        let nan = try display(w: .nan, h: 5)
        XCTAssertEqual(estimate(info(16), nan), Int.max)
        let big = DynamicWallpaper.Info(
            frameCount: 2, tags: [],
            frameSizes: Array(repeating: CGSize(width: Int.max, height: Int.max), count: 2))
        let layout = try display(w: 6016, h: 3384, native: sixK)
        // A header claiming Int.max x Int.max is decoded downsampled to the target, so it
        // must neither trap nor be charged for the pixels it claims.
        XCTAssertLessThan(estimate(big, layout), Int.max)
        XCTAssertEqual(DynamicWallpaper.estimatedPeak(
            info: info(16), layout: layout, decodeTarget: sixK, sourceBytes: Int.max), Int.max)
        XCTAssertEqual(estimate(DynamicWallpaper.Info(frameCount: 3, tags: []), layout), Int.max)
    }

    func testHeaderBoundsDecodeSize() {
        let native = CGSize(width: 100, height: 50)
        for target in [CGSize(width: 1e9, height: 1e9), CGSize(width: CGFloat.infinity, height: 1),
                       CGSize(width: CGFloat.nan, height: CGFloat.nan)] {
            let plan = ImageLoader.decodePlan(native: native, covering: target)
            XCTAssertEqual(plan.maxPixel, 100)
            XCTAssertFalse(plan.downsamples)
        }
        let plan = ImageLoader.decodePlan(native: native, covering: CGSize(width: 10, height: 5))
        XCTAssertEqual(plan.maxPixel, 10)
        XCTAssertTrue(plan.downsamples)
        XCTAssertGreaterThanOrEqual(
            ImageLoader.decodePlan(native: native, covering: .zero).maxPixel, 1)
    }

    func testDecodePlanMatchesLoad() throws {
        let url = dir.appendingPathComponent("wide.png")
        let ctx = try XCTUnwrap(SpanRenderer.context(pixelWidth: 400, pixelHeight: 200))
        try WallpaperApplier.writePNG(try XCTUnwrap(ctx.makeImage()), to: url)
        let target = CGSize(width: 100, height: 100)
        let loaded = try ImageLoader.load(url, covering: target)
        let plan = ImageLoader.decodePlan(native: loaded.nativeSize, covering: target)
        XCTAssertEqual(plan.maxPixel, max(loaded.image.width, loaded.image.height))
        XCTAssertEqual(plan.bytes, Double(loaded.image.width * loaded.image.height * 4), accuracy: 1)
    }

    /// The input is larger than any pipe buffer, so the write is still going when the child exits.
    func testChildExitingWithoutReadingIsRenderFailed() throws {
        XCTAssertThrowsError(try DynamicWallpaper.runChild(
            URL(fileURLWithPath: "/usr/bin/true"), input: Data(count: 4 << 20),
            dest: dir.appendingPathComponent("never.heic"), timeout: 30)
        ) {
            guard case WallpaperError.renderFailed = $0 else { return XCTFail("\($0)") }
        }
    }

    /// A stand-in render child. `body` is the shell it runs after leaving a temp file beside `dest`.
    private func stubChild(dest: URL, body: String) throws -> URL {
        let exe = dir.appendingPathComponent("stub-\(UUID().uuidString).sh")
        let partial = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).partial")
        try "#!/bin/sh\n: > '\(partial.path)'\n\(body)\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        return exe
    }

    private func runCancellable(
        _ exe: URL, dest: URL, cancellation: RenderCancellation
    ) -> (done: XCTestExpectation, outcome: () -> Error?) {
        let done = expectation(description: "runChild returned")
        var thrown: Error?
        DispatchQueue.global().async {
            do { _ = try DynamicWallpaper.runChild(
                exe, input: Data(count: 16), dest: dest, timeout: 300, cancellation: cancellation) }
            catch { thrown = error }
            done.fulfill()
        }
        return (done, { thrown })
    }

    func testCancelStopsChildAndLeavesNoFile() throws {
        let dest = dir.appendingPathComponent("screen_x.heic")
        let exe = try stubChild(dest: dest, body: "exec sleep 60")
        let cancellation = RenderCancellation()
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: cancellation)
        Thread.sleep(forTimeInterval: 0.5)

        let start = Date()
        cancellation.cancel()
        wait(for: [done], timeout: 7)
        XCTAssertLessThan(Date().timeIntervalSince(start), 7)
        guard case WallpaperError.cancelled? = outcome() else { return XCTFail("\(String(describing: outcome()))") }
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("screen_x") }
        XCTAssertEqual(left, [])
    }

    func testCancelDoesNotBlockCaller() throws {
        let dest = dir.appendingPathComponent("screen_y.heic")
        let exe = try stubChild(dest: dest, body: "trap '' TERM\nwhile :; do sleep 1; done")
        let cancellation = RenderCancellation()
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: cancellation)
        Thread.sleep(forTimeInterval: 0.5)

        let start = Date()
        cancellation.cancel()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        // The child ignores SIGTERM, so it is gone only once the grace after the cancel ends.
        wait(for: [done], timeout: 8)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
        guard case WallpaperError.cancelled? = outcome() else { return XCTFail("\(String(describing: outcome()))") }
    }

    func testCancelledBeforeStartNeverLaunches() throws {
        let cancellation = RenderCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try DynamicWallpaper.runChild(
            URL(fileURLWithPath: "/usr/bin/true"), input: Data(), dest: dir.appendingPathComponent("a.heic"),
            timeout: 30, cancellation: cancellation)
        ) {
            guard case WallpaperError.cancelled = $0 else { return XCTFail("\($0)") }
        }
    }

    func testCachedResultsProbeNeverRenders() throws {
        let source = try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])
        let layout = try layout()
        let renders = dir.appendingPathComponent("rendered", isDirectory: true)
        func probe() -> [ApplyResult]? {
            WallpaperApplier.cachedResults(source: source, layout: layout, kind: .heic, renderDirectory: renders)
        }

        XCTAssertNil(probe())
        XCTAssertFalse(FileManager.default.fileExists(atPath: renders.path), "a miss must create nothing")

        let set = renders.appendingPathComponent(
            WallpaperApplier.renderKey(source: source, layout: layout, kind: .heic), isDirectory: true)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try Data().write(to: set.appendingPathComponent("screen_uuid-1.heic"))
        XCTAssertNil(probe(), "one display's file is not a set")

        try Data().write(to: set.appendingPathComponent("screen_uuid-2.heic"))
        let hit = try XCTUnwrap(probe())
        XCTAssertEqual(hit.map(\.display.id).sorted(), [1, 2])
        XCTAssertTrue(hit.allSatisfy(\.cached))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: set.path).count, 2)
    }

    func testJobRoundTripsAndRefusesForeignDestination() throws {
        let source = try makeHEIC("dyn.heic", frames: 2, tags: ["apr"])
        let info = try XCTUnwrap(DynamicWallpaper.detect(source))
        let layout = try layout()
        let renders = dir.appendingPathComponent("rendered", isDirectory: true)
        let set = renders.appendingPathComponent("set", isDirectory: true)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        let target = CGSize(width: 90, height: 30)

        func job(_ dest: URL) throws -> DynamicRenderJob {
            let made = try DynamicRenderJob(
                source: source, info: info, layout: layout, displayUUID: "uuid-1",
                decodeTarget: target, destination: dest)
            return try JSONDecoder().decode(DynamicRenderJob.self, from: JSONEncoder().encode(made))
        }

        let good = set.appendingPathComponent("screen_uuid-1.heic")
        XCTAssertNoThrow(try job(good).validateDestination(renderDirectory: renders))
        XCTAssertGreaterThan(try job(good).run(renderDirectory: renders), 0)
        let written = try XCTUnwrap(DynamicWallpaper.detect(good))
        XCTAssertEqual(written.frameCount, 2)

        for bad in [
            dir.appendingPathComponent("elsewhere.heic"),
            renders.appendingPathComponent("../elsewhere.heic"),
            set.appendingPathComponent("screen.png"),
        ] {
            XCTAssertThrowsError(try job(bad).validateDestination(renderDirectory: renders), "\(bad.path)")
            XCTAssertThrowsError(try job(bad).run(renderDirectory: renders), "\(bad.path)")
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("elsewhere.heic").path))

        // A changed source is refused rather than rendered.
        let changed = try job(good)
        try Data(count: 8).write(to: source)
        XCTAssertThrowsError(try changed.run(renderDirectory: renders))
    }
}
