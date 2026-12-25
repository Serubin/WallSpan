// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class SystemWallpapersTests: XCTestCase {
    private var root: URL!
    private var pictures: URL { root.appendingPathComponent("Desktop Pictures", isDirectory: true) }
    private var assets: URL { root.appendingPathComponent("Assets", isDirectory: true) }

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

    private func madesktop(_ id: String, dynamic: Bool = false) throws {
        let plist: [String: Any] = [
            "mobileAssetID": id, "isDynamic": dynamic, "isSolar": false,
            "thumbnailPath": pictures.appendingPathComponent(".thumbnails/\(id).heic").path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: pictures.appendingPathComponent("\(id).madesktop"))
    }

    /// A downloaded asset in the MobileAsset layout; returns the file it points at.
    @discardableResult
    private func asset(
        _ dirName: String, specifier: String, fileName: String, version: String? = "1.0.0.1",
        write: Bool = true
    ) throws -> URL {
        let dir = assets.appendingPathComponent("\(dirName).asset", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("AssetData"), withIntermediateDirectories: true)
        var props: [String: Any] = ["AssetSpecifier": specifier, "FileName": fileName]
        if let version { props["AssetVersionInfo"] = ["AssetVersionTuple": version] }
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["MobileAssetProperties": props], format: .xml, options: 0)
        try data.write(to: dir.appendingPathComponent("Info.plist"))
        let target = dir.appendingPathComponent("AssetData/\(fileName)")
        if write, !fileName.contains("/") { try Data("x".utf8).write(to: target) }
        return target
    }

    private func resolve(_ name: String) throws -> SystemWallpaper {
        try SystemWallpapers.resolve(name, desktopPictures: pictures, assetRoot: assets)
    }

    // MARK: - downloaded assets

    func testDownloadedAssetResolvesBySpecifierAndFileName() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try asset("abc", specifier: "Big Sur Graphic", fileName: "BigSurGraphic.heic")
        try asset("other", specifier: "Something Else", fileName: "Else.heic")

        let w = try resolve("Big Sur Graphic")
        XCTAssertEqual(w.kind, .dynamic)
        XCTAssertEqual(w.path?.path, target.path)
        XCTAssertEqual(try SystemWallpapers.file(
            for: "Big Sur Graphic", desktopPictures: pictures, assetRoot: assets).path, target.path)
    }

    func testNewestAssetVersionWinsNumerically() throws {
        try madesktop("Big Sur")
        try asset("a", specifier: "Big Sur", fileName: "v9.heic", version: "1.0.0.9")
        let newest = try asset("b", specifier: "Big Sur", fileName: "v10.heic", version: "1.0.0.10")
        XCTAssertEqual(try resolve("Big Sur").path?.path, newest.path)
    }

    func testVersionTieGoesToTheLexicallyFirstPath() throws {
        try madesktop("Big Sur")
        let first = try asset("a", specifier: "Big Sur", fileName: "a.heic", version: "1.0")
        try asset("b", specifier: "Big Sur", fileName: "b.heic", version: "1.0")
        XCTAssertEqual(try resolve("Big Sur").path?.path, first.path)
    }

    func testFallbackFindsAssetNamedByIDWhenInfoPlistDoesNotMatch() throws {
        try madesktop("Big Sur")
        let target = try asset("a", specifier: "unrelated", fileName: "Big Sur.heic")
        XCTAssertEqual(try resolve("Big Sur").path?.path, target.path)
    }

    // MARK: - not downloaded

    func testMissingAssetRootMeansNotDownloaded() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let w = try resolve("Big Sur Graphic")
        XCTAssertFalse(w.isLocal)
        XCTAssertThrowsError(try SystemWallpapers.file(
            for: "Big Sur Graphic", desktopPictures: pictures, assetRoot: assets)) {
            guard case WallpaperError.notDownloaded = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue("\($0)".contains("System Settings"))
        }
    }

    func testThumbnailIsNeverUsedAsTheWallpaper() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        try file(".thumbnails/Big Sur Graphic.heic")
        XCTAssertNil(try resolve("Big Sur Graphic").path)
    }

    func testAssetWhoseFileIsMissingMeansNotDownloaded() throws {
        try madesktop("Big Sur")
        try asset("a", specifier: "Big Sur", fileName: "Gone.heic", write: false)
        XCTAssertNil(try resolve("Big Sur").path)
    }

    func testFileNameCannotEscapeAssetData() throws {
        try madesktop("Big Sur")
        try file("secret.heic", under: root)
        try asset("a", specifier: "Big Sur", fileName: "../../secret.heic", write: false)
        try asset("b", specifier: "Big Sur", fileName: "/etc/hosts", write: false)
        XCTAssertNil(try resolve("Big Sur").path)
    }

    func testSymlinkOutOfAssetDataIsRejected() throws {
        try madesktop("Big Sur")
        try file("outside.heic", under: root)
        let target = try asset("a", specifier: "Big Sur", fileName: "link.heic", write: false)
        try FileManager.default.createSymbolicLink(
            at: target, withDestinationURL: root.appendingPathComponent("outside.heic"))
        XCTAssertNil(try resolve("Big Sur").path)
    }

    // MARK: - names and collisions

    func testSonomaStillBeatsTheSonomaGraphicVideo() throws {
        try file("Sonoma.heic")
        for n in ["Light Landscape", "Light Portrait", "Dark Landscape", "Dark Portrait"] {
            try file(".wallpapers/Sonoma/Sonoma Graphic \(n).mov")
        }
        XCTAssertEqual(try resolve("Sonoma").kind, .still)
        XCTAssertTrue(try resolve("Sonoma").isLocal)

        let videos = SystemWallpapers.catalogue(desktopPictures: pictures, assetRoot: assets)
            .filter { $0.kind == .video }
        XCTAssertEqual(videos.map(\.name), ["Sonoma Graphic"])
        XCTAssertThrowsError(try SystemWallpapers.file(
            for: "Sonoma Graphic", desktopPictures: pictures, assetRoot: assets)) {
            guard case WallpaperError.unsupported = $0 else { return XCTFail("\($0)") }
        }
    }

    func testThumbnailsInsideDotWallpapersAreSkipped() throws {
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon.heic")
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail.heic")
        try file(".wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail.png")
        let names = SystemWallpapers.catalogue(desktopPictures: pictures, assetRoot: assets).map(\.name)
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
        try SystemWallpapers.file(forDescriptor: url, desktopPictures: pictures, assetRoot: assets)
    }

    func testDescriptorInPicturesDirResolvesToTheAsset() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try asset("abc", specifier: "Big Sur Graphic", fileName: "BigSurGraphic.heic")
        let url = pictures.appendingPathComponent("Big Sur Graphic.madesktop")
        XCTAssertEqual(try descriptorFile(url).path, target.path)
    }

    func testDescriptorCopiedElsewhereResolvesByStem() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try asset("abc", specifier: "Big Sur Graphic", fileName: "BigSurGraphic.heic")
        try file("Big Sur Graphic.madesktop", under: root, contents: "not a plist")
        XCTAssertEqual(
            try descriptorFile(root.appendingPathComponent("Big Sur Graphic.madesktop")).path,
            target.path)
    }

    func testDescriptorContentsAreNeverRead() throws {
        try madesktop("Big Sur Graphic", dynamic: true)
        let target = try asset("abc", specifier: "Big Sur Graphic", fileName: "BigSurGraphic.heic")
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

    func testNotDownloadedReportEncodesPathAsNull() throws {
        let obj = try reportObject(SystemWallpaper(name: "Sequoia", kind: .dynamic, path: nil))
        XCTAssertTrue(obj["path"] is NSNull, "path must be present as null: \(obj)")
        XCTAssertEqual(obj["local"] as? Bool, false)
    }

    func testDownloadedReportCarriesItsPath() throws {
        let url = URL(fileURLWithPath: "/tmp/a.heic")
        let obj = try reportObject(SystemWallpaper(name: "A", kind: .still, path: url))
        XCTAssertEqual(obj["path"] as? String, "/tmp/a.heic")
    }
}
