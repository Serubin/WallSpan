// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class SystemWallpapersTests: XCTestCase {
    private var root: URL!
    private var pictures: URL { root.appendingPathComponent("Desktop Pictures", isDirectory: true) }

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("SystemWallpapersTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - fake tree builders

    private func file(_ relative: String, under base: URL? = nil, contents: String = "x") throws {
        let url = (base ?? pictures).appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func madesktop(
        _ id: String, dynamic: Bool = false, solar: Bool = false, assetID: String? = nil,
        thumbnailPath: String? = nil
    ) throws {
        let plist: [String: Any] = [
            "mobileAssetID": assetID ?? id, "isDynamic": dynamic, "isSolar": solar,
            "thumbnailPath": thumbnailPath
                ?? pictures.appendingPathComponent(".thumbnails/\(id).heic").path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: pictures.appendingPathComponent("\(id).madesktop"))
    }

    // MARK: - download fixtures

    private var apple: URL { root.appendingPathComponent("apple", isDirectory: true) }
    private var wallspan: URL { root.appendingPathComponent("wallspan", isDirectory: true) }
    private var downloads: [SystemWallpapers.Download] {
        [.init(source: .wallspan, folder: wallspan), .init(source: .macos, folder: apple)]
    }

    private lazy var validHEIC: Data = {
        let ctx = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: SpanRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let url = root.appendingPathComponent("fixture-\(UUID().uuidString).heic")
        let metadata = DynamicWallpaper.metadata(for: [
            DynamicWallpaper.Tag(name: "solar", value: "YnBsaXN0MDDSAQIDBFFsUWQQABAB" as CFString)])
        try! WallpaperApplier.writeHEIC(frameCount: 2, metadata: metadata, to: url) { _ in ctx.makeImage()! }
        defer { try? FileManager.default.removeItem(at: url) }
        return try! Data(contentsOf: url)
    }()

    private func box(_ type: String, _ payload: [UInt8] = [0, 0, 0, 0]) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        return withUnsafeBytes(of: size.bigEndian, Array.init) + Array(type.utf8) + payload
    }

    private var ftyp: [UInt8] { box("ftyp", Array("heic".utf8) + [0, 0, 0, 0] + Array("mif1".utf8)) }

    @discardableResult
    private func put(_ data: Data, as id: String = "Big Sur", in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).heic")
        try data.write(to: url)
        return url
    }

    private func found(_ id: String = "Big Sur") -> (source: SystemWallpaper.Source, file: URL)? {
        SystemWallpapers.downloadedFile(assetID: id, in: downloads)
    }

    private func resolve(_ name: String) throws -> SystemWallpaper {
        try SystemWallpapers.resolve(name, desktopPictures: pictures, downloads: downloads)
    }

    // MARK: - downloaded wallpapers

    func testAppleDownloadIsFoundByMobileAssetID() throws {
        try madesktop("Big Sur Graphic", dynamic: true, assetID: "Big Sur")
        let target = try put(validHEIC, as: "Big Sur", in: apple)
        let w = try resolve("Big Sur Graphic")
        XCTAssertEqual(w.kind, .dynamic)
        XCTAssertEqual(w.source, .macos)
        XCTAssertEqual(w.path?.path, target.path)
        XCTAssertEqual(try SystemWallpapers.file(
            for: "Big Sur Graphic", desktopPictures: pictures, downloads: downloads).path, target.path)
    }

    func testWallspanDownloadIsFound() throws {
        try madesktop("Big Sur", dynamic: true)
        let target = try put(validHEIC, in: wallspan)
        let w = try resolve("Big Sur")
        XCTAssertEqual(w.source, .wallspan)
        XCTAssertEqual(w.path?.path, target.path)
    }

    func testWallspanDownloadWinsOverApple() throws {
        try madesktop("Big Sur", dynamic: true)
        let target = try put(validHEIC, in: wallspan)
        try put(validHEIC, in: apple)
        XCTAssertEqual(found()?.source, .wallspan)
        XCTAssertEqual(try resolve("Big Sur").path?.path, target.path)
    }

    func testInvalidWallspanCopyFallsBackToApple() throws {
        try madesktop("Big Sur", dynamic: true)
        try put(validHEIC.prefix(validHEIC.count / 2), in: wallspan)
        let target = try put(validHEIC, in: apple)
        XCTAssertEqual(found()?.source, .macos)
        XCTAssertEqual(try resolve("Big Sur").path?.path, target.path)
    }

    func testMissingFoldersMeanNotDownloaded() throws {
        try madesktop("Big Sur", dynamic: true)
        let w = try resolve("Big Sur")
        XCTAssertFalse(w.isLocal)
        XCTAssertNil(w.source)
        XCTAssertThrowsError(try SystemWallpapers.file(
            for: "Big Sur", desktopPictures: pictures, downloads: downloads)) {
            guard case WallpaperError.notDownloaded = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue("\($0)".contains("System Settings"))
            XCTAssertTrue("\($0)".contains("Wallspan menu bar app"))
        }
        try FileManager.default.createDirectory(at: wallspan, withIntermediateDirectories: true)
        XCTAssertNil(found())
    }

    func testTruncatedFileIsNotDownloaded() throws {
        try put(validHEIC.dropLast(7), in: apple)
        XCTAssertNil(found())
        try put(Data(), in: apple)
        XCTAssertNil(found())
    }

    func testNonHEICFileIsNotDownloaded() throws {
        let ctx = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: SpanRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let png = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try put(png as Data, in: apple)
        XCTAssertNil(found())
        try put(Data("plain text, long enough to look like a box header".utf8), in: apple)
        XCTAssertNil(found())
    }

    func testZeroSizeBoxIsNotDownloaded() throws {
        var bytes = ftyp + box("meta")
        bytes += [0, 0, 0, 0] + Array("mdat".utf8) + [1, 2, 3, 4]
        try put(Data(bytes), in: apple)
        XCTAssertNil(found())
        try put(Data(ftyp + box("meta") + box("mdat", [1, 2, 3, 4])), in: apple)
        XCTAssertNotNil(found(), "the same boxes with real sizes are complete")
    }

    func testFileEndingAfterMetaIsNotDownloaded() throws {
        try put(Data(ftyp + box("meta")), in: apple)
        XCTAssertNil(found())
        try put(Data(ftyp), in: apple)
        XCTAssertNil(found())
        try put(Data(ftyp + box("meta") + box("mdat", [])), in: apple)
        XCTAssertNil(found(), "an empty mdat holds no image")
    }

    func testHuge64BitBoxSizeIsNotDownloaded() throws {
        let huge = [0, 0, 0, 1] + Array("mdat".utf8) + [UInt8](repeating: 0xFF, count: 8)
        try put(Data(ftyp + box("meta") + huge + [1, 2, 3, 4]), in: apple)
        XCTAssertNil(found())
        let tiny = [0, 0, 0, 1] + Array("mdat".utf8) + [0, 0, 0, 0, 0, 0, 0, 4]
        try put(Data(ftyp + box("meta") + tiny), in: apple)
        XCTAssertNil(found())
    }

    func testUnreadableFileIsNotDownloaded() throws {
        try XCTSkipIf(getuid() == 0, "root reads a mode 000 file")
        let url = try put(validHEIC, in: apple)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        XCTAssertNil(found())
    }

    func testDirectoryOrFIFONamedLikeTheFileIsNotDownloaded() throws {
        try FileManager.default.createDirectory(
            at: apple.appendingPathComponent("Big Sur.heic"), withIntermediateDirectories: true)
        XCTAssertNil(found())
        try FileManager.default.removeItem(at: apple.appendingPathComponent("Big Sur.heic"))
        XCTAssertEqual(mkfifo(apple.appendingPathComponent("Big Sur.heic").path, 0o644), 0)
        XCTAssertNil(found())
    }

    func testSymlinkOutOfTheFolderIsRejected() throws {
        let outside = try put(validHEIC, as: "outside", in: root)
        try FileManager.default.createDirectory(at: apple, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: apple.appendingPathComponent("Big Sur.heic"), withDestinationURL: outside)
        XCTAssertNil(found())
    }

    func testSymlinkInsideTheFolderIsAccepted() throws {
        let real = try put(validHEIC, as: "real", in: apple)
        try FileManager.default.createSymbolicLink(
            at: apple.appendingPathComponent("Big Sur.heic"), withDestinationURL: real)
        XCTAssertEqual(found()?.file.lastPathComponent, "Big Sur.heic")

        // A folder that is itself a link is fine; its contents are judged against the real one.
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: apple)
        XCTAssertNotNil(SystemWallpapers.downloadedFile(assetID: "Big Sur", in: link))
    }

    func testUnsafeAssetIDIsNeverLookedUp() throws {
        try put(validHEIC, as: "x", in: root)
        try put(validHEIC, as: ".hidden", in: apple)
        try put(validHEIC, as: "", in: apple)
        try put(validHEIC, as: "b", in: apple.appendingPathComponent("a"))
        for id in ["../x", "a/b", ".hidden", "", "x\0y"] {
            XCTAssertNil(found(id), "\(id.debugDescription)")
            XCTAssertNil(SystemWallpapers.downloadPath(assetID: id, in: downloads))
        }
    }

    func testDownloadPathPointsIntoTheWallspanFolder() throws {
        try madesktop("Big Sur", dynamic: true)
        try file("Plain.heic")
        try file(".wallpapers/Sonoma/Sonoma Graphic Dark Landscape.mov")
        XCTAssertEqual(try resolve("Big Sur").downloadPath?.path, wallspan.appendingPathComponent("Big Sur.heic").path)
        XCTAssertNil(try resolve("Plain").downloadPath)
        XCTAssertNil(try resolve("Sonoma Graphic").downloadPath)
        XCTAssertEqual(
            SystemWallpapers.Download.defaults.first?.folder.path,
            StateStore.systemWallpaperDirectory.path)
    }

    func testThumbnailIsNeverUsedAsTheWallpaper() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        try file(".thumbnails/Big Sur Graphic.heic")
        XCTAssertNil(try resolve("Big Sur Graphic").path)
    }

    // MARK: - names and collisions

    func testSonomaStillBeatsTheSonomaGraphicVideo() throws {
        try file("Sonoma.heic")
        for n in ["Light Landscape", "Light Portrait", "Dark Landscape", "Dark Portrait"] {
            try file(".wallpapers/Sonoma/Sonoma Graphic \(n).mov")
        }
        XCTAssertEqual(try resolve("Sonoma").kind, .still)
        XCTAssertTrue(try resolve("Sonoma").isLocal)

        let videos = SystemWallpapers.catalogue(desktopPictures: pictures, downloads: downloads)
            .filter { $0.kind == .video }
        XCTAssertEqual(videos.map(\.name), ["Sonoma Graphic"])
        XCTAssertThrowsError(try SystemWallpapers.file(
            for: "Sonoma Graphic", desktopPictures: pictures, downloads: downloads)) {
            guard case WallpaperError.unsupported = $0 else { return XCTFail("\($0)") }
        }
    }

    func testThumbnailsInsideDotWallpapersAreSkipped() throws {
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon.heic")
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail.heic")
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail.png")
        let names = SystemWallpapers.catalogue(desktopPictures: pictures, downloads: downloads).map(\.name)
        XCTAssertEqual(names, ["Sonoma Horizon"])
    }

    func testNamesMatchCaseInsensitivelyButExactCaseWins() throws {
        try file("Big Sur.heic")
        XCTAssertEqual(try resolve("big sur").name, "Big Sur")

        // The volume may be case-insensitive, so the second name goes in another folder.
        try file(".wallpapers/Other/big sur.heic")
        XCTAssertEqual(try resolve("big sur").name, "big sur")
        XCTAssertEqual(try resolve("Big Sur").name, "Big Sur")
    }

    func testCaseOnlyCollisionWithNoExactMatchIsAmbiguous() throws {
        try file("Big Sur.heic")
        try file(".wallpapers/Other/BIG SUR.heic")
        XCTAssertThrowsError(try resolve("big sur")) {
            guard case WallpaperError.ambiguous(_, let c) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(c.count, 2)
        }
    }

    func testUnknownNameIsNotFound() throws {
        XCTAssertThrowsError(try resolve("Nope")) {
            guard case WallpaperError.notFound = $0 else { return XCTFail("\($0)") }
        }
    }

    func testVideoNameDropsAppearanceAndOrientation() {
        XCTAssertEqual(SystemWallpapers.videoName("Sonoma Graphic Dark Landscape"), "Sonoma Graphic")
        XCTAssertEqual(SystemWallpapers.videoName("Sonoma Graphic Light Portrait"), "Sonoma Graphic")
        XCTAssertEqual(SystemWallpapers.videoName("Plain"), "Plain")
    }

    // MARK: - descriptors

    private func descriptorFile(_ url: URL) throws -> URL {
        try SystemWallpapers.file(forDescriptor: url, desktopPictures: pictures, downloads: downloads)
    }

    func testDescriptorInPicturesDirResolvesToTheAsset() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try put(validHEIC, as: "Big Sur Graphic", in: apple)
        let url = pictures.appendingPathComponent("Big Sur Graphic.madesktop")
        XCTAssertEqual(try descriptorFile(url).path, target.path)
    }

    func testDescriptorCopiedElsewhereResolvesByStem() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try put(validHEIC, as: "Big Sur Graphic", in: apple)
        try file("Big Sur Graphic.madesktop", under: root, contents: "not a plist")
        XCTAssertEqual(
            try descriptorFile(root.appendingPathComponent("Big Sur Graphic.madesktop")).path,
            target.path)
    }

    func testDescriptorContentsAreNeverRead() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try put(validHEIC, as: "Big Sur Graphic", in: apple)
        let url = pictures.appendingPathComponent("Big Sur Graphic.madesktop")
        try Data("garbage \u{0}\u{1}".utf8).write(to: url)
        XCTAssertEqual(try descriptorFile(url).path, target.path)
    }

    func testNotDownloadedDescriptorPointsToSystemAndSystemSettings() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let url = pictures.appendingPathComponent("Big Sur Graphic.madesktop")
        XCTAssertThrowsError(try descriptorFile(url)) {
            guard let e = $0 as? DescriptorError, case .notDownloaded = e.underlying else {
                return XCTFail("\($0)")
            }
            let text = e.description
            XCTAssertTrue(text.contains("Big Sur Graphic"))
            XCTAssertTrue(text.contains("--system"))
            XCTAssertTrue(text.contains("System Settings"))
            XCTAssertTrue(text.contains("Wallspan menu bar app"))
        }
    }

    func testUnknownDescriptorStemIsNotFound() throws {
        let url = root.appendingPathComponent("Wallspan Missing.madesktop")
        XCTAssertThrowsError(try descriptorFile(url)) {
            guard let e = $0 as? DescriptorError, case .notFound = e.underlying else {
                return XCTFail("\($0)")
            }
            XCTAssertTrue(e.description.contains("Wallspan Missing"))
            XCTAssertTrue(e.description.contains("--system"))
        }
    }

    func testResolvedSiblingsReturnTheCanonicalCatalogueName() throws {
        try file("Sonoma.heic")
        let byName = try SystemWallpapers.wallpaperAndFile(
            for: "sonoma", desktopPictures: pictures, downloads: downloads)
        XCTAssertEqual(byName.wallpaper.name, "Sonoma")
        XCTAssertEqual(byName.file.lastPathComponent, "Sonoma.heic")
        let byDescriptor = try SystemWallpapers.wallpaperAndFile(
            forDescriptor: root.appendingPathComponent("sonoma.madesktop"),
            desktopPictures: pictures, downloads: downloads)
        XCTAssertEqual(byDescriptor.wallpaper.name, "Sonoma")
        XCTAssertEqual(byDescriptor.file, byName.file)
    }

    func testIsDescriptorMatchesTheExtensionCaseInsensitively() {
        XCTAssertTrue(SystemWallpapers.isDescriptor(URL(fileURLWithPath: "/x/A.MADESKTOP")))
        XCTAssertTrue(SystemWallpapers.isDescriptor(URL(fileURLWithPath: "/x/A.madesktop")))
        XCTAssertFalse(SystemWallpapers.isDescriptor(URL(fileURLWithPath: "/x/A.heic")))
        XCTAssertFalse(SystemWallpapers.isDescriptor(URL(fileURLWithPath: "/x/A.png")))
    }

    // MARK: - JSON report

    private func reportObject(_ w: SystemWallpaper) throws -> [String: Any] {
        let data = try JSONOutput.encoder().encode(Contract.SystemWallpaperReport(w))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testNotDownloadedReportEncodesNullsExplicitly() throws {
        let obj = try reportObject(SystemWallpaper(name: "Sequoia", kind: .dynamic, path: nil))
        for key in ["path", "source", "downloadPath"] {
            XCTAssertTrue(obj[key] is NSNull, "\(key) must be present as null: \(obj)")
        }
        XCTAssertEqual(obj["local"] as? Bool, false)
    }

    func testDownloadedReportCarriesItsPathSourceAndDownloadPath() throws {
        let url = URL(fileURLWithPath: "/tmp/a.heic")
        let target = URL(fileURLWithPath: "/tmp/ws/A.heic")
        let obj = try reportObject(SystemWallpaper(
            name: "A", kind: .still, path: url, source: .macos, downloadPath: target))
        XCTAssertEqual(obj["path"] as? String, "/tmp/a.heic")
        XCTAssertEqual(obj["source"] as? String, "macos")
        XCTAssertEqual(obj["downloadPath"] as? String, "/tmp/ws/A.heic")
    }

    func testAmbiguousDescriptorIsBadArgument() throws {
        try file("Big Sur.heic")
        try file(".wallpapers/Other/BIG SUR.heic")
        let url = root.appendingPathComponent("big sur.madesktop")
        XCTAssertThrowsError(try descriptorFile(url)) {
            guard let e = $0 as? DescriptorError, case .ambiguous(_, let c) = e.underlying else {
                return XCTFail("\($0)")
            }
            XCTAssertEqual(c.count, 2)
            XCTAssertTrue(e.description.contains("matches more than one"))
        }
    }

    func testVideoDescriptorIsUnsupported() throws {
        try file(".wallpapers/Sonoma/Sonoma Graphic Dark Landscape.mov")
        let url = root.appendingPathComponent("Sonoma Graphic.madesktop")
        XCTAssertThrowsError(try descriptorFile(url)) {
            guard let e = $0 as? DescriptorError, case .unsupported = e.underlying else {
                return XCTFail("\($0)")
            }
            XCTAssertTrue(e.description.contains("video"))
        }
    }

    // MARK: - previews and what a wallpaper follows

    private func catalogued(_ name: String) throws -> SystemWallpaper {
        try XCTUnwrap(SystemWallpapers.catalogue(desktopPictures: pictures, downloads: downloads)
            .first { $0.name == name })
    }

    func testSolarDescriptorFollowsTimeAndOtherDynamicFollowsAppearance() throws {
        try madesktop("Big Sur", dynamic: true, solar: true)
        try madesktop("Iridescence", dynamic: true)
        try madesktop("Plain")
        XCTAssertEqual(try catalogued("Big Sur").follows, .time)
        XCTAssertEqual(try catalogued("Iridescence").follows, .appearance)
        XCTAssertNil(try catalogued("Plain").follows)
        XCTAssertEqual(try catalogued("Big Sur").kind, .dynamic)
    }

    func testSolarAloneMakesADescriptorDynamic() throws {
        try madesktop("Solar Only", dynamic: false, solar: true)
        let w = try catalogued("Solar Only")
        XCTAssertEqual(w.kind, .dynamic)
        XCTAssertEqual(w.follows, .time)
    }

    func testDescriptorThumbnailPathIsUsed() throws {
        try madesktop("Big Sur", dynamic: true)
        try file(".thumbnails/Big Sur.heic")
        XCTAssertEqual(try catalogued("Big Sur").thumbnailPath?.lastPathComponent, "Big Sur.heic")
    }

    func testBundledHEICFindsItsThumbnailByName() throws {
        try file("Sonoma.heic")
        try file(".thumbnails/Sonoma.heic")
        let w = try catalogued("Sonoma")
        XCTAssertEqual(w.thumbnailPath, pictures.appendingPathComponent(".thumbnails/Sonoma.heic"))
    }

    func testDescriptorWithAMissingThumbnailFallsBackToTheNamedOne() throws {
        try madesktop("Chroma Blue", thumbnailPath: "/nowhere/Chroma Blue.heic")
        try file(".thumbnails/Chroma Blue.heic")
        XCTAssertNotNil(try catalogued("Chroma Blue").thumbnailPath)
    }

    func testDotWallpapersEntryFindsItsThumbnailPNGBesideIt() throws {
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon.heic")
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail.png")
        XCTAssertEqual(
            try catalogued("Sonoma Horizon").thumbnailPath?.lastPathComponent,
            "Sonoma Horizon Thumbnail.png")
    }

    func testMissingThumbnailIsNil() throws {
        try file("Sonoma.heic")
        XCTAssertNil(try catalogued("Sonoma").thumbnailPath)
    }

    func testThumbnailLinkLeadingOutsideDesktopPicturesIsRejected() throws {
        let secret = root.appendingPathComponent("outside.png")
        try Data("x".utf8).write(to: secret)
        let thumbs = pictures.appendingPathComponent(".thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: thumbs.appendingPathComponent("Sonoma.heic"), withDestinationURL: secret)
        try file("Sonoma.heic")
        XCTAssertNil(try catalogued("Sonoma").thumbnailPath)
    }

    func testDescriptorThumbnailPointingOutsideDesktopPicturesIsRejected() throws {
        let outside = root.appendingPathComponent("outside.png")
        try Data("x".utf8).write(to: outside)
        try madesktop("Big Sur", dynamic: true, thumbnailPath: outside.path)
        XCTAssertNil(try catalogued("Big Sur").thumbnailPath)
    }

    func testRelativeDescriptorThumbnailPathIsIgnored() throws {
        try madesktop("Big Sur", dynamic: true, thumbnailPath: "../outside.png")
        try file("../outside.png")
        XCTAssertNil(try catalogued("Big Sur").thumbnailPath)
    }

    func testSiblingFolderWithTheSamePrefixIsNotInsideDesktopPictures() throws {
        let sibling = root.appendingPathComponent("Desktop Pictures Evil", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let png = sibling.appendingPathComponent("t.png")
        try Data("x".utf8).write(to: png)
        try madesktop("Big Sur", dynamic: true, thumbnailPath: png.path)
        XCTAssertNil(try catalogued("Big Sur").thumbnailPath)
    }

    func testBundledDynamicHEICTakesFollowsFromItsTags() throws {
        try file("Sonoma.heic")
        let bytes = try validHEIC
        try bytes.write(to: pictures.appendingPathComponent("Sonoma.heic"))
        let w = try catalogued("Sonoma")
        XCTAssertEqual(w.kind, .dynamic)
        XCTAssertEqual(w.follows, .time)
    }

    func testReportCarriesThumbnailAndFollowsAndNullsAreExplicit() throws {
        let thumb = URL(fileURLWithPath: "/System/Library/Desktop Pictures/.thumbnails/A.heic")
        let obj = try reportObject(SystemWallpaper(
            name: "A", kind: .dynamic, path: nil, thumbnailPath: thumb, follows: .time))
        XCTAssertEqual(obj["thumbnailPath"] as? String, thumb.path)
        XCTAssertEqual(obj["follows"] as? String, "time")
        let bare = try reportObject(SystemWallpaper(name: "B", kind: .still, path: nil))
        XCTAssertTrue(bare["thumbnailPath"] is NSNull)
        XCTAssertTrue(bare["follows"] is NSNull)
    }
}
