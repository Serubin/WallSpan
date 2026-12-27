import XCTest
@testable import WallspanApp

final class CLIRunnerCaptureTests: XCTestCase {
    private let sh = URL(fileURLWithPath: "/bin/sh")

    func testReturnsStdoutAndStatus() throws {
        let result = try CLIRunner.capture(sh, ["-c", "printf hello; exit 3"], timeout: 5)
        XCTAssertEqual(result.stdout, "hello")
        XCTAssertEqual(result.status, 3)
    }

    func testDrainsMoreThanAPipeBuffer() throws {
        let result = try CLIRunner.capture(
            sh, ["-c", "head -c 200000 /dev/zero | tr '\\0' a"], timeout: 10)
        XCTAssertEqual(result.stdout.count, 200_000)
    }

    func testKillsAChildThatOutlivesTheTimeout() {
        let start = Date()
        XCTAssertThrowsError(try CLIRunner.capture(sh, ["-c", "sleep 10"], timeout: 0.5)) {
            guard case CLIRunner.RunError.timedOut = $0 else {
                return XCTFail("expected timedOut, got \($0)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testKillsAChildThatIgnoresSIGTERM() throws {
        // A unique duration lets one pattern find both the shell and its sleep.
        let marker = "sleep 9.\(Int.random(in: 100_000...999_999))"
        XCTAssertThrowsError(try CLIRunner.capture(
            sh, ["-c", "trap '' TERM; \(marker); true"], timeout: 0.5))
        Thread.sleep(forTimeInterval: 0.2)
        let survivors = try CLIRunner.capture(
            URL(fileURLWithPath: "/usr/bin/pgrep"), ["-f", marker], timeout: 5)
        XCTAssertEqual(survivors.stdout, "")
    }

    func testReturnsWhenAGrandchildHoldsStdoutOpen() throws {
        let start = Date()
        let result = try CLIRunner.capture(sh, ["-c", "printf ok; sleep 5 & exit 0"], timeout: 10)
        XCTAssertEqual(result.stdout, "ok")
        XCTAssertEqual(result.status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}

final class CLIRunnerSystemTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A stand-in `wallspan` that records its argv, one element per line, and prints `reply`.
    private func stub(reply: String) throws -> (runner: CLIRunner, argv: URL) {
        let argv = directory.appendingPathComponent("argv")
        let script = directory.appendingPathComponent("wallspan")
        let body = "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(argv.path)'\ncat <<'EOF'\n\(reply)\nEOF\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (CLIRunner(binary: script), argv)
    }

    private func arguments(_ argv: URL) throws -> [String] {
        try String(contentsOf: argv, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    func testSystemWallpapersRunsSystemListAndDecodesTheReply() throws {
        let (runner, argv) = try stub(reply: #"""
        {"schema":1,"systemWallpapers":[
          {"downloadPath":null,"kind":"dynamic","local":true,"name":"Sonoma","path":"/S/Sonoma.heic","source":"bundled"}]}
        """#)
        let list = try runner.systemWallpapers()
        XCTAssertEqual(list.map(\.name), ["Sonoma"])
        XCTAssertEqual(try arguments(argv), ["system", "list", "--json"])
    }

    func testSetSelectionPassesEachEntryAsOneArgument() throws {
        let (runner, argv) = try stub(reply: #"{"schema":1,"selection":{}}"#)
        try runner.setSelection(["system:Big Sur; rm -rf /", "/Users/x/My Pictures/a b.png"])
        XCTAssertEqual(try arguments(argv), [
            "select", "set", "system:Big Sur; rm -rf /", "/Users/x/My Pictures/a b.png", "--json",
        ])
    }

    func testSetSelectionSurfacesTheCLIsErrorCode() throws {
        let (runner, _) = try stub(reply: #"""
        {"schema":1,"error":{"code":"no_such_file","message":"no such file: /x"}}
        """#)
        XCTAssertThrowsError(try runner.setSelection(["/x"])) {
            XCTAssertEqual(($0 as? Contract.Failure)?.code, "no_such_file")
        }
    }

    func testSelectFolderInstallAgentAndResumeRunTheirCommands() throws {
        let (runner, argv) = try stub(reply: #"{"schema":1,"config":{}}"#)
        try runner.selectFolder()
        XCTAssertEqual(try arguments(argv), ["select", "folder", "--json"])
        try runner.installAgent(binary: "/Applications/Wallspan.app/Contents/Helpers/wallspan")
        XCTAssertEqual(try arguments(argv), [
            "agent", "install", "--binary",
            "/Applications/Wallspan.app/Contents/Helpers/wallspan", "--json",
        ])
        try runner.resume()
        XCTAssertEqual(try arguments(argv), ["resume", "--json"])
    }

    func testSelectionAndFolderDecodeTheirReplies() throws {
        let (selection, argv) = try stub(reply: #"""
        {"schema":1,"selection":{"active":true,"selectionPath":"/x","entries":[
          {"kind":"system","name":"Sonoma","path":null,"resolvedPath":"/S/Sonoma.heic","wallpaperKind":"dynamic","problem":null},
          {"kind":null,"name":null,"path":null,"resolvedPath":null,"wallpaperKind":null,"problem":"unrecognised_entry"}]}}
        """#)
        let list = try selection.selection()
        XCTAssertTrue(list.active)
        XCTAssertEqual(list.entries.map(\.kind), ["system", nil])
        XCTAssertEqual(list.entries[1].problem, "unrecognised_entry")
        XCTAssertEqual(try arguments(argv), ["select", "show", "--json"])

        let (folder, folderArgv) = try stub(reply: #"""
        {"schema":1,"folder":{"directory":"/P","recursive":false,"images":[
          {"path":"/P/a.png","wallpaperKind":"static","follows":null},
          {"path":"/P/b.heic","wallpaperKind":"dynamic","follows":"time"}]}}
        """#)
        let images = try folder.folderImages().images
        XCTAssertEqual(images.map(\.follows), [nil, "time"])
        XCTAssertEqual(try arguments(folderArgv), ["folder", "list", "--json"])
    }
}
