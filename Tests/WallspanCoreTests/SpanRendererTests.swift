// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class SpanRendererTests: XCTestCase {
    private typealias Entry = (display: DisplayInfo, placement: Placement)

    /// A display whose pixel size is `sizeMM * pxPerMM`, at `originMM` in the physical plane.
    private func entry(_ uuid: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                       pxPerMM: CGFloat = 1) -> Entry {
        let frame = CGRect(x: 0, y: 0, width: w * pxPerMM, height: h * pxPerMM)
        return (DisplayInfo(id: 1, name: uuid, frame: frame, scale: 1),
                Placement(uuid: uuid, name: uuid, originMM: CGPoint(x: x, y: y),
                          sizeMM: CGSize(width: w, height: h)))
    }

    private func bitmap(_ w: Int, _ h: Int, draw: (CGContext) -> Void) -> CGImage {
        let ctx = SpanRenderer.context(pixelWidth: w, pixelHeight: h)!
        draw(ctx)
        return ctx.makeImage()!
    }

    /// Gradient plus a checker, so a one-pixel shift or a scale error changes bytes.
    private func patterned(_ w: Int, _ h: Int) -> CGImage {
        bitmap(w, h) { ctx in
            for y in 0..<h {
                for x in 0..<w {
                    let checker = ((x / 8) + (y / 8)) % 2 == 0
                    ctx.setFillColor(CGColor(
                        srgbRed: CGFloat(x) / CGFloat(w), green: CGFloat(y) / CGFloat(h),
                        blue: checker ? 0.9 : 0.1, alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
    }

    /// RGBA bytes of `image` redrawn into a fresh sRGB context of its own size.
    private func bytes(_ image: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(
            data: &px, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: SpanRenderer.colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return px
    }

    /// Three displays: a bezel gap, mixed density, and a vertical offset.
    private func mixedLayout() throws -> PhysicalLayout {
        try PhysicalLayout(entries: [
            entry("A", x: 0, y: 0, w: 40, h: 30, pxPerMM: 2),
            entry("B", x: 46, y: 8, w: 50, h: 30, pxPerMM: 1),
            entry("C", x: 100, y: 2, w: 30, h: 40, pxPerMM: 1.5),
        ])
    }

    func testRenderDisplayMatchesFullLayoutCrop() throws {
        let layout = try mixedLayout()
        let source = patterned(300, 130)
        let full = SpanRenderer.render(source: source, layout: layout)
        XCTAssertEqual(full.count, 3)
        for screen in full {
            let one = try XCTUnwrap(SpanRenderer.renderDisplay(
                source: source, layout: layout, uuid: screen.placement.uuid))
            XCTAssertEqual(one.image.width, screen.image.width)
            XCTAssertEqual(one.image.height, screen.image.height)
            XCTAssertEqual(bytes(one.image), bytes(screen.image), screen.placement.uuid)
        }
    }

    func testCappedRenderMatchesDownscaledFullRender() throws {
        let layout = try PhysicalLayout(entries: [entry("A", x: 0, y: 0, w: 80, h: 60)])
        let source = patterned(300, 200)
        let full = try XCTUnwrap(SpanRenderer.renderDisplay(source: source, layout: layout, uuid: "A"))
        let capped = try XCTUnwrap(SpanRenderer.renderDisplay(
            source: source, layout: layout, uuid: "A", pixelSize: CGSize(width: 40, height: 30)))
        XCTAssertEqual(capped.image.width, 40)
        XCTAssertEqual(capped.image.height, 30)

        let reference = bitmap(40, 30) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(full.image, in: CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let a = bytes(capped.image), b = bytes(reference)
        let mean = Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
        XCTAssertLessThan(mean, 8, "capped render drifts from the downscaled full render")
    }

    func testRenderDisplayMatchesSourceSubRect() throws {
        let layout = try PhysicalLayout(entries: [
            entry("A", x: 0, y: 0, w: 40, h: 30),
            entry("B", x: 45, y: 5, w: 50, h: 30),
            entry("C", x: 100, y: 0, w: 30, h: 40),
        ])
        let union = layout.unionMM
        XCTAssertEqual(union, CGRect(x: 0, y: 0, width: 130, height: 40))
        let source = patterned(130, 40)

        for e in layout.entries {
            let r = e.placement.rectMM
            // CGImage.cropping uses a top-left origin; the plane is y-up.
            let topLeft = CGRect(x: r.minX - union.minX, y: union.maxY - r.maxY,
                                 width: r.width, height: r.height)
            let sub = try XCTUnwrap(source.cropping(to: topLeft))
            let expected = bitmap(sub.width, sub.height) {
                $0.draw(sub, in: CGRect(x: 0, y: 0, width: sub.width, height: sub.height))
            }
            let got = try XCTUnwrap(SpanRenderer.renderDisplay(
                source: source, layout: layout, uuid: e.placement.uuid))
            XCTAssertEqual(bytes(got.image), bytes(expected), e.placement.uuid)
        }
    }

    func testCropDependsOnFullUnion() throws {
        let layout = try mixedLayout()
        let source = patterned(300, 130)
        let inFull = try XCTUnwrap(SpanRenderer.renderDisplay(
            source: source, layout: layout, uuid: "B"))
        let alone = try PhysicalLayout(entries: [layout.entries[1]])
        let inAlone = try XCTUnwrap(SpanRenderer.renderDisplay(
            source: source, layout: alone, uuid: "B"))
        XCTAssertNotEqual(bytes(inFull.image), bytes(inAlone.image))
    }

    func testRenderDisplayRejectsForeignUUID() throws {
        let layout = try mixedLayout()
        XCTAssertNil(SpanRenderer.renderDisplay(
            source: patterned(64, 32), layout: layout, uuid: "not-in-layout"))
    }

    func testRenderDisplayRejectsDuplicateUUID() throws {
        let layout = try PhysicalLayout(entries: [
            entry("dup", x: 0, y: 0, w: 40, h: 30),
            entry("dup", x: 45, y: 0, w: 50, h: 30),
        ])
        XCTAssertNil(SpanRenderer.renderDisplay(
            source: patterned(64, 32), layout: layout, uuid: "dup"))
    }

    func testSelfTestStillFindsZeroOffset() throws {
        let layout = try PhysicalLayout(entries: [
            entry("A", x: 0, y: 0, w: 40, h: 30, pxPerMM: 4),
            entry("B", x: 44, y: 3, w: 50, h: 30, pxPerMM: 4),
        ])
        let report = try XCTUnwrap(MappingVerifier.selfTest(layout: layout))
        XCTAssertEqual(report.best, 0)
    }
}
