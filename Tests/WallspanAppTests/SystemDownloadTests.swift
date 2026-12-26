// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import CryptoKit
import Compression
import ImageIO
import XCTest
@testable import WallspanApp

/// No test here touches the network or an Apple file: archives are built in the test, and the
/// downloader runs against a `URLProtocol` stub.
final class SystemDownloadTests: XCTestCase {
    private var dir: URL!
    private var home: URL { dir.appendingPathComponent("home") }
    private var folder: URL {
        home.appendingPathComponent("Library/Application Support/wallspan/system-wallpapers")
    }
    private let assetID = "Big Sur"
    private var destination: URL { folder.appendingPathComponent("Big Sur.heic") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-download-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        StubProtocol.reset()
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - fixtures

    private func image(_ type: String) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for row in 0..<16 {
            context.setFillColor(red: CGFloat(row) / 16, green: 0.4, blue: 0.7, alpha: 1)
            context.fill(CGRect(x: 0, y: row * 8, width: 128, height: 8))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func heic() throws -> Data { try image("public.heic") }

    private func infoPlist(_ id: String) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["MobileAssetProperties": ["DesktopPictureID": id]],
            format: .xml, options: 0)
    }

    private struct Member {
        var name: String
        var data: Data
        var method = 0
        var flags: UInt16 = 0x800
        var crc: UInt32?
        var declaredSize: Int?
        var zip64 = false
        var rawStored: Data?
    }

    private func crc(_ data: Data) -> UInt32 {
        ~data.withUnsafeBytes { SystemDownload.crc32Update(0xFFFF_FFFF, $0) }
    }

    private func deflate(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: data.count + 1024)
        let size = data.withUnsafeBytes { source in
            compression_encode_buffer(
                &out, out.count, source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                nil, COMPRESSION_ZLIB)
        }
        return Data(out[0..<size])
    }

    private func zip(_ members: [Member], comment: Data = Data()) -> Data {
        func le<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var body = Data()
        var central = Data()
        for member in members {
            let name = Data(member.name.utf8)
            let stored = member.rawStored ?? (member.method == 8 ? deflate(member.data) : member.data)
            let size = member.declaredSize ?? member.data.count
            let offset = body.count
            var local = le(UInt32(0x04034b50)) + le(UInt16(20)) + le(member.flags)
            local += le(UInt16(member.method)) + le(UInt16(0)) + le(UInt16(0x21))
            local += le(member.crc ?? crc(member.data)) + le(UInt32(stored.count)) + le(UInt32(size))
            local += le(UInt16(name.count)) + le(UInt16(0)) + name
            body += local + stored

            var entry = le(UInt32(0x02014b50)) + le(UInt16(20)) + le(UInt16(20)) + le(member.flags)
            entry += le(UInt16(member.method)) + le(UInt16(0)) + le(UInt16(0x21))
            entry += le(member.crc ?? crc(member.data))
            entry += le(member.zip64 ? UInt32.max : UInt32(stored.count)) + le(UInt32(size))
            entry += le(UInt16(name.count)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0))
            entry += le(UInt16(0)) + le(UInt32(0)) + le(UInt32(offset)) + name
            central += entry
        }
        var end = le(UInt32(0x06054b50)) + le(UInt16(0)) + le(UInt16(0))
        end += le(UInt16(members.count)) + le(UInt16(members.count))
        end += le(UInt32(central.count)) + le(UInt32(body.count)) + le(UInt16(comment.count)) + comment
        return body + central + end
    }

    /// Apple's own five-entry shape and order.
    private func appleShape(
        heic: Data, method: Int = 0, id: String? = nil, plist: Data? = nil
    ) throws -> [Member] {
        let id = id ?? assetID
        return [
            Member(name: "META-INF/", data: Data()),
            Member(name: "META-INF/com.apple.ZipMetadata.plist", data: Data("{}".utf8), flags: 0),
            Member(name: "AssetData/", data: Data()),
            Member(name: "AssetData/\(id).heic", data: heic, method: method),
            Member(name: "Info.plist", data: try plist ?? infoPlist(id)),
        ]
    }

    private func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }

    private func offer(_ archive: Data, size: Int? = nil, sha1 digest: Data? = nil)
        -> SystemDownload.Offer {
        SystemDownload.Offer(
            assetID: assetID, url: URL(string: "https://updates.cdn-apple.com/a/b.zip")!,
            size: size ?? archive.count, sha1: digest ?? sha1(archive), destination: destination)
    }

    private func pipeline(
        _ archive: Data, size: Int? = nil, sha1 digest: Data? = nil
    ) -> SystemDownloadPipeline {
        SystemDownloadPipeline(offer: offer(archive, size: size, sha1: digest))
    }

    /// Runs the pipeline the way the downloader does, and cleans up on a refusal.
    private func install(_ pipeline: SystemDownloadPipeline, _ archive: Data) throws {
        try pipeline.begin()
        do {
            try pipeline.append(archive)
            try pipeline.verifyAndInstall()
        } catch {
            pipeline.abort()
            throw error
        }
    }

    private func assertRefused(
        _ archive: Data, size: Int? = nil, sha1 digest: Data? = nil, containing text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(
            try install(pipeline(archive, size: size, sha1: digest), archive),
            file: file, line: line
        ) { error in
            XCTAssertTrue(
                (error as? SystemDownload.Failure)?.message.contains(text) == true,
                "\(error)", file: file, line: line)
        }
        assertNothingLeft(file: file, line: line)
    }

    private func assertNothingLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), file: file, line: line)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertEqual(left, [], file: file, line: line)
    }

    // MARK: - the redirect and host rule

    func testRedirectRuleTable() {
        let allowed = [
            "https://updates.cdn-apple.com/a/b.zip", "https://UPDATES.cdn-apple.com/x",
            "https://updates.cdn-apple.com:443/x",
        ]
        let refused = [
            "http://updates.cdn-apple.com/a.zip", "https://cdn-apple.com/a.zip",
            "https://updates.cdn-apple.com.evil.example/a.zip",
            "https://evil.example/updates.cdn-apple.com", "https://updates.cdn-apple.com:8443/a",
            "https://user:pw@updates.cdn-apple.com/a", "https://user@updates.cdn-apple.com/a",
            "ftp://updates.cdn-apple.com/a", "file:///etc/hosts", "https://updates.cdn-apple.com./a",
        ]
        for url in allowed { XCTAssertTrue(SystemDownload.isAllowedURL(URL(string: url)!), url) }
        for url in refused { XCTAssertFalse(SystemDownload.isAllowedURL(URL(string: url)!), url) }
    }

    // MARK: - catalogue

    private func asset(_ id: String = "Big Sur", _ changes: [String: Any?] = [:]) -> [String: Any] {
        var entry: [String: Any] = [
            "DesktopPictureID": id, "__BaseURL": "https://updates.cdn-apple.com/assets/",
            "__RelativePath": "\(id.replacingOccurrences(of: " ", with: "")).zip",
            "_DownloadSize": 1234, "_Measurement": Data(repeating: 7, count: 20),
            "_MeasurementAlgorithm": "SHA-1",
        ]
        for (key, value) in changes { entry[key] = value }
        return entry
    }

    private func catalogue(_ assets: [Any]) throws -> URL {
        let url = dir.appendingPathComponent("catalogue-\(UUID().uuidString).xml")
        try PropertyListSerialization.data(
            fromPropertyList: ["Assets": assets], format: .xml, options: 0).write(to: url)
        return url
    }

    func testMissingCatalogueGivesNoOffers() {
        XCTAssertTrue(SystemDownload.readCatalogue(at: dir.appendingPathComponent("nope.xml")).isEmpty)
        let junk = dir.appendingPathComponent("junk.xml")
        try? Data("not a plist".utf8).write(to: junk)
        XCTAssertTrue(SystemDownload.readCatalogue(at: junk).isEmpty)
    }

    func testAnOversizedCatalogueGivesNoOffers() throws {
        let url = dir.appendingPathComponent("big.xml")
        try Data(repeating: 0x20, count: SystemDownload.maxCatalogueBytes + 1).write(to: url)
        XCTAssertTrue(SystemDownload.readCatalogue(at: url).isEmpty)
    }

    func testAnExactMatchGivesAnOfferWithTheRightURLSizeAndDigest() throws {
        let read = SystemDownload.readCatalogue(at: try catalogue([asset()]))
        let wallpaper = Contract.SystemWallpaper(
            name: "Big Sur", kind: "dynamic", local: false, downloadPath: destination.path)
        let offer = try XCTUnwrap(SystemDownload.offer(for: wallpaper, catalogue: read, home: home))
        XCTAssertEqual(offer.url.absoluteString, "https://updates.cdn-apple.com/assets/BigSur.zip")
        XCTAssertEqual(offer.size, 1234)
        XCTAssertEqual(offer.sha1, Data(repeating: 7, count: 20))
        XCTAssertEqual(offer.destination, destination)
        XCTAssertEqual(offer.folder.path, folder.path)
    }

    func testEachMissingOrMistypedFieldGivesNoOffer() throws {
        let broken: [[String: Any?]] = [
            ["DesktopPictureID": nil], ["DesktopPictureID": 5], ["DesktopPictureID": "a/b"],
            ["DesktopPictureID": "../x"], ["__BaseURL": nil], ["__BaseURL": 5],
            ["__RelativePath": nil], ["__RelativePath": Data()], ["_DownloadSize": nil],
            ["_DownloadSize": "1234"], ["_DownloadSize": 12.5], ["_DownloadSize": 0],
            ["_DownloadSize": -1], ["_DownloadSize": SystemDownload.maxArchiveBytes + 1],
            ["_Measurement": nil], ["_Measurement": "abc"],
            ["_Measurement": Data(repeating: 1, count: 19)],
            ["_Measurement": Data(repeating: 1, count: 32)], ["_MeasurementAlgorithm": nil],
            ["_MeasurementAlgorithm": "MD5"], ["_MeasurementAlgorithm": "SHA-256"],
            ["_MeasurementAlgorithm": "sha-1"],
        ]
        for changes in broken {
            let read = SystemDownload.readCatalogue(at: try catalogue([asset("Big Sur", changes)]))
            XCTAssertTrue(read.isEmpty, "\(changes)")
        }
    }

    func testANonAppleOrNonHTTPSURLGivesNoOffer() throws {
        let broken = [
            "http://updates.cdn-apple.com/assets/", "https://example.com/assets/",
            "https://updates.cdn-apple.com:8443/assets/", "https://u:p@updates.cdn-apple.com/assets/",
            "ftp://updates.cdn-apple.com/assets/",
        ]
        for base in broken {
            let read = SystemDownload.readCatalogue(
                at: try catalogue([asset("Big Sur", ["__BaseURL": base])]))
            XCTAssertTrue(read.isEmpty, base)
        }
    }

    func testADuplicateDesktopPictureIDGivesNoOffer() throws {
        let read = SystemDownload.readCatalogue(at: try catalogue([
            asset("Big Sur"), asset("Big Sur", ["_DownloadSize": 99]), asset("The Lake"),
        ]))
        XCTAssertNil(read["Big Sur"])
        XCTAssertNotNil(read["The Lake"])
        let withInvalidTwin = SystemDownload.readCatalogue(at: try catalogue([
            asset("Big Sur"), asset("Big Sur", ["_MeasurementAlgorithm": "MD5"]),
        ]))
        XCTAssertTrue(withInvalidTwin.isEmpty)
    }

    func testACaseOnlyMismatchGivesNoOffer() throws {
        let read = SystemDownload.readCatalogue(at: try catalogue([asset("Big Sur")]))
        let wallpaper = Contract.SystemWallpaper(
            name: "Big sur", kind: "dynamic", local: false,
            downloadPath: folder.appendingPathComponent("Big sur.heic").path)
        XCTAssertNil(SystemDownload.offer(for: wallpaper, catalogue: read, home: home))
    }

    func testAMissingOrImplausibleDownloadPathGivesNoOffer() throws {
        let read = SystemDownload.readCatalogue(at: try catalogue([asset()]))
        let support = home.appendingPathComponent("Library/Application Support").path
        let paths: [String?] = [
            nil, "Big Sur.heic", "relative/Big Sur.heic", "\(support)/wallspan/../x/Big Sur.heic",
            "\(support)/wallspan/Big Sur.png", "\(support)/wallspan/.Big Sur.heic",
            "/tmp/Big Sur.heic", "\(home.path)/Big Sur.heic", "\(support)/Big Sur.heic",
            "\(support)/wallspan//Big Sur.heic", "\(support)-evil/wallspan/Big Sur.heic",
            "\(support)/wallspan/Big Sur.heic/",
        ]
        for path in paths {
            let wallpaper = Contract.SystemWallpaper(
                name: "Big Sur", kind: "dynamic", local: false, downloadPath: path)
            XCTAssertNil(SystemDownload.offer(for: wallpaper, catalogue: read, home: home), "\(path ?? "nil")")
        }
        let local = Contract.SystemWallpaper(
            name: "Big Sur", kind: "dynamic", local: true, path: "/x/Big Sur.heic",
            downloadPath: destination.path)
        XCTAssertNil(SystemDownload.offer(for: local, catalogue: read, home: home))
    }

    // MARK: - verification, happy paths

    private func assertInstalled(_ heic: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: destination), heic, file: file, line: line)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Big Sur.heic"],
            file: file, line: line)
    }

    func testAppleShapeStoredHEIC() throws {
        let heic = try heic()
        let archive = zip(try appleShape(heic: heic))
        try install(pipeline(archive), archive)
        try assertInstalled(heic)
    }

    func testAppleShapeDeflatedHEIC() throws {
        let heic = try heic()
        let archive = zip(try appleShape(heic: heic, method: 8))
        try install(pipeline(archive), archive)
        try assertInstalled(heic)
    }

    func testAnInvalidLeftoverAtTheDestinationIsReplacedAndALinkIsNotWrittenThrough() throws {
        let heic = try heic()
        let archive = zip(try appleShape(heic: heic))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let victim = dir.appendingPathComponent("victim")
        try Data("keep".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: victim)
        try install(pipeline(archive), archive)
        XCTAssertEqual(try Data(contentsOf: victim), Data("keep".utf8))
        try assertInstalled(heic)
    }

    // MARK: - verification, refusals

    func testWrongSizeIsRefused() throws {
        let archive = zip(try appleShape(heic: try heic()))
        assertRefused(archive, size: archive.count + 1, containing: "size")
        assertRefused(archive, size: archive.count - 1, containing: "more than")
    }

    func testWrongChecksumIsRefused() throws {
        let archive = zip(try appleShape(heic: try heic()))
        assertRefused(archive, sha1: Data(repeating: 0, count: 20), containing: "checksum")
        var flipped = archive
        flipped[10] ^= 1
        assertRefused(flipped, sha1: sha1(archive), containing: "checksum")
    }

    func testUnexpectedEntryIsRefused() throws {
        let heic = try heic()
        var extra = try appleShape(heic: heic)
        extra.append(Member(name: "Extra.txt", data: Data("x".utf8)))
        assertRefused(zip(extra), containing: "unexpected contents")

        var macosx = try appleShape(heic: heic)
        macosx.insert(Member(name: "__MACOSX/", data: Data()), at: 0)
        assertRefused(zip(macosx), containing: "unexpected contents")

        var duplicate = try appleShape(heic: heic)
        duplicate.append(duplicate[3])
        assertRefused(zip(duplicate), containing: "unexpected contents")

        var missing = try appleShape(heic: heic)
        missing.remove(at: 3)
        assertRefused(zip(missing), containing: "unexpected contents")

        var noPlist = try appleShape(heic: heic)
        noPlist.removeLast()
        assertRefused(zip(noPlist), containing: "unexpected contents")
    }

    func testUnexpectedEntryNamesWithTraversalAreRefused() throws {
        let heic = try heic()
        for name in ["../AssetData/\(assetID).heic", "AssetData/../\(assetID).heic",
                     "/AssetData/\(assetID).heic", "AssetData/Other.heic",
                     "AssetData/\(assetID).heic/"] {
            var members = try appleShape(heic: heic)
            members[3].name = name
            assertRefused(zip(members), containing: "unexpected contents")
        }
    }

    func testEncryptedZip64MultiDiskAndOtherMethodsAreRefused() throws {
        let heic = try heic()
        var encrypted = try appleShape(heic: heic)
        encrypted[3].flags = 0x801
        assertRefused(zip(encrypted), containing: "does not accept")

        var other = try appleShape(heic: heic)
        other[3].flags = 0x40
        assertRefused(zip(other), containing: "does not accept")

        var zip64 = try appleShape(heic: heic)
        zip64[3].zip64 = true
        assertRefused(zip(zip64), containing: "does not accept")

        var method = try appleShape(heic: heic)
        method[3].method = 12
        assertRefused(zip(method), containing: "does not accept")

        var multiDisk = zip(try appleShape(heic: heic))
        multiDisk[multiDisk.count - 22 + 4] = 1
        assertRefused(multiDisk, containing: "does not accept")
    }

    func testABadCRCOrADishonestSizeIsRefused() throws {
        let heic = try heic()
        var badCRC = try appleShape(heic: heic)
        badCRC[3].crc = 0xDEAD_BEEF
        assertRefused(zip(badCRC), containing: "damaged")

        var pastDeclared = try appleShape(heic: heic, method: 8)
        pastDeclared[3].declaredSize = heic.count - 10
        assertRefused(zip(pastDeclared), containing: "past its declared size")

        var shortDeclared = try appleShape(heic: heic, method: 8)
        shortDeclared[3].declaredSize = heic.count + 10
        assertRefused(zip(shortDeclared), containing: "damaged")
    }

    func testAWrongInfoPlistIDIsRefused() throws {
        let archive = zip(try appleShape(heic: try heic(), plist: try infoPlist("The Lake")))
        assertRefused(archive, containing: "different wallpaper")
        let garbage = zip(try appleShape(heic: try heic(), plist: Data("nope".utf8)))
        assertRefused(garbage, containing: "different wallpaper")
    }

    func testNonHEICPayloadIsRefused() throws {
        let png = zip(try appleShape(heic: try image("public.png")))
        assertRefused(png, containing: "not a complete HEIC")
        let text = zip(try appleShape(heic: Data("hello hello hello".utf8)))
        assertRefused(text, containing: "not a complete HEIC")
    }

    func testATruncatedHEICIsRefused() throws {
        let heic = try heic()
        let archive = zip(try appleShape(heic: heic.prefix(heic.count - 100)))
        assertRefused(archive, containing: "not a complete HEIC")
    }

    func testAnArchiveThatIsNotAZipIsRefused() {
        let junk = Data(repeating: 0x41, count: 4096)
        assertRefused(junk, containing: "not a valid wallpaper archive")
    }

    func testASymlinkedDestinationFolderIsRefused() throws {
        let archive = zip(try appleShape(heic: try heic()))
        let target = dir.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
        XCTAssertThrowsError(try install(pipeline(archive), archive)) {
            XCTAssertTrue(($0 as? SystemDownload.Failure)?.message.contains("not a plain folder") == true)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testASymlinkedParentFolderIsRefused() throws {
        let archive = zip(try appleShape(heic: try heic()))
        let target = dir.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: folder.deletingLastPathComponent().deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.deletingLastPathComponent(), withDestinationURL: target)
        XCTAssertThrowsError(try install(pipeline(archive), archive))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testAMissingFolderIsCreatedPrivate() throws {
        let archive = zip(try appleShape(heic: try heic()))
        try install(pipeline(archive), archive)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions]
        XCTAssertEqual((mode as? NSNumber)?.intValue, 0o700)
    }

    // MARK: - cancel at each stage

    private func cancelling(at stage: SystemDownloadPipeline.Stage) throws -> Error? {
        let archive = zip(try appleShape(heic: try heic()))
        let pipeline = pipeline(archive)
        pipeline.stageHook = { if $0 == stage { pipeline.cancel() } }
        do {
            try install(pipeline, archive)
            return nil
        } catch {
            return error
        }
    }

    func testCancelDuringHashingLeavesNothing() throws {
        XCTAssertEqual(try cancelling(at: .hashing) as? SystemDownload.Failure, .cancelled)
        assertNothingLeft()
    }

    func testCancelDuringExtractionLeavesNothing() throws {
        XCTAssertEqual(try cancelling(at: .extracting) as? SystemDownload.Failure, .cancelled)
        assertNothingLeft()
    }

    func testCancelDuringTheHEICCheckLeavesNothing() throws {
        XCTAssertEqual(try cancelling(at: .checkingHEIC) as? SystemDownload.Failure, .cancelled)
        assertNothingLeft()
    }

    func testCancelJustBeforeTheRenameLeavesNothing() throws {
        XCTAssertEqual(try cancelling(at: .beforeRename) as? SystemDownload.Failure, .cancelled)
        assertNothingLeft()
    }

    func testCancelAfterTheRenameKeepsTheFileAndReportsSuccess() throws {
        XCTAssertNil(try cancelling(at: .installed))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Big Sur.heic"])
    }

    func testCancelWhileReceivingLeavesNothing() throws {
        let archive = zip(try appleShape(heic: try heic()))
        let pipeline = pipeline(archive)
        try pipeline.begin()
        try pipeline.append(archive.prefix(100))
        pipeline.cancel()
        XCTAssertThrowsError(try pipeline.append(archive.suffix(10)))
        pipeline.abort()
        assertNothingLeft()
    }

    // MARK: - cancel inside the loops

    /// Incompressible and over two chunks, so both loops run more than once. The payload is
    /// never decoded: every cancel below lands before the HEIC check.
    private func bigArchive(method: Int) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        let payload = Data((0..<(3 << 20)).map { _ in UInt8.random(in: 0...255, using: &generator) })
        return zip(try appleShape(heic: payload, method: method))
    }

    /// Cancels from the `call`th loop check made while `stage` is current.
    private func cancelInLoop(
        method: Int, stage: SystemDownloadPipeline.Stage, call: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let archive = try bigArchive(method: method)
        let pipeline = pipeline(archive)
        var current: SystemDownloadPipeline.Stage?
        var checks = 0
        pipeline.stageHook = { current = $0; checks = 0 }
        pipeline.loopHook = {
            guard current == stage else { return }
            checks += 1
            if checks == call { pipeline.cancel() }
        }
        XCTAssertThrowsError(try install(pipeline, archive), file: file, line: line) {
            XCTAssertEqual($0 as? SystemDownload.Failure, .cancelled, file: file, line: line)
        }
        XCTAssertGreaterThanOrEqual(checks, call, "the loop never reached the cancel", file: file, line: line)
        assertNothingLeft(file: file, line: line)
    }

    func testCancelInsideTheHashLoopLeavesNothing() throws {
        try cancelInLoop(method: 0, stage: .hashing, call: 2)
        try cancelInLoop(method: 8, stage: .hashing, call: 2)
    }

    func testCancelInsideTheInflateLoopOfAStoredHEICLeavesNothing() throws {
        // Check 1 is Info.plist; checks 2 to 4 are the three chunks of the HEIC.
        try cancelInLoop(method: 0, stage: .extracting, call: 3)
    }

    func testCancelInsideTheInflateLoopOfADeflatedHEICLeavesNothing() throws {
        try cancelInLoop(method: 8, stage: .extracting, call: 3)
    }

    // MARK: - a stalled decoder

    func testATruncatedDeflateStreamIsRefusedAsDamaged() throws {
        let heic = try heic()
        var members = try appleShape(heic: heic, method: 8)
        // Declared as deflated, but the compressed bytes are cut short.
        members[3].rawStored = deflate(heic).prefix(40)
        assertRefused(zip(members), containing: "damaged")
    }

    // MARK: - sweep and disk space

    func testSweepRemovesOnlyMatchingRegularFilesAndNeverFollowsLinks() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let leftover = folder.appendingPathComponent(".Big Sur.wallspan-download-ABC.zip")
        let keeper = folder.appendingPathComponent("Big Sur.heic")
        let other = folder.appendingPathComponent(".hidden")
        let target = dir.appendingPathComponent("target")
        let link = folder.appendingPathComponent(".X.wallspan-download-LINK.heic")
        for url in [leftover, keeper, other, target] { try Data("x".utf8).write(to: url) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        SystemDownload.sweep(folder: folder)

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keeper.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testLowDiskSpaceIsRefusedBeforeAnythingIsWritten() throws {
        let archive = zip(try appleShape(heic: try heic()))
        let pipeline = pipeline(archive)
        pipeline.capacity = { _ in 1 }
        XCTAssertThrowsError(try pipeline.begin()) {
            XCTAssertTrue(($0 as? SystemDownload.Failure)?.message.contains("disk space") == true)
        }
        assertNothingLeft()
    }

    // MARK: - the downloader, against a stub

    private func downloader(capacity: @escaping (URL) -> Int64? = { _ in nil }) -> SystemDownloader {
        let config = SystemDownloader.defaultConfiguration()
        config.protocolClasses = [StubProtocol.self]
        let downloader = SystemDownloader(configuration: config)
        downloader.capacity = capacity
        return downloader
    }

    private func run(
        _ archive: Data, offer custom: SystemDownload.Offer? = nil,
        downloader: SystemDownloader? = nil,
        onFirstProgress: ((SystemDownloader.Transfer) -> Void)? = nil
    ) -> (Result<Void, SystemDownload.Failure>, [SystemDownloader.Event]) {
        let done = expectation(description: "done")
        let started = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: Result<Void, SystemDownload.Failure>?
        var events: [SystemDownloader.Event] = []
        var transfer: SystemDownloader.Transfer?
        var cancelled = false
        let created = (downloader ?? self.downloader()).start(
            custom ?? offer(archive),
            onEvent: { event in
                lock.lock()
                events.append(event)
                let first = !cancelled
                cancelled = true
                lock.unlock()
                if case .progress = event, first, let onFirstProgress {
                    _ = started.wait(timeout: .now() + 5)
                    lock.lock(); let current = transfer; lock.unlock()
                    if let current { onFirstProgress(current) }
                }
            },
            completion: { value in
                lock.lock(); result = value; lock.unlock()
                done.fulfill()
            })
        lock.lock(); transfer = created; lock.unlock()
        started.signal()
        wait(for: [done], timeout: 20)
        lock.lock(); defer { lock.unlock() }
        return (result ?? .failure(.refused("timed out")), events)
    }

    func testDownloadReportsProgressThenVerifyingAndInstalls() throws {
        let heic = try heic()
        let archive = zip(try appleShape(heic: heic))
        StubProtocol.respond(status: 200, contentLength: archive.count, chunks: [
            archive.prefix(archive.count / 2), archive.suffix(archive.count - archive.count / 2),
        ])
        let (result, events) = run(archive)
        XCTAssertNoThrow(try result.get())
        XCTAssertTrue(events.contains(.verifying))
        XCTAssertEqual(events.last, .verifying)
        XCTAssertTrue(events.contains { if case .progress(let f) = $0 { return f >= 0.99 }; return false })
        try assertInstalled(heic)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertEqual(StubProtocol.requests.first?.value(forHTTPHeaderField: "User-Agent"), "Wallspan")
    }

    func testDownloadCancelMidStreamDeletesThePartialFile() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(
            status: 200, contentLength: archive.count, chunks: [archive.prefix(archive.count - 10)], finish: false)
        let (result, _) = run(archive, onFirstProgress: { $0.cancel() })
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SystemDownload.Failure, .cancelled) }
        assertNothingLeft()
    }

    func testABodyLongerThanTheCatalogueSizeAborts() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(status: 200, contentLength: nil, chunks: [archive, Data(repeating: 0, count: 50)])
        let (result, _) = run(archive)
        XCTAssertThrowsError(try result.get()) {
            XCTAssertTrue(($0 as? SystemDownload.Failure)?.message.contains("more than") == true)
        }
        assertNothingLeft()
    }

    func testAContentLengthThatDisagreesWithTheCatalogueFails() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(status: 200, contentLength: archive.count + 5, chunks: [archive])
        let (result, _) = run(archive)
        XCTAssertThrowsError(try result.get())
        assertNothingLeft()
    }

    func testA404Fails() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(status: 404, contentLength: 3, chunks: [Data("no\n".utf8)])
        let (result, _) = run(archive)
        XCTAssertThrowsError(try result.get()) {
            XCTAssertTrue(($0 as? SystemDownload.Failure)?.message.contains("404") == true)
        }
        assertNothingLeft()
    }

    func testARedirectToAnotherHostOrToHTTPFails() throws {
        let archive = zip(try appleShape(heic: try heic()))
        for target in ["https://evil.example/a.zip", "http://updates.cdn-apple.com/a.zip"] {
            StubProtocol.redirect(to: target)
            let (result, _) = run(archive)
            XCTAssertThrowsError(try result.get()) {
                XCTAssertTrue(
                    ($0 as? SystemDownload.Failure)?.message.contains("redirected") == true, "\($0)")
            }
            assertNothingLeft()
            XCTAssertEqual(StubProtocol.requests.map(\.url?.host), ["updates.cdn-apple.com"])
        }
    }

    func testLowDiskSpaceFailsTheDownloadWithoutAnyRequest() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(status: 200, contentLength: archive.count, chunks: [archive])
        let (result, _) = run(archive, downloader: downloader(capacity: { _ in 10 }))
        XCTAssertThrowsError(try result.get()) {
            XCTAssertTrue(($0 as? SystemDownload.Failure)?.message.contains("disk space") == true)
        }
        XCTAssertEqual(StubProtocol.requests.count, 0)
        assertNothingLeft()
    }

    func testAWrongChecksumOverTheWireLeavesNothing() throws {
        let archive = zip(try appleShape(heic: try heic()))
        StubProtocol.respond(status: 200, contentLength: archive.count, chunks: [archive])
        let (result, _) = run(archive, offer: offer(archive, sha1: Data(repeating: 1, count: 20)))
        XCTAssertThrowsError(try result.get())
        assertNothingLeft()
    }

    // MARK: - real Apple files, when the environment names them

    func testRealAppleArchive() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["WALLSPAN_REAL_ARCHIVE"], let id = env["WALLSPAN_REAL_ARCHIVE_ID"],
              let size = env["WALLSPAN_REAL_ARCHIVE_SIZE"].flatMap(Int.init),
              let hex = env["WALLSPAN_REAL_ARCHIVE_SHA1"] else {
            throw XCTSkip("WALLSPAN_REAL_ARCHIVE is not set")
        }
        let digest = Data(stride(from: 0, to: hex.count, by: 2).compactMap {
            let start = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)
        })
        let target = folder.appendingPathComponent("\(id).heic")
        let pipeline = SystemDownloadPipeline(offer: SystemDownload.Offer(
            assetID: id, url: URL(string: "https://updates.cdn-apple.com/x.zip")!, size: size,
            sha1: digest, destination: target))
        try pipeline.begin()
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                try pipeline.append(chunk)
            }
            try pipeline.verifyAndInstall()
        } catch {
            pipeline.abort()
            throw error
        }
        XCTAssertNoThrow(try SystemDownload.validateHEIC(at: target))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["\(id).heic"])
    }

    func testRealCatalogueJoin() throws {
        let env = ProcessInfo.processInfo.environment
        guard let catalogue = env["WALLSPAN_REAL_CATALOGUE"], let list = env["WALLSPAN_SYSTEM_LIST"] else {
            throw XCTSkip("WALLSPAN_REAL_CATALOGUE or WALLSPAN_SYSTEM_LIST is not set")
        }
        let assets = SystemDownload.readCatalogue(at: URL(fileURLWithPath: catalogue))
        XCTAssertFalse(assets.isEmpty)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: list)))
        let payload = try XCTUnwrap((json as? [String: Any])?["systemWallpapers"])
        let wallpapers = try JSONDecoder().decode(
            [Contract.SystemWallpaper].self,
            from: JSONSerialization.data(withJSONObject: payload))

        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = wallpapers.filter { $0.downloadPath != nil }
        XCTAssertFalse(candidates.isEmpty)
        for wallpaper in candidates {
            let match = SystemDownload.match(wallpaper, catalogue: assets, home: home)
            XCTAssertNotNil(match, "no single catalogue asset for \(wallpaper.name)")
            XCTAssertEqual(match?.destination.path, wallpaper.downloadPath)
        }
    }
}

/// Answers every request itself, so no test reaches a network.
final class StubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var plan: ((StubProtocol) -> Void)?
    private static var seen: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    static func reset() {
        lock.lock(); plan = nil; seen = []; lock.unlock()
    }

    static func respond(status: Int, contentLength: Int?, chunks: [Data], finish: Bool = true) {
        set { stub in
            var headers: [String: String] = [:]
            if let contentLength { headers["Content-Length"] = "\(contentLength)" }
            let response = HTTPURLResponse(
                url: stub.request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: headers)!
            stub.client?.urlProtocol(stub, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { stub.client?.urlProtocol(stub, didLoad: chunk) }
            if finish { stub.client?.urlProtocolDidFinishLoading(stub) }
        }
    }

    static func redirect(to target: String) {
        set { stub in
            let response = HTTPURLResponse(
                url: stub.request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": target])!
            stub.client?.urlProtocol(
                stub, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        }
    }

    private static func set(_ plan: @escaping (StubProtocol) -> Void) {
        lock.lock(); seen = []; self.plan = plan; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request)
        let plan = Self.plan
        Self.lock.unlock()
        plan?(self)
    }

    override func stopLoading() {}
}
