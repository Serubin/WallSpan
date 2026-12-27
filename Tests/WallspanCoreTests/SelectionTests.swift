// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class SelectionTests: XCTestCase {
    private var root: URL!
    private var pictures: URL { root.appendingPathComponent("Desktop Pictures", isDirectory: true) }
    private var apple: URL { root.appendingPathComponent("apple", isDirectory: true) }
    private var wallspan: URL { root.appendingPathComponent("wallspan", isDirectory: true) }
    private var selectionURL: URL { root.appendingPathComponent("selection.json") }
    private var resolver: SelectionResolver {
        SelectionResolver(
            desktopPictures: pictures,
            downloads: [.init(source: .wallspan, folder: wallspan), .init(source: .macos, folder: apple)])
    }

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - fixtures

    @discardableResult
    private func touch(_ relative: String, under base: URL? = nil) throws -> URL {
        let url = (base ?? root).appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func madesktop(_ id: String, dynamic: Bool = false) throws {
        let plist: [String: Any] = ["mobileAssetID": id, "isDynamic": dynamic, "isSolar": false]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: pictures.appendingPathComponent("\(id).madesktop"))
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

    private func download(_ id: String, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).heic")
        try validHEIC.write(to: url)
        return url
    }

    /// A fake Mac: a bundled still, a not-downloaded dynamic one, and a video.
    private func fakeCatalogue() throws {
        try touch("Sonoma.heic", under: pictures)
        try madesktop("Big Sur", dynamic: true)
        try touch(".wallpapers/Sonoma Graphic/Sonoma Graphic Dark Landscape.mov", under: pictures)
    }

    /// The stored form of a path, which drops a `/private` prefix like `config set --dir`.
    private func stored(_ url: URL) -> String { url.standardizedFileURL.path }

    private func entries(_ args: [String]) throws -> [SelectionEntry] {
        try SelectionBuilder.entries(from: args, resolver: resolver)
    }

    private func code(of error: Error) -> JSONOutput.ErrorCode? {
        switch error {
        case let e as SelectionError: return e.code
        case let e as WallpaperError:
            switch e {
            case .unsupported: return .unsupportedWallpaper
            case .notFound: return .systemWallpaperNotFound
            case .ambiguous: return .badArgument
            default: return nil
            }
        default: return nil
        }
    }

    // MARK: - storage

    func testRoundTripAndMissingFile() throws {
        XCTAssertEqual(try SelectionStore.load(from: selectionURL).get(), Selection())
        var s = Selection(active: true, entries: [.system("Sonoma"), .file("/a/b.jpg")])
        try SelectionStore.save(s, to: selectionURL)
        XCTAssertEqual(try SelectionStore.load(from: selectionURL).get(), s)
        s.active = false
        try SelectionStore.save(s, to: selectionURL)
        XCTAssertEqual(try SelectionStore.load(from: selectionURL).get().active, false)
    }

    func testShapeOnDisk() throws {
        try SelectionStore.save(
            Selection(active: true, entries: [.system("Sonoma"), .file("/a/b.jpg")]), to: selectionURL)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: selectionURL)) as? [String: Any]
        XCTAssertEqual(raw?["active"] as? Bool, true)
        let list = raw?["entries"] as? [[String: String]]
        XCTAssertEqual(list, [["system": "Sonoma"], ["file": "/a/b.jpg"]])
    }

    func testUnrecognisedEntryAndUnknownKeysSurviveARewrite() throws {
        let json = #"{"active":true,"entries":[{"system":"Sonoma"},{"video":"x"},{"file":1},"bare"],"future":{"a":[1,2]}}"#
        let s = try SelectionStore.parse(Data(json.utf8)).get()
        XCTAssertEqual(s.entries.count, 4)
        XCTAssertEqual(s.entries[0], .system("Sonoma"))
        for e in s.entries.dropFirst() {
            guard case .unrecognised = e else { return XCTFail("expected unrecognised: \(e)") }
            XCTAssertNil(e.key)
        }
        try SelectionStore.save(try s.returningToFolder(config: CycleConfig(playlistDirectory: "/x")), to: selectionURL)
        let back = try JSONSerialization.jsonObject(with: Data(contentsOf: selectionURL)) as? [String: Any]
        XCTAssertEqual(back?["active"] as? Bool, false)
        let list = try XCTUnwrap(back?["entries"] as? [Any])
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual((list[1] as? [String: String]), ["video": "x"])
        XCTAssertEqual((list[2] as? [String: Int]), ["file": 1])
        XCTAssertEqual(list[3] as? String, "bare")
        XCTAssertNotNil(back?["future"])
        XCTAssertEqual(try SelectionStore.load(from: selectionURL).get().entries, s.entries)
    }

    func testUnparseableFilesAreUnreadable() throws {
        for bad in ["not json", "[1,2]", #"{"entries":"x"}"#, #"{"active":1}"#, #"{"active":"yes"}"#] {
            XCTAssertThrowsError(try SelectionStore.parse(Data(bad.utf8)).get(), bad) { error in
                XCTAssertTrue(error is SelectionStore.Unreadable)
            }
        }
        try Data("not json".utf8).write(to: selectionURL)
        guard case .failure = SelectionStore.load(from: selectionURL) else { return XCTFail("readable") }
        XCTAssertEqual(try String(contentsOf: selectionURL, encoding: .utf8), "not json")
        XCTAssertEqual(SelectionSummary.load(from: selectionURL).source, "folder")
        XCTAssertNotNil(SelectionSummary.load(from: selectionURL).error)
    }

    func testAbsentKeysDefault() throws {
        XCTAssertEqual(try SelectionStore.parse(Data("{}".utf8)).get(), Selection())
    }

    func testReturningToFolderNeedsAFolder() throws {
        let s = Selection(active: true, entries: [.system("Sonoma")])
        XCTAssertThrowsError(try s.returningToFolder(config: CycleConfig())) {
            XCTAssertEqual(($0 as? SelectionError)?.code, .noPlaylistDirectory)
        }
        let off = try s.returningToFolder(config: CycleConfig(playlistDirectory: "/x"))
        XCTAssertFalse(off.active)
        XCTAssertEqual(off.entries, s.entries)
    }

    func testSummaryCountsEntriesWhileInactive() throws {
        try SelectionStore.save(
            Selection(active: false, entries: [.system("A"), .file("/b")]), to: selectionURL)
        let summary = SelectionSummary.load(from: selectionURL)
        XCTAssertEqual(summary, SelectionSummary(source: "folder", count: 2, error: nil))
        try SelectionStore.save(
            Selection(active: true, entries: [.system("A"), .file("/b")]), to: selectionURL)
        XCTAssertEqual(SelectionSummary.load(from: selectionURL).source, "selection")
    }

    func testConfigKeepsItsSixKeys() throws {
        let data = try JSONEncoder().encode(CycleConfig(playlistDirectory: "/x"))
        let keys = Set(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        XCTAssertEqual(keys, ["playlistDirectory", "intervalSeconds", "shuffle", "recursive",
                              "paused", "idleDeferSeconds"])
    }

    // MARK: - parsing arguments

    func testSystemAndPathArguments() throws {
        try fakeCatalogue()
        let png = try touch("pics/a.png")
        let got = try entries(["system:sonoma", png.path, "system:Big Sur"])
        // Case is normalised to the catalogue's name.
        XCTAssertEqual(got, [.system("Sonoma"), .file(stored(png)), .system("Big Sur")])
    }

    func testMadesktopPathBecomesASystemEntry() throws {
        try fakeCatalogue()
        let descriptor = pictures.appendingPathComponent("Big Sur.madesktop")
        XCTAssertEqual(try entries([descriptor.path]), [.system("Big Sur")])
    }

    func testFileNamedLikeAPrefixIsReachableWithDotSlash() throws {
        let file = try touch("system:odd.png")
        let before = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(root.path)
        defer { FileManager.default.changeCurrentDirectoryPath(before) }
        XCTAssertEqual(try entries(["./system:odd.png"]), [.file(stored(file))])
    }

    func testDuplicatesDropKeepingFirstAndOrderKept() throws {
        try fakeCatalogue()
        let a = try touch("a.png"), b = try touch("b.png")
        let got = try entries([b.path, "system:Sonoma", a.path, "system:SONOMA", b.path])
        XCTAssertEqual(got, [.file(stored(b)), .system("Sonoma"), .file(stored(a))])
    }

    func testNotDownloadedBuiltInIsAccepted() throws {
        try fakeCatalogue()
        XCTAssertEqual(try entries(["system:Big Sur"]), [.system("Big Sur")])
    }

    func testRefusalsCarryTheirCodes() throws {
        try fakeCatalogue()
        let video = try touch("clip.mov")
        let text = try touch("notes.txt")
        let dir = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cases: [([String], JSONOutput.ErrorCode)] = [
            ([], .badArgument),
            (["system:"], .badArgument),
            (["system:No Such"], .systemWallpaperNotFound),
            (["system:Sonoma Graphic"], .unsupportedWallpaper),
            ([root.appendingPathComponent("nope.png").path], .noSuchFile),
            ([dir.path], .noSuchFile),
            ([video.path], .unsupportedWallpaper),
            ([text.path], .unsupportedWallpaper),
        ]
        for (args, expected) in cases {
            XCTAssertThrowsError(try entries(args), "\(args)") { XCTAssertEqual(code(of: $0), expected, "\(args)") }
        }
    }

    func testAmbiguousNameIsABadArgument() throws {
        try touch(".wallpapers/One/big sur.heic", under: pictures)
        try touch(".wallpapers/Two/BIG SUR.heic", under: pictures)
        XCTAssertThrowsError(try entries(["system:Big Sur"])) {
            XCTAssertEqual(code(of: $0), .badArgument)
        }
    }

    func testOneRefusalWritesNothingBecauseTheBuilderOnlyReturns() throws {
        try fakeCatalogue()
        let good = try touch("a.png")
        XCTAssertThrowsError(try entries([good.path, "system:No Such"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: selectionURL.path))
    }

    // MARK: - resolution

    func testResolvesBundledAndDownloadedBuiltIns() throws {
        try fakeCatalogue()
        let still = resolver.resolve(.system("Sonoma"))
        XCTAssertEqual(still.url?.lastPathComponent, "Sonoma.heic")
        XCTAssertNil(still.problem)

        let target = try download("Big Sur", into: wallspan)
        let dynamic = resolver.resolve(.system("Big Sur"))
        XCTAssertEqual(dynamic.url?.path, target.path)
        XCTAssertEqual(dynamic.kind, "dynamic")
    }

    func testABuiltInCopyThatMovesIsFoundAgainByName() throws {
        try fakeCatalogue()
        let first = try download("Big Sur", into: apple)
        XCTAssertEqual(resolver.resolve(.system("Big Sur")).url?.path, first.path)
        try FileManager.default.removeItem(at: first)
        XCTAssertEqual(resolver.resolve(.system("Big Sur")).problem, .notDownloaded)
        let second = try download("Big Sur", into: wallspan)
        XCTAssertEqual(resolver.resolve(.system("Big Sur")).url?.path, second.path)
    }

    func testEachProblemKind() throws {
        try fakeCatalogue()
        XCTAssertEqual(resolver.resolve(.system("Big Sur")).problem, .notDownloaded)
        XCTAssertEqual(resolver.resolve(.system("Big Sur")).kind, "dynamic")
        XCTAssertEqual(resolver.resolve(.system("Nope")).problem, .notFound)
        XCTAssertEqual(resolver.resolve(.system("Sonoma Graphic")).problem, .unsupported)
        XCTAssertEqual(resolver.resolve(.file(root.appendingPathComponent("gone.png").path)).problem, .noSuchFile)
        let video = try touch("clip.mov")
        XCTAssertEqual(resolver.resolve(.file(video.path)).problem, .unsupported)
        XCTAssertEqual(resolver.resolve(.unrecognised(Data("{}".utf8))).problem, .unrecognised)
        let png = try touch("a.png")
        let ok = resolver.resolve(.file(png.path))
        XCTAssertEqual(ok.url?.path, png.path)
        XCTAssertNil(ok.problem)
    }

    func testResolveAllMatchesResolve() throws {
        try fakeCatalogue()
        let list: [SelectionEntry] = [.system("Sonoma"), .system("Big Sur"), .file("/nope.png")]
        XCTAssertEqual(resolver.resolveAll(list), list.map(resolver.resolve))
    }

    // MARK: - payload

    func testReportEntriesAlwaysCarryEveryKey() throws {
        try fakeCatalogue()
        let png = try touch("a.png")
        let selection = Selection(
            active: true, entries: [.system("Big Sur"), .file(png.path), .unrecognised(Data("{\"v\":1}".utf8))])
        let json = try JSONOutput.envelope(Contract.SelectionReport(selection, resolver: resolver), as: "selection")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let report = try XCTUnwrap(root["selection"] as? [String: Any])
        XCTAssertEqual(report["active"] as? Bool, true)
        XCTAssertNotNil(report["selectionPath"])
        let list = try XCTUnwrap(report["entries"] as? [[String: Any]])
        XCTAssertEqual(list.count, 3)
        for entry in list {
            XCTAssertEqual(Set(entry.keys), ["kind", "name", "path", "resolvedPath", "wallpaperKind", "problem"])
        }
        XCTAssertEqual(list[0]["problem"] as? String, "system_wallpaper_not_downloaded")
        XCTAssertTrue(list[0]["path"] is NSNull)
        XCTAssertTrue(list[1]["name"] is NSNull)
        XCTAssertEqual(list[2]["problem"] as? String, "unrecognised_entry")
        XCTAssertTrue(list[2]["kind"] is NSNull)
    }

    func testConfigAndStatusReportsCarryTheNewFields() throws {
        let summary = SelectionSummary(source: "selection", count: 2, error: nil)
        let config = try JSONOutput.envelope(
            Contract.ConfigReport(CycleConfig(), imageCount: nil, selection: summary), as: "config")
        let c = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])
        let body = try XCTUnwrap(c["config"] as? [String: Any])
        XCTAssertEqual(body["source"] as? String, "selection")
        XCTAssertEqual(body["selectionCount"] as? Int, 2)
        XCTAssertTrue(body["selectionError"] is NSNull)
    }
}
