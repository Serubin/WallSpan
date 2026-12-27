// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import Darwin
import ImageIO
import MachO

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
    /// `BuildIdentity.current` of the parent; a child of another build refuses the job.
    var build: String?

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
        build = BuildIdentity.current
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
        ParentWatch.setDestination(URL(fileURLWithPath: destination))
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
    /// The child's `BuildIdentity.current`, so the parent can tell an older or newer child.
    public var build: String?

    public init(
        peakRSS: Int? = nil, peakFootprint: Int? = nil, estimate: Int? = nil,
        error: JSONOutput.ErrorPayload? = nil, build: String? = BuildIdentity.current
    ) {
        self.peakRSS = peakRSS; self.peakFootprint = peakFootprint
        self.estimate = estimate; self.error = error; self.build = build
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
        struct BuildOnly: Decodable { let build: String? }
        let sent: BuildOnly
        do { sent = try JSONDecoder().decode(BuildOnly.self, from: input) } catch {
            throw WallpaperError.renderFailed("unreadable render job: \(error)")
        }
        guard let mine = BuildIdentity.current, sent.build == mine else {
            let why = WallpaperError.binaryReplaced(
                "this render process is a different build of wallspan than the one that asked for it")
            FileHandle.standardError.write(Data("\(why)\n".utf8))
            throw why
        }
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
        covering target: CGSize, to dest: URL, timeout: TimeInterval = 300,
        cancellation: RenderCancellation? = nil
    ) throws -> DynamicRenderReport {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw WallpaperError.renderFailed("cannot locate the wallspan executable")
        }
        let job = try DynamicRenderJob(
            source: source, info: info, layout: layout, displayUUID: entry.placement.uuid,
            decodeTarget: target, destination: dest)
        return try runChild(
            exe, input: JSONEncoder().encode(job), dest: dest, timeout: timeout,
            cancellation: cancellation)
    }

    /// Runs one render child on `input`; every way it can fail becomes a `WallpaperError`.
    /// `expectedBuild` is what a decoded report must name; tests pass their own.
    static func runChild(
        _ exe: URL, input: Data, dest: URL, timeout: TimeInterval,
        cancellation: RenderCancellation? = nil, expectedBuild: String? = BuildIdentity.current
    ) throws -> DynamicRenderReport {
        try cancellation?.check()
        let process = Process()
        process.executableURL = exe
        process.arguments = ["_render-dynamic"]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            guard try RenderChildren.launch(process, dest: dest, cancellation: cancellation) else {
                throw WallpaperError.cancelled
            }
        } catch let e as WallpaperError {
            throw e
        } catch {
            // Foundation reports a missing and a non-executable file alike, with no POSIX error.
            if !FileManager.default.isExecutableFile(atPath: exe.path) {
                throw WallpaperError.binaryReplaced(
                    "the wallspan executable at \(exe.path) is gone or was replaced; run it again")
            }
            throw error
        }
        defer { RenderChildren.release(process, cancellation: cancellation) }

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

        // Polled in short slices so a cancel starts the SIGKILL grace at once, not after `timeout`.
        var timedOut = false
        var killAt: Date?
        let deadline = Date().addingTimeInterval(timeout)
        while exited.wait(timeout: .now() + 0.05) == .timedOut {
            let now = Date()
            if !timedOut, now >= deadline {
                timedOut = true
                process.terminate()
            }
            if killAt == nil {
                if let at = cancellation?.cancelledAt { killAt = at.addingTimeInterval(5) }
                else if timedOut { killAt = now.addingTimeInterval(5) }
            }
            if let k = killAt, now >= k {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                killAt = .distantFuture
            }
        }
        readers.wait()

        let report = String(decoding: out, as: UTF8.self)
            .split(separator: "\n").last
            .flatMap { try? JSONDecoder().decode(DynamicRenderReport.self, from: Data($0.utf8)) }
        // Before the success return: a report from another build is never a result.
        let otherBuild = report.map { expectedBuild == nil || $0.build != expectedBuild } ?? false
        if !otherBuild, !timedOut, process.terminationStatus == 0, let report, report.error == nil {
            return report
        }

        // Removes a file the other build wrote too, which a later run would take as a cache hit.
        if otherBuild { try? FileManager.default.removeItem(at: dest) }
        sweepTemporaries(beside: dest)
        try cancellation?.check()
        if timedOut {
            throw WallpaperError.renderFailed("render of \(dest.lastPathComponent) timed out after \(Int(timeout)) s")
        }
        if otherBuild {
            throw WallpaperError.binaryReplaced(
                "wallspan was replaced by a different build while it ran; run it again")
        }
        if let e = report?.error {
            if e.code == .binaryReplaced { throw WallpaperError.binaryReplaced(e.message) }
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

    /// A killed child cannot run the atomic writer's cleanup; ImageIO's own sibling is `..name…`.
    static func sweepTemporaries(beside dest: URL) {
        let dir = dest.deletingLastPathComponent()
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where f.hasPrefix("." + dest.lastPathComponent) || f.hasPrefix(".." + dest.lastPathComponent) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }
}

/// The Mach-O `LC_UUID` of the running main image: it names the code that is executing,
/// whatever file now sits at the path.
public enum BuildIdentity {
    public static let current: String? = {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var cmd = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let lc = cmd.load(as: load_command.self)
            if lc.cmd == UInt32(LC_UUID) {
                let uuid = cmd.load(as: uuid_command.self).uuid
                return UUID(uuid: uuid).uuidString
            }
            cmd = cmd.advanced(by: Int(lc.cmdsize))
        }
        return nil
    }()
}

/// Lets a render child end itself when its parent dies, since nothing else will.
public enum ParentWatch {
    private static let lock = NSLock()
    private static var destination: URL?
    private static var source: DispatchSourceProcess?

    /// Recorded once the job's destination has been validated.
    static func setDestination(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        destination = url
    }

    /// Arms a watch on the parent; on its exit, removes this child's temporaries and exits.
    public static func start() {
        let parent = getppid()
        let gone = {
            lock.lock()
            let dest = destination
            lock.unlock()
            if let dest { DynamicWallpaper.sweepTemporaries(beside: dest) }
            _exit(1)
        }
        let watch = DispatchSource.makeProcessSource(
            identifier: parent, eventMask: .exit, queue: .global())
        watch.setEventHandler(handler: gone)
        watch.resume()
        lock.lock(); source = watch; lock.unlock()
        // The parent may have exited before the source was armed.
        if parent == 1 || getppid() != parent { gone() }
    }
}

/// Every render child in the process, whoever started it, so a stop signal reaches all of them.
enum RenderChildren {
    /// Guards `live` and `stopping`, and is held while a child is spawned and registered.
    private static let lock = NSLock()
    private static var live: [(process: Process, dest: URL)] = []
    private static var stopping = false

    static var isStopping: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopping
    }

    /// Starts `process` and registers it in one step, unless stopping or cancelled; false
    /// means it was not started.
    static func launch(_ process: Process, dest: URL, cancellation: RenderCancellation?) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !stopping else { return false }
        if let cancellation {
            guard try cancellation.start(process) else { return false }
        } else {
            try process.run()
        }
        live.append((process, dest))
        return true
    }

    static func release(_ process: Process, cancellation: RenderCancellation?) {
        lock.lock(); defer { lock.unlock() }
        cancellation?.detach()
        live.removeAll { $0.process === process }
    }

    static func killAll() {
        lock.lock()
        stopping = true
        let children = live
        for c in children where c.process.isRunning { kill(c.process.processIdentifier, SIGKILL) }
        lock.unlock()

        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, children.contains(where: { $0.process.isRunning }) {
            usleep(10_000)
        }
        for c in children where !c.process.isRunning { DynamicWallpaper.sweepTemporaries(beside: c.dest) }
    }

    static func resetForTests() {
        lock.lock(); defer { lock.unlock() }
        stopping = false
    }
}

/// Cancels one render: a flag the render polls, and the child it is waiting on.
public final class RenderCancellation {
    private let lock = NSLock()
    private var cancelTime: Date?
    private var child: Process?

    public init() {}

    public var isCancelled: Bool { cancelledAt != nil }

    var cancelledAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return cancelTime
    }

    /// Sets the flag and sends SIGTERM to the child. Never waits; the SIGKILL grace is
    /// run by `runChild` on the render queue.
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard cancelTime == nil else { return }
        cancelTime = Date()
        if let child, child.isRunning { kill(child.processIdentifier, SIGTERM) }
    }

    public func check() throws {
        if isCancelled { throw WallpaperError.cancelled }
    }

    /// Runs `process` unless cancelled; called with the registry lock held.
    func start(_ process: Process) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard cancelTime == nil else { return false }
        try process.run()
        child = process
        return true
    }

    func detach() {
        lock.lock(); defer { lock.unlock() }
        child = nil
    }

    /// True once `killAllChildren` has run: nothing launches and no render result is used.
    public static var isStopping: Bool { RenderChildren.isStopping }

    /// SIGKILLs every render child still running, sweeps what they left, and refuses every
    /// later launch. For the stop-signal handler.
    public static func killAllChildren() { RenderChildren.killAll() }

    static func resetStoppingForTests() { RenderChildren.resetForTests() }
}
