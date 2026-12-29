// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import Combine
import XCTest
@testable import WallspanApp

/// A stand-in `wallspan` whose `status` and `agent` replies come from files the test
/// rewrites, driving a real `WallpaperLibrary`. It logs every call, so a test never reaches the
/// installed CLI, its agent or this machine's wallpaper.
final class ApplyingFixture {
    static let names = ["Sonoma", "Dunes", "Moss"]
    /// Short enough for a test, long enough that a poll lands between the steps.
    static let timing = WallpaperLibrary.Timing(
        pollSeconds: 1.0, drawingCapSeconds: 2.5, pollInterval: 0.05, announceDelay: 0.25)

    let directory: URL
    let script: URL
    let library: WallpaperLibrary
    private let queue = DispatchQueue(label: "applying-fixture")

    /// What the window held after each change, in order.
    struct Snapshot: Equatable {
        var applying: WallpaperChoice.Applying?
        var onScreenID: String?
        var notice: WallpaperLibrary.Notice?
    }

    private(set) var snapshots: [Snapshot] = []
    private(set) var announcements: [String] = []
    private var watch: AnyCancellable?

    init(timing: WallpaperLibrary.Timing = ApplyingFixture.timing) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-applying-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("wallspan")
        library = WallpaperLibrary(queue: queue, timing: timing)

        let body = """
        #!/bin/sh
        D='\(directory.path)'
        printf '%s\\n' "$*" >> "$D/calls"
        if [ -f "$D/fail" ] && [ "$1 $2" = "$(cat "$D/fail")" ]; then
          printf '%s\\n' '{"schema":1,"error":{"code":"boom","message":"The stub failed this."}}'
          exit 1
        fi
        case "$1" in
          status) cat "$D/status.json" ;;
          system) cat "$D/system.json" ;;
          folder) cat "$D/folder.json" ;;
          agent) if [ "$2" = status ]; then cat "$D/agent.json"; else printf '%s\\n' '{"schema":1}'; fi ;;
          select) if [ "$2" = show ]; then cat "$D/selection.json"; else printf '%s\\n' '{"schema":1}'; fi ;;
          config) if [ "$2" = show ]; then cat "$D/config.json"; else printf '%s\\n' '{"schema":1}'; fi ;;
          *) printf '%s\\n' '{"schema":1}' ;;
        esac
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let wallpapers = Self.names.map { name in
            #"{"name":"\#(name)","kind":"static","local":true,"path":"\#(path(name))","source":"bundled"}"#
        }
        try write("system.json", #"{"schema":1,"systemWallpapers":[\#(wallpapers.joined(separator: ","))]}"#)
        try write("folder.json", #"{"schema":1,"folder":{"directory":"\#(directory.path)","images":[]}}"#)
        let entries = Self.names.map { #"{"kind":"system","name":"\#($0)"}"# }
        try write("selection.json", #"""
            {"schema":1,"selection":{"active":true,"entries":[\#(entries.joined(separator: ","))],\#
            "includeFolder":false}}
            """#)
        try write("config.json", #"{"schema":1,"config":{"intervalSeconds":900}}"#)
        try setAgent(loaded: true)
        try setStatus(showing: "system:Sonoma")
        for (index, name) in Self.names.enumerated() { try Self.picture(index).write(to: url(name)) }

        let version = try JSONDecoder().decode(
            Contract.Version.self,
            from: Data(#"{"version":"1","schema":1,"commands":["show","select","system","folder"]}"#.utf8))
        library.resolutionChanged(BinaryResolver.Resolution(
            runner: CLIRunner(binary: script), source: .path, version: version, rejected: []))
        library.onAnnounce = { [weak self] in self?.announcements.append($0) }
        watch = library.objectWillChange.sink { [weak self] _ in
            // After the change has landed: the whole main-thread turn, not half of it.
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshots.append(Snapshot(
                    applying: self.library.applying, onScreenID: self.library.onScreenID,
                    notice: self.library.notice))
            }
        }
    }

    func remove() {
        watch = nil
        library.onAnnounce = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - the stub's replies

    private func write(_ file: String, _ text: String) throws {
        let target = directory.appendingPathComponent(file)
        let temporary = directory.appendingPathComponent("\(file).tmp")
        try text.write(to: temporary, atomically: false, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
    }

    func url(_ name: String) -> URL { directory.appendingPathComponent("\(name).png") }
    func path(_ name: String) -> String { url(name).path }

    func setStatus(
        showing: String? = nil, drawing: String? = nil, currentImage: String? = nil,
        skipped: [(entry: String, problem: String)] = [], lastError: String? = nil,
        running: Bool = true
    ) throws {
        var fields = [#""running":\#(running)"#, #""paused":false"#, #""intervalSeconds":900"#]
        if let showing { fields.append(#""showing":"\#(showing)""#) }
        if let drawing { fields.append(#""drawing":"\#(drawing)""#) }
        if let currentImage { fields.append(#""currentImage":"\#(currentImage)""#) }
        if let lastError { fields.append(#""lastError":"\#(lastError)""#) }
        let refused = skipped.map { #"{"entry":"\#($0.entry)","problem":"\#($0.problem)"}"# }
        fields.append(#""skipped":[\#(refused.joined(separator: ","))]"#)
        try write("status.json", #"{"schema":1,"status":{\#(fields.joined(separator: ","))}}"#)
    }

    func setAgent(loaded: Bool) throws {
        try write("agent.json", #"""
            {"schema":1,"agent":{"label":"x","loaded":\#(loaded),"program":"\#(script.path)",\#
            "programExists":true}}
            """#)
    }

    /// The next call that starts with these two words exits non-zero; nil stops it.
    func fail(_ command: String?) throws {
        let file = directory.appendingPathComponent("fail")
        if let command { try command.write(to: file, atomically: true, encoding: .utf8) } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// What the controller's refresh does: read `status` and `agent` and hand them over.
    func publish() throws {
        let runner = CLIRunner(binary: script)
        library.update(status: try runner.status(), agent: try runner.agent(), layout: nil)
    }

    // MARK: - driving it

    var calls: [String] {
        ((try? String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Opens the window's side of the library and waits for the tiles.
    func open() throws {
        try publish()
        library.windowDidOpen()
        XCTAssertTrue(CalibrationFixtures.wait { library.didLoad && library.tiles.count == 3 },
                      "the tiles never loaded")
        XCTAssertTrue(CalibrationFixtures.wait { library.selection != nil }, "no selection")
    }

    func tile(_ name: String) -> WallpaperChoice.Tile {
        library.tiles.first { $0.name == name }!
    }

    /// Waits until the action's CLI steps are done.
    func settle() {
        XCTAssertTrue(CalibrationFixtures.wait { !library.busy }, "the action never finished")
    }

    /// Everything the stub was asked that a test did not expect.
    func unexpectedCalls() -> [String] {
        let allowed = ["status", "agent status", "system list", "folder list", "select show",
                       "config show", "show ", "select set", "next", "agent install",
                       "agent uninstall", "resume", "pause", "config set"]
        return calls.filter { call in !allowed.contains { call.hasPrefix($0) } }
    }

    /// Hues kept clear of the accent colour, so a ring or a pill is never taken for a picture.
    static let hues: [CGFloat] = [0.07, 0.88, 0.42]

    /// A soft gradient of one hue, so each picture reads as itself in a render.
    static func picture(_ index: Int) -> Data {
        let base = NSColor(hue: hues[index % 3], saturation: 0.75, brightness: 0.9, alpha: 1)
        let size = NSSize(width: 640, height: 400)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: [base, base.blended(withFraction: 0.25, of: .white)!])!
            .draw(from: .zero, to: NSPoint(x: size.width, y: size.height), options: [])
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
    }
}

/// A picture of the window, read back by colour: the fixture's pictures each have a hue of
/// their own, which finds a tile without an accessibility client.
struct WindowShot {
    let rep: NSBitmapImageRep
    /// Pixels per point.
    let scale: CGFloat

    static func take(_ window: NSWindow) -> WindowShot? {
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return WindowShot(rep: rep, scale: CGFloat(rep.pixelsWide) / view.bounds.width)
    }

    private func rgb(_ x: Int, _ y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        guard let data = rep.bitmapData, rep.bitsPerSample == 8, rep.samplesPerPixel >= 3 else {
            return nil
        }
        let offset = y * rep.bytesPerRow + x * rep.samplesPerPixel
        return (CGFloat(data[offset]) / 255, CGFloat(data[offset + 1]) / 255,
                CGFloat(data[offset + 2]) / 255)
    }

    private func hue(_ x: Int, _ y: Int) -> CGFloat? {
        guard let c = rgb(x, y) else { return nil }
        let top = max(c.r, c.g, c.b), bottom = min(c.r, c.g, c.b)
        guard top > 0.3, top - bottom > 0.25 * top else { return nil }
        let d = top - bottom
        var h: CGFloat
        if top == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
        else if top == c.g { h = (c.b - c.r) / d + 2 } else { h = (c.r - c.g) / d + 4 }
        h /= 6
        return h < 0 ? h + 1 : h
    }

    /// The box, in points from the top left, of the pixels near `hue` that lie between `top` and `bottom`; nil
    /// when there are too few to be a picture.
    func bounds(
        ofHue target: CGFloat, below top: CGFloat = 0, above bottom: CGFloat = .infinity,
        tolerance: CGFloat = 0.03
    ) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, hits = 0
        for y in stride(from: Int(top * scale), to: min(rep.pixelsHigh, Int(min(bottom, 1e6) * scale)), by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let h = hue(x, y) else { continue }
                let distance = min(abs(h - target), 1 - abs(h - target))
                guard distance <= tolerance else { continue }
                hits += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard hits > 400 else { return nil }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX + 2) / scale, height: CGFloat(maxY - minY + 2) / scale)
    }

    /// The mean of red, green and blue over `rect`, in points from the top left.
    func brightness(in rect: CGRect) -> CGFloat {
        var total: CGFloat = 0, count: CGFloat = 0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 2) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 2) {
                guard let c = rgb(x, y) else { continue }
                total += (c.r + c.g + c.b) / 3
                count += 1
            }
        }
        return count == 0 ? 0 : total / count
    }
}
