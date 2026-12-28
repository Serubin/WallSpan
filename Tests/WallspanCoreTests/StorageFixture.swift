// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

/// A support directory, macOS's download folder and a wallpaper store, all in one temp tree,
/// so no storage test can reach the real ones.
final class StorageFixture {
    let root: URL
    var support: URL { root.appendingPathComponent("support", isDirectory: true) }
    var rendered: URL { support.appendingPathComponent("rendered", isDirectory: true) }
    var downloads: URL { support.appendingPathComponent("system-wallpapers", isDirectory: true) }
    var apple: URL { root.appendingPathComponent("apple", isDirectory: true) }
    var pictures: URL { root.appendingPathComponent("pictures", isDirectory: true) }
    var store: URL { root.appendingPathComponent("Index.plist") }
    var selectionURL: URL { support.appendingPathComponent("selection.json") }
    var live = StorageLive()
    let old = Date(timeIntervalSince1970: 1_577_836_800)

    init() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("StorageFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        for dir in [rendered, downloads, apple, pictures] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func context(now: Date = Date(), lockWait: TimeInterval = 0.2) -> StorageContext {
        let captured = live
        return StorageContext(
            supportDirectory: support, appleDownloads: apple, desktopPictures: pictures,
            wallpaperStore: store, live: { captured }, now: now, lockWait: lockWait)
    }

    /// A render key lookalike: 64 lowercase hex digits.
    func key(_ n: Int) -> String { String(format: "%064x", n) }

    func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    @discardableResult
    func makeSet(_ name: String, bytes: Int = 100, mtime: Date? = nil) throws -> URL {
        let dir = rendered.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: dir.appendingPathComponent("screen_x.png"))
        try FileManager.default.setAttributes(
            [.modificationDate: mtime ?? old], ofItemAtPath: dir.path)
        return dir
    }

    /// A store whose one choice carries `configuration`, as macOS writes it.
    func writeStore(configuration: Any?, extra: [String: Any] = [:]) throws {
        var choice: [String: Any] = ["Provider": "com.apple.wallpaper.choice.image", "Files": [Any]()]
        if let configuration { choice["Configuration"] = configuration }
        let content: [String: Any] = ["Choices": [choice], "Shuffle": "$null"]
        let display: [String: Any] = ["Type": "individual", "Desktop": ["Content": content]]
        var root: [String: Any] = ["Displays": ["UUID-1": display]]
        for (k, v) in extra { root[k] = v }
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
            .write(to: store)
    }

    /// The `Configuration` blob macOS keeps per choice: a binary plist holding the image URL.
    func configuration(pointingAt key: String) throws -> Data {
        let url = "file://\(rendered.path)/\(key)/screen_x.png"
        return try PropertyListSerialization.data(
            fromPropertyList: ["type": "imageFile", "url": ["relative": url]],
            format: .binary, options: 0)
    }

    // MARK: - downloads

    private func box(_ type: String, _ payload: [UInt8] = [0, 0, 0, 0]) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        return withUnsafeBytes(of: size.bigEndian, Array.init) + Array(type.utf8) + payload
    }

    /// Box framing `isCompleteHEIC` accepts; the image itself is never decoded.
    var heic: Data {
        Data(box("ftyp", Array("heic".utf8) + [0, 0, 0, 0] + Array("mif1".utf8))
            + box("meta") + box("mdat", [UInt8](repeating: 7, count: 2000)))
    }

    /// A `.madesktop` descriptor in the fake Desktop Pictures, naming asset `assetID`.
    func descriptor(_ name: String, assetID: String) throws {
        let plist: [String: Any] = ["mobileAssetID": assetID, "isDynamic": false, "isSolar": false]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: pictures.appendingPathComponent("\(name).madesktop"))
    }

    @discardableResult
    func download(_ name: String, assetID: String, in folder: URL? = nil) throws -> URL {
        try descriptor(name, assetID: assetID)
        let dir = folder ?? downloads
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(assetID).heic")
        try heic.write(to: url)
        return url
    }

    func saveSelection(_ selection: Selection) throws {
        try SelectionStore.encode(selection).write(to: selectionURL, options: .atomic)
    }

    func loadSelection() throws -> Selection {
        try SelectionStore.load(from: selectionURL).get()
    }

    /// A two-display layout built from literals.
    func layout() throws -> PhysicalLayout {
        func entry(_ id: CGDirectDisplayID, _ x: CGFloat, w: CGFloat)
            -> (display: DisplayInfo, placement: Placement)
        {
            (DisplayInfo(id: id, name: "D\(id)", frame: CGRect(x: x, y: 0, width: w, height: 30), scale: 1),
             Placement(uuid: "uuid-\(id)", name: "D\(id)",
                       originMM: CGPoint(x: x, y: 0), sizeMM: CGSize(width: w, height: 30)))
        }
        return try PhysicalLayout(entries: [entry(1, 0, w: 40), entry(2, 40, w: 50)])
    }
}
