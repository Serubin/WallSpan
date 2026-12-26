// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import Darwin
import ImageIO

/// What the parent sends a render child on stdin: everything needed to render one display's
/// HEIC, and enough to notice the source or destination is not what the parent meant.
public struct DynamicRenderJob: Codable {
    struct Entry: Codable {
        let display: DisplayInfo
        let placement: Placement
    }

    var source: String
    var sourceSize: Int
    var sourceMTime: Double
    var frameCount: Int
    /// Binary plist of the `Info` tags, base64; the child compares it with what it detects.
    var tags: String
    var entries: [Entry]
    var displayUUID: String
    var decodeTarget: CGSize
    var destination: String

    public init(
        source: URL, info: DynamicWallpaper.Info, layout: PhysicalLayout, displayUUID: String,
        decodeTarget: CGSize, destination: URL
    ) throws {
        let stat = try DynamicWallpaper.sourceStat(source)
        self.source = source.path
        sourceSize = stat.size
        sourceMTime = stat.mtime
        frameCount = info.frameCount
        tags = try DynamicRenderJob.tagPlist(info).base64EncodedString()
        entries = layout.entries.map { Entry(display: $0.display, placement: $0.placement) }
        self.displayUUID = displayUUID
        self.decodeTarget = decodeTarget
        self.destination = destination.path
    }

    static func tagPlist(_ info: DynamicWallpaper.Info) throws -> Data {
        var dict: [String: Any] = [:]
        for t in info.tags { dict[t.name] = t.value }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    /// The destination must be a new or existing regular `.heic` file inside the render
    /// directory; anything else is a job the parent did not write.
    func validateDestination(renderDirectory: URL = StateStore.renderDirectory) throws {
        let dest = URL(fileURLWithPath: destination)
        let root = renderDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let parent = dest.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var isLink = false
        if let type = try? FileManager.default.attributesOfItem(atPath: dest.path)[.type] as? FileAttributeType {
            isLink = type == .typeSymbolicLink
        }
        guard parent.hasPrefix(root), dest.pathExtension == "heic", !isLink else {
            throw WallpaperError.renderFailed("refusing to write outside the render directory: \(destination)")
        }
    }

    /// Re-checks everything the parent claimed, then renders. Runs in the child.
    func run(renderDirectory: URL = StateStore.renderDirectory) throws -> Int {
        try validateDestination(renderDirectory: renderDirectory)
        let url = URL(fileURLWithPath: source)
        let (size, mtime) = try DynamicWallpaper.sourceStat(url)
        guard size == sourceSize, abs(mtime - sourceMTime) < 0.001 else {
            throw WallpaperError.renderFailed("\(url.lastPathComponent) changed since the render was requested")
        }
        guard let info = try DynamicWallpaper.detect(url), info.frameCount == frameCount else {
            throw WallpaperError.unsupported("\(url.lastPathComponent) is not the dynamic wallpaper that was requested")
        }
        guard let sent = Data(base64Encoded: tags),
              let sentTags = try? PropertyListSerialization.propertyList(from: sent, format: nil) as? NSDictionary,
              sentTags.isEqual(to: try PropertyListSerialization.propertyList(
                  from: DynamicRenderJob.tagPlist(info), format: nil) as? NSDictionary ?? [:])
        else {
            throw WallpaperError.renderFailed("\(url.lastPathComponent) tags differ from the request")
        }
        let layout = try PhysicalLayout(entries: entries.map { ($0.display, $0.placement) })
        guard let entry = layout.entries.first(where: { $0.placement.uuid == displayUUID }) else {
            throw WallpaperError.renderFailed("display \(displayUUID) is not in the layout")
        }
        let estimate = try DynamicWallpaper.checkMemory(
            source: url, info: info, layout: layout, decodeTarget: decodeTarget)
        try DynamicWallpaper.render(
            source: url, info: info, layout: layout, entry: entry, covering: decodeTarget,
            to: URL(fileURLWithPath: destination))
        return estimate
    }
}

/// The one line a render child prints: its own peak memory, or the error that stopped it.
public struct DynamicRenderReport: Codable {
    public var peakRSS: Int?
    public var peakFootprint: Int?
    public var estimate: Int?
    public var error: JSONOutput.ErrorPayload?

    public init(
        peakRSS: Int? = nil, peakFootprint: Int? = nil, estimate: Int? = nil,
        error: JSONOutput.ErrorPayload? = nil
    ) {
        self.peakRSS = peakRSS; self.peakFootprint = peakFootprint
        self.estimate = estimate; self.error = error
    }

    public var line: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? String(decoding: enc.encode(self), as: UTF8.self)) ?? "{}"
    }
}

extension DynamicWallpaper {
    /// Peak resident set and peak physical footprint of this process, in bytes.
    public static func peakMemory() -> (rss: Int, footprint: Int) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return (Int(usage.ru_maxrss), Int(info.ledger_phys_footprint_peak))
    }

    /// The child side of `renderInChild`: decodes one job from `input`, renders it, and
    /// reports this process's peak memory. Throws on any failure; the caller prints it.
    public static func runRenderJob(_ input: Data) throws -> DynamicRenderReport {
        let job: DynamicRenderJob
        do { job = try JSONDecoder().decode(DynamicRenderJob.self, from: input) } catch {
            throw WallpaperError.renderFailed("unreadable render job: \(error)")
        }
        let estimate = try job.run()
        let peak = peakMemory()
        return DynamicRenderReport(peakRSS: peak.rss, peakFootprint: peak.footprint, estimate: estimate)
    }

    /// Renders one display's HEIC in a short-lived copy of this executable, so the
    /// encoder's memory, and what it leaves behind, goes away with the child.
    public static func renderInChild(
        source: URL, info: Info, layout: PhysicalLayout,
        entry: (display: DisplayInfo, placement: Placement),
        covering target: CGSize, to dest: URL, timeout: TimeInterval = 300
    ) throws -> DynamicRenderReport {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw WallpaperError.renderFailed("cannot locate the wallspan executable")
        }
        let job = try DynamicRenderJob(
            source: source, info: info, layout: layout, displayUUID: entry.placement.uuid,
            decodeTarget: target, destination: dest)
        return try runChild(exe, input: JSONEncoder().encode(job), dest: dest, timeout: timeout)
    }

    /// Runs one render child on `input`; every way it can fail becomes a `WallpaperError`.
    static func runChild(
        _ exe: URL, input: Data, dest: URL, timeout: TimeInterval
    ) throws -> DynamicRenderReport {
        let process = Process()
        process.executableURL = exe
        process.arguments = ["_render-dynamic"]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        var out = Data(), err = Data()
        let readers = DispatchGroup()
        for (pipe, assign) in [(stdout, { out = $0 }), (stderr, { err = $0 })]
            as [(Pipe, (Data) -> Void)] {
            readers.enter()
            DispatchQueue.global().async {
                assign(pipe.fileHandleForReading.readDataToEndOfFile())
                readers.leave()
            }
        }
        // A child that has already exited must fail this write with EPIPE, not kill the parent.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        readers.wait()

        let report = String(decoding: out, as: UTF8.self)
            .split(separator: "\n").last
            .flatMap { try? JSONDecoder().decode(DynamicRenderReport.self, from: Data($0.utf8)) }
        if !timedOut, process.terminationStatus == 0, let report, report.error == nil { return report }

        sweepTemporaries(beside: dest)
        if timedOut {
            throw WallpaperError.renderFailed("render of \(dest.lastPathComponent) timed out after \(Int(timeout)) s")
        }
        if let e = report?.error {
            throw e.code == .unsupportedWallpaper
                ? WallpaperError.unsupported(e.message) : WallpaperError.renderFailed(e.message)
        }
        let how = process.terminationReason == .uncaughtSignal
            ? "was killed by signal \(process.terminationStatus)" : "exited with status \(process.terminationStatus)"
        let tail = String(decoding: err.suffix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw WallpaperError.renderFailed(
            "render of \(dest.lastPathComponent) \(how)" + (tail.isEmpty ? "" : ": \(tail)"))
    }

    /// A killed child cannot run the atomic writer's cleanup.
    private static func sweepTemporaries(beside dest: URL) {
        let dir = dest.deletingLastPathComponent()
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where f.hasPrefix("." + dest.lastPathComponent) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }
}
