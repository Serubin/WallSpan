// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Compression
import CryptoKit
import Foundation
import ImageIO

/// Everything about fetching a built-in wallpaper that needs no network and no AppKit:
/// Apple's catalogue, the offer rules, the zip reader and the HEIC check.
enum SystemDownload {
    static let host = "updates.cdn-apple.com"
    static let catalogueURL = URL(
        fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture/"
            + "com_apple_MobileAsset_DesktopPicture.xml")
    static let maxCatalogueBytes = 16 << 20
    static let maxArchiveBytes = 512 << 20
    static let maxPlistBytes = 1 << 20
    static let maxEntries = 16
    /// Dot-prefixed so the CLI, which looks up `<name>.heic` exactly, never reads one.
    static let tempMarker = ".wallspan-download-"

    struct Asset: Equatable {
        let id: String
        let url: URL
        let size: Int
        let sha1: Data
    }

    /// An asset matched to a picker entry, with where the verified file goes.
    struct Offer: Equatable {
        let assetID: String
        let url: URL
        let size: Int
        let sha1: Data
        let destination: URL

        var folder: URL { destination.deletingLastPathComponent() }
    }

    struct Failure: Error, LocalizedError, Equatable {
        let message: String
        let isCancel: Bool
        var errorDescription: String? { message }

        static let cancelled = Failure(message: "Download cancelled.", isCancel: true)
        static func refused(_ message: String) -> Failure { Failure(message: message, isCancel: false) }
    }

    // MARK: - what may be fetched

    /// https, Apple's CDN host, no credentials, default port. Used for the first request and
    /// for every redirect.
    static func isAllowedURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == host,
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return false }
        return true
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("..") && !name.hasPrefix(".")
            && !name.unicodeScalars.contains { $0.value < 0x20 }
    }

    // MARK: - catalogue

    /// Assets that are safe to offer, by `DesktopPictureID`. An ID listed twice is dropped
    /// whole, even when only one copy is valid.
    static func readCatalogue(at url: URL = catalogueURL) -> [String: Asset] {
        guard let data = readCapped(url, cap: maxCatalogueBytes),
              let root = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) as? [String: Any],
              let listed = root["Assets"] as? [Any] else { return [:] }
        let assets = listed.compactMap { $0 as? [String: Any] }

        var counts: [String: Int] = [:]
        for entry in assets {
            if let id = entry["DesktopPictureID"] as? String { counts[id, default: 0] += 1 }
        }
        var result: [String: Asset] = [:]
        for entry in assets {
            guard let asset = asset(from: entry), counts[asset.id] == 1 else { continue }
            result[asset.id] = asset
        }
        return result
    }

    private static func asset(from entry: [String: Any]) -> Asset? {
        guard let id = entry["DesktopPictureID"] as? String, isPlainName(id),
              let base = entry["__BaseURL"] as? String,
              let relative = entry["__RelativePath"] as? String,
              let size = integer(entry["_DownloadSize"]), (1...maxArchiveBytes).contains(size),
              let sha1 = entry["_Measurement"] as? Data, sha1.count == 20,
              entry["_MeasurementAlgorithm"] as? String == "SHA-1",
              let url = URL(string: base + relative), isAllowedURL(url) else { return nil }
        return Asset(id: id, url: url, size: size, sha1: sha1)
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number) else { return nil }
        return number.intValue
    }

    private static func readCapped(_ url: URL, cap: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: cap + 1), data.count <= cap else { return nil }
        return data
    }

    // MARK: - matching

    /// The file the CLI reported, if it is somewhere this app may write: absolute, already
    /// standardized, a plain `.heic` name, directly or deeper under Application Support.
    static func destination(from path: String, home: URL) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.standardizedFileURL.path == path,
              url.pathExtension == "heic", isPlainName(url.lastPathComponent) else { return nil }
        let support = home.appendingPathComponent("Library/Application Support")
            .standardizedFileURL.path
        guard url.deletingLastPathComponent().path.hasPrefix(support + "/") else { return nil }
        return url
    }

    /// Exact, case-sensitive match of the file stem against `DesktopPictureID`.
    static func offer(
        for wallpaper: Contract.SystemWallpaper, catalogue: [String: Asset], home: URL
    ) -> Offer? {
        guard !wallpaper.local, let match = match(wallpaper, catalogue: catalogue, home: home)
        else { return nil }
        return Offer(assetID: match.asset.id, url: match.asset.url, size: match.asset.size,
                     sha1: match.asset.sha1, destination: match.destination)
    }

    /// The join by itself, whether or not the wallpaper is downloaded.
    static func match(
        _ wallpaper: Contract.SystemWallpaper, catalogue: [String: Asset], home: URL
    ) -> (asset: Asset, destination: URL)? {
        guard let path = wallpaper.downloadPath, let destination = destination(from: path, home: home),
              let asset = catalogue[destination.deletingPathExtension().lastPathComponent]
        else { return nil }
        return (asset, destination)
    }

    // MARK: - folder

    private enum Kind { case missing, directory, other }

    private static func kind(_ url: URL) -> Kind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .missing }
        return info.st_mode & S_IFMT == S_IFDIR ? .directory : .other
    }

    /// Creates the folder (0700) if absent; refuses it or its parent being a link or a file.
    static func prepareFolder(_ folder: URL) throws {
        let parent = folder.deletingLastPathComponent()
        let refusal = Failure.refused(
            "The download folder \(folder.path) is not a plain folder, so nothing was saved.")
        guard kind(parent) != .other, kind(folder) != .other else { throw refusal }
        if kind(folder) == .missing {
            do {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            } catch {
                throw Failure.refused("Could not create \(folder.path): \(error.localizedDescription)")
            }
        }
        guard kind(parent) == .directory, kind(folder) == .directory else { throw refusal }
    }

    /// Removes crash leftovers: regular files only, never through a link.
    static func sweep(folder: URL) {
        guard kind(folder) == .directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return }
        for name in names where name.hasPrefix(".") && name.contains(tempMarker) {
            let path = folder.appendingPathComponent(name).path
            var info = stat()
            if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG { unlink(path) }
        }
    }

    // MARK: - hashing

    static func sha1(of url: URL, isCancelled: () -> Bool) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw Failure.refused("Could not read the download to check it.")
        }
        defer { try? handle.close() }
        var hash = Insecure.SHA1()
        while true {
            if isCancelled() { throw Failure.cancelled }
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch {
                throw Failure.refused("Could not read the download to check it.")
            }
            guard let chunk, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        return Data(hash.finalize())
    }

    // MARK: - zip

    struct ZipEntry: Equatable {
        let name: String
        let method: Int
        let crc: UInt32
        let size: Int
        let data: Range<Int>
    }

    private struct Bytes {
        let raw: UnsafeRawBufferPointer
        let broken = Failure.refused("The download is not a valid wallpaper archive.")

        func u16(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 2 <= raw.count else { throw broken }
            return Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
        }

        func u32(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 4 <= raw.count else { throw broken }
            return Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }

        func slice(_ offset: Int, _ count: Int) throws -> UnsafeRawBufferPointer {
            guard offset >= 0, count >= 0, offset + count <= raw.count else { throw broken }
            return UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + count)])
        }
    }

    /// Finds the two entries to read in an archive of exactly Apple's five-entry shape.
    /// Anything else is refused; no name from the archive is ever used as a path.
    static func parseArchive(
        _ raw: UnsafeRawBufferPointer, assetID: String
    ) throws -> (heic: ZipEntry, plist: ZipEntry) {
        let bytes = Bytes(raw: raw)
        let unexpected = Failure.refused(
            "The download has unexpected contents, so it was not used.")
        let unsupported = Failure.refused(
            "The download is a zip kind Wallspan does not accept (encrypted, zip64 or multi-disk).")
        guard raw.count >= 22 else { throw bytes.broken }

        var eocd = -1
        var at = raw.count - 22
        while at >= max(0, raw.count - 22 - 65535) {
            if try bytes.u32(at) == 0x06054b50 { eocd = at; break }
            at -= 1
        }
        guard eocd >= 0, try bytes.u16(eocd + 20) == raw.count - eocd - 22 else { throw bytes.broken }
        if eocd >= 20, try bytes.u32(eocd - 20) == 0x07064b50 { throw unsupported }

        let total = try bytes.u16(eocd + 10)
        let centralSize = try bytes.u32(eocd + 12)
        let centralOffset = try bytes.u32(eocd + 16)
        guard try bytes.u16(eocd + 4) == 0, try bytes.u16(eocd + 6) == 0,
              try bytes.u16(eocd + 8) == total, total != 0xFFFF,
              centralSize != 0xFFFF_FFFF, centralOffset != 0xFFFF_FFFF else { throw unsupported }
        guard total > 0, total <= maxEntries, centralOffset + centralSize == eocd
        else { throw bytes.broken }

        let wanted = "AssetData/\(assetID).heic"
        var seen = Set<String>()
        var heic: ZipEntry?
        var plist: ZipEntry?
        var offset = centralOffset
        for _ in 0..<total {
            guard offset + 46 <= eocd, try bytes.u32(offset) == 0x02014b50 else { throw bytes.broken }
            let flags = try bytes.u16(offset + 8)
            let method = try bytes.u16(offset + 10)
            let crc = try bytes.u32(offset + 16)
            let compressed = try bytes.u32(offset + 20)
            let size = try bytes.u32(offset + 24)
            let nameLength = try bytes.u16(offset + 28)
            let extraLength = try bytes.u16(offset + 30)
            let commentLength = try bytes.u16(offset + 32)
            let disk = try bytes.u16(offset + 34)
            let local = try bytes.u32(offset + 42)
            let next = offset + 46 + nameLength + extraLength + commentLength
            guard next <= eocd else { throw bytes.broken }

            if compressed == 0xFFFF_FFFF || size == 0xFFFF_FFFF || local == 0xFFFF_FFFF
                || disk != 0 { throw unsupported }
            // Bit 0 is encryption; only a data descriptor and UTF-8 names are tolerated.
            guard flags & ~0x0808 == 0, method == 0 || method == 8 else { throw unsupported }
            guard let name = String(
                bytes: try bytes.slice(offset + 46, nameLength), encoding: .utf8) else { throw unexpected }
            guard seen.insert(name).inserted else { throw unexpected }

            switch name {
            case "META-INF/", "AssetData/":
                guard size == 0 else { throw unexpected }
            case "META-INF/com.apple.ZipMetadata.plist":
                break
            case "Info.plist", wanted:
                let isPlist = name == "Info.plist"
                guard size >= 1, size <= (isPlist ? maxPlistBytes : maxArchiveBytes),
                      method == 8 || compressed == size else { throw unexpected }
                let range = try dataRange(
                    bytes, local: local, name: name, method: method, compressed: compressed,
                    limit: centralOffset)
                let entry = ZipEntry(name: name, method: method, crc: UInt32(crc), size: size,
                                     data: range)
                if isPlist { plist = entry } else { heic = entry }
            default:
                throw unexpected
            }
            offset = next
        }
        guard offset == eocd, let heic, let plist else { throw unexpected }
        return (heic, plist)
    }

    private static func dataRange(
        _ bytes: Bytes, local: Int, name: String, method: Int, compressed: Int, limit: Int
    ) throws -> Range<Int> {
        guard local + 30 <= limit, try bytes.u32(local) == 0x04034b50,
              try bytes.u16(local + 8) == method else { throw bytes.broken }
        let nameLength = try bytes.u16(local + 26)
        let extraLength = try bytes.u16(local + 28)
        guard nameLength == name.utf8.count,
              String(bytes: try bytes.slice(local + 30, nameLength), encoding: .utf8) == name
        else { throw bytes.broken }
        let start = local + 30 + nameLength + extraLength
        guard start + compressed <= limit else { throw bytes.broken }
        return start..<(start + compressed)
    }

    /// Streams one entry to `sink`, never past its declared size, then checks length and CRC.
    static func extract(
        _ entry: ZipEntry, from raw: UnsafeRawBufferPointer, isCancelled: () -> Bool,
        sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        let tooBig = Failure.refused("The download expands past its declared size, so it was not used.")
        let source = UnsafeRawBufferPointer(rebasing: raw[entry.data])
        var crc: UInt32 = 0xFFFF_FFFF
        var total = 0

        func emit(_ part: UnsafeRawBufferPointer) throws {
            total += part.count
            guard total <= entry.size else { throw tooBig }
            crc = crc32Update(crc, part)
            try sink(part)
        }

        let chunk = 1 << 20
        if entry.method == 0 {
            var offset = 0
            while offset < source.count {
                if isCancelled() { throw Failure.cancelled }
                let end = min(offset + chunk, source.count)
                try emit(UnsafeRawBufferPointer(rebasing: source[offset..<end]))
                offset = end
            }
        } else {
            guard let base = source.baseAddress else { throw tooBig }
            let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            let out = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
            defer { scratch.deallocate(); out.deallocate() }
            var stream = compression_stream(
                dst_ptr: scratch, dst_size: 0, src_ptr: UnsafePointer(scratch), src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else {
                throw Failure.refused("Could not unpack the download.")
            }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = source.count
            while true {
                if isCancelled() { throw Failure.cancelled }
                stream.dst_ptr = out
                stream.dst_size = chunk
                let consumedBefore = stream.src_size
                let status = compression_stream_process(
                    &stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.dst_size
                try emit(UnsafeRawBufferPointer(start: out, count: produced))
                if status == COMPRESSION_STATUS_END { break }
                // A pass that neither reads nor writes would repeat forever.
                guard status == COMPRESSION_STATUS_OK,
                      produced > 0 || stream.src_size < consumedBefore else {
                    throw Failure.refused("The download is damaged inside, so it was not used.")
                }
            }
        }
        guard total == entry.size, ~crc == entry.crc else {
            throw Failure.refused("The download is damaged inside, so it was not used.")
        }
    }

    /// `Info.plist` must name the asset it was matched to.
    static func checkInfoPlist(_ data: Data, assetID: String) throws {
        guard let root = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) as? [String: Any],
              let properties = root["MobileAssetProperties"] as? [String: Any],
              properties["DesktopPictureID"] as? String == assetID else {
            throw Failure.refused("The download is for a different wallpaper, so it was not used.")
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32Update(_ crc: UInt32, _ bytes: UnsafeRawBufferPointer) -> UInt32 {
        var value = crc
        for byte in bytes { value = crcTable[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        return value
    }

    // MARK: - HEIC

    /// Box framing, then ImageIO's own idea of the type. Headers only, no full decode.
    static func validateHEIC(at url: URL) throws {
        guard isCompleteHEIC(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.heic",
              CGImageSourceGetCount(source) >= 1,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else {
            throw Failure.refused("The download is not a complete HEIC image, so it was not used.")
        }
    }

    private static let maxBoxes = 64
    private static let heifBrands: Set<String> = ["heic", "heix", "mif1"]

    /// `ftyp` first with a HEIF brand, boxes tiling the file, one `meta`, a non-empty `mdat`.
    static func isCompleteHEIC(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            let length = try handle.seekToEnd()
            var offset: UInt64 = 0
            var count = 0, metas = 0, mdats = 0
            while offset < length {
                count += 1
                let remaining = length - offset
                guard count <= maxBoxes, remaining >= 8 else { return false }
                try handle.seek(toOffset: offset)
                guard let head = try handle.read(upToCount: 16), head.count >= 8 else { return false }
                let bytes = [UInt8](head)
                var size = bigEndian(bytes, 0, 4)
                var headerLength: UInt64 = 8
                if size == 1 {
                    guard bytes.count == 16 else { return false }
                    size = bigEndian(bytes, 8, 8)
                    headerLength = 16
                }
                guard size >= headerLength, size <= remaining else { return false }
                let type = String(decoding: bytes[4..<8], as: UTF8.self)
                guard count > 1 || type == "ftyp" else { return false }
                switch type {
                case "ftyp":
                    guard count == 1, size <= 4096,
                          try hasHEIFBrand(handle, at: offset + headerLength, end: offset + size)
                    else { return false }
                case "meta": metas += 1
                case "mdat": if size > headerLength { mdats += 1 }
                default: break
                }
                offset += size
            }
            return metas == 1 && mdats >= 1
        } catch {
            return false
        }
    }

    private static func bigEndian(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
        bytes[at..<(at + count)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The major brand, then the compatible brands after the 4-byte minor version.
    private static func hasHEIFBrand(_ handle: FileHandle, at start: UInt64, end: UInt64) throws -> Bool {
        guard end - start >= 8 else { return false }
        try handle.seek(toOffset: start)
        guard let data = try handle.read(upToCount: Int(end - start)), UInt64(data.count) == end - start
        else { return false }
        let bytes = [UInt8](data)
        var brands = [String(decoding: bytes[0..<4], as: UTF8.self)]
        var index = 8
        while index + 4 <= bytes.count {
            brands.append(String(decoding: bytes[index..<(index + 4)], as: UTF8.self))
            index += 4
        }
        return brands.contains { heifBrands.contains($0) }
    }
}
