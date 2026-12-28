// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Runs `wallspan` and decodes its `--json` output — the app's whole model layer. Anything
/// that cannot be expressed as a subcommand belongs in the CLI, not here.
struct CLIRunner {
    let binary: URL

    enum RunError: Error, LocalizedError {
        case launchFailed(String)
        case timedOut
        case unparseable(String)
        case incompatible(schema: Int)

        var errorDescription: String? {
            switch self {
            case .launchFailed(let why): return "could not run wallspan: \(why)"
            case .timedOut: return "wallspan did not respond"
            case .unparseable(let out):
                return "unexpected output from wallspan: \(out.prefix(200))"
            case .incompatible(let schema):
                return "wallspan speaks schema \(schema); this app understands "
                    + Contract.describe(Contract.supportedSchemas)
            }
        }
    }

    /// Blocking, so callers keep it off the main thread. The timeout kills a hung child
    /// rather than letting it wedge the menu.
    @discardableResult
    static func capture(
        _ executable: URL, _ arguments: [String], timeout: TimeInterval = 30
    ) throws -> (status: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        // Discarded, not merged into stdout: prose on stderr would corrupt the JSON object
        // the caller is about to parse.
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        // Drained while the child runs: one that fills the 64 KB pipe buffer would otherwise
        // block writing while we block waiting.
        let collected = Collected()
        let reader = out.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                collected.finish()
            } else {
                collected.append(chunk)
            }
        }

        do { try process.run() } catch {
            reader.readabilityHandler = nil
            throw RunError.launchFailed(error.localizedDescription)
        }

        // Never close `reader` here: a handler mid-read on another queue would raise EBADF.
        guard exited.wait(timeout: .now() + timeout) == .success else {
            reader.readabilityHandler = nil
            process.terminate()
            // The child leads its own process group; take down whatever ignored SIGTERM.
            if exited.wait(timeout: .now() + 0.5) == .timedOut {
                kill(-process.processIdentifier, SIGKILL)
            }
            throw RunError.timedOut
        }
        // The child's own output is already in the pipe; a grandchild that inherited stdout,
        // such as a daemon started from a shell rc file, can hold it open long after.
        if !collected.waitForEOF(until: .now() + 0.5) {
            reader.readabilityHandler = nil
        }
        return (process.terminationStatus, String(decoding: collected.data, as: UTF8.self))
    }

    private final class Collected: @unchecked Sendable {
        private let eof = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var buffer = Data()

        var data: Data { lock.withLock { buffer } }
        func append(_ chunk: Data) { lock.withLock { buffer.append(chunk) } }
        func finish() { eof.signal() }
        func waitForEOF(until deadline: DispatchTime) -> Bool {
            eof.wait(timeout: deadline) == .success
        }
    }

    /// A `Contract.Failure` is thrown as-is, so callers can branch on its stable `code`. No
    /// schema check: the probe has to read a newer CLI's schema to say why it passed it over.
    func envelope<T: Decodable>(
        _ type: T.Type, key: String, _ arguments: [String], timeout: TimeInterval = 30
    ) throws -> Envelope<T> {
        let result = try CLIRunner.capture(binary, arguments + ["--json"], timeout: timeout)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.userInfo[Envelope<T>.payloadKeyName] = key

        guard let data = result.stdout.data(using: .utf8),
              let envelope = try? decoder.decode(Envelope<T>.self, from: data)
        else { throw RunError.unparseable(result.stdout) }

        if let failure = envelope.failure { throw failure }
        return envelope
    }

    /// Gated on the envelope's `schema`, the one the contract defines; a payload's own copy
    /// is for display.
    func json<T: Decodable>(
        _ type: T.Type, key: String, _ arguments: [String], timeout: TimeInterval = 30
    ) throws -> T {
        let envelope = try envelope(type, key: key, arguments, timeout: timeout)
        guard Contract.supportedSchemas.contains(envelope.schema) else {
            throw RunError.incompatible(schema: envelope.schema)
        }
        guard let payload = envelope.payload else {
            throw RunError.unparseable("no `\(key)` in the reply")
        }
        return payload
    }

    /// For subcommands whose payload the caller does not need. Still parses the envelope,
    /// so a failure surfaces as a `Contract.Failure` rather than a silent no-op.
    func run(_ arguments: [String], timeout: TimeInterval = 30) throws {
        let result = try CLIRunner.capture(binary, arguments + ["--json"], timeout: timeout)
        let decoder = JSONDecoder()
        guard let data = result.stdout.data(using: .utf8),
              let envelope = try? decoder.decode(Envelope<Contract.Status>.self, from: data)
        else {
            // Non-zero with unparseable output is a real failure; zero is a command whose
            // payload simply is not a Status, which is fine because nobody asked for it.
            if result.status != 0 { throw RunError.unparseable(result.stdout) }
            return
        }
        if let failure = envelope.failure { throw failure }
    }

    /// For the probe only: no range check, and a nil payload rather than a throw, so a CLI
    /// that re-typed `version` still reports the schema that explains why.
    func probeVersion(timeout: TimeInterval) throws -> (schema: Int, version: Contract.Version?) {
        let envelope = try envelope(Contract.Version.self, key: "version", ["version"],
                                    timeout: timeout)
        var version = envelope.payload
        version?.schema = envelope.schema
        return (envelope.schema, version)
    }

    func status() throws -> Contract.Status {
        try json(Contract.Status.self, key: "status", ["status"], timeout: 10)
    }

    func config() throws -> Contract.Config {
        try json(Contract.Config.self, key: "config", ["config", "show"], timeout: 10)
    }

    func agent(label: String? = nil) throws -> Contract.Agent {
        try json(Contract.Agent.self, key: "agent",
                 ["agent", "status"] + (label.map { ["--label", $0] } ?? []), timeout: 10)
    }

    func layout() throws -> Contract.Layout {
        try json(Contract.Layout.self, key: "layout", ["info"], timeout: 10)
    }

    func systemWallpapers() throws -> [Contract.SystemWallpaper] {
        try json([Contract.SystemWallpaper].self, key: "systemWallpapers", ["system", "list"],
                 timeout: 10)
    }

    func storage() throws -> Contract.Storage {
        try json(Contract.Storage.self, key: "storage", ["storage"], timeout: 30)
    }

    /// Slower than a read: it waits for a render that holds the cache, up to ten seconds.
    func clearCache() throws -> Contract.Storage {
        try json(Contract.Storage.self, key: "storage", ["storage", "clear-cache"], timeout: 30)
    }

    func selection() throws -> Contract.Selection {
        try json(Contract.Selection.self, key: "selection", ["select", "show"], timeout: 10)
    }

    /// Entries are `system:<name>` or an absolute path, each one argv element; the CLI
    /// replaces the whole list and switches it on.
    func setSelection(_ entries: [String]) throws {
        try run(["select", "set"] + entries, timeout: 30)
    }

    /// Back to cycling the folder; the stored list is kept.
    func selectFolder() throws {
        try run(["select", "folder"], timeout: 30)
    }

    func folderImages() throws -> Contract.Folder {
        try json(Contract.Folder.self, key: "folder", ["folder", "list"], timeout: 30)
    }

    func installAgent(binary: String) throws {
        try run(["agent", "install", "--binary", binary], timeout: 60)
    }

    func resume() throws {
        try run(["resume"], timeout: 10)
    }
}
