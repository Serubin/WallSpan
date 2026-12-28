import XCTest
@testable import WallspanApp

final class CalibrationModelTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-calibration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A stand-in `wallspan` that logs each subcommand and answers from state files, so
    /// `pause` and `resume` change what the next `status` reports.
    private func stub(
        running: Bool = true, paused: Bool = false, failedReads: Int = 0, firstReadSleep: Int = 0
    ) throws -> CLIRunner {
        func put(_ name: String, _ value: String) throws {
            try value.write(to: directory.appendingPathComponent(name), atomically: true,
                            encoding: .utf8)
        }
        try put("running", "\(running)")
        try put("paused", "\(paused)")
        try put("failedreads", "\(failedReads)")
        try put("firstreadsleep", "\(firstReadSleep)")
        try put("reads", "0")
        try put("log", "")

        let script = directory.appendingPathComponent("wallspan")
        let body = #"""
        #!/bin/sh
        d="$(dirname "$0")"
        echo "$1" >> "$d/log"
        case "$1" in
        status)
          printf '{"schema":1,"status":{"running":%s,"paused":%s}}\n' "$(cat "$d/running")" "$(cat "$d/paused")"
          ;;
        pause|resume)
          if [ "$1" = pause ]; then echo true > "$d/paused"; else echo false > "$d/paused"; fi
          echo '{"schema":1,"config":{}}'
          ;;
        info)
          n=$(( $(cat "$d/reads") + 1 ))
          echo "$n" > "$d/reads"
          if [ "$n" -eq 1 ]; then sleep "$(cat "$d/firstreadsleep")"; fi
          if [ "$n" -le "$(cat "$d/failedreads")" ]; then
            echo '{"schema":1,"error":{"code":"read_failed","message":"cannot read displays"}}'
          else
            echo '{"schema":1,"layout":{"displays":[{"uuid":"A","name":"Left"},{"uuid":"B","name":"Right"}],"gaps":[],"calibrated":false}}'
          fi
          ;;
        *)
          echo '{"schema":1,"config":{}}'
          ;;
        esac

        """#
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return CLIRunner(binary: script)
    }

    private var log: [String] {
        let text = (try? String(contentsOf: directory.appendingPathComponent("log"),
                                encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    private var rotationPaused: Bool {
        (try? String(contentsOf: directory.appendingPathComponent("paused"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// Spins the main run loop until the model has no call outstanding.
    private func settle(_ model: CalibrationModel) {
        let done = expectation(description: "calibration calls answered")
        let poll = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
            if !model.busy { done.fulfill() }
        }
        wait(for: [done], timeout: 10)
        poll.invalidate()
    }

    func testFailedFirstReadStillResumesWhatTheWindowPaused() throws {
        let model = CalibrationModel(runner: try stub(failedReads: 1))
        model.open()
        settle(model)
        XCTAssertNotNil(model.failure)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "pause", "info", "resume"])
        XCTAssertFalse(rotationPaused)
    }

    func testTryAgainAfterAFailedReadResumesOnce() throws {
        let model = CalibrationModel(runner: try stub(failedReads: 1))
        model.open()
        settle(model)
        model.refresh()
        settle(model)
        XCTAssertNil(model.failure)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "pause", "info", "info", "resume"])
    }

    func testAPauseTheUserSetSurvivesAFailedFirstRead() throws {
        let model = CalibrationModel(runner: try stub(paused: true, failedReads: 1))
        model.open()
        settle(model)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "info"])
        XCTAssertTrue(rotationPaused)
    }

    func testAPauseTheUserSetSurvivesASuccessfulRead() throws {
        let model = CalibrationModel(runner: try stub(paused: true))
        model.open()
        settle(model)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "info"])
        XCTAssertTrue(rotationPaused)
    }

    func testRotationThatIsNotRunningIsNeitherPausedNorResumed() throws {
        let model = CalibrationModel(runner: try stub(running: false))
        model.open()
        settle(model)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "info"])
    }

    func testClosingBeforeTheFirstReadAnswersStillResumes() throws {
        let model = CalibrationModel(runner: try stub(firstReadSleep: 1))
        model.open()
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "pause", "info", "resume"])
        XCTAssertFalse(rotationPaused)
    }

    func testHappyPathResumesOnceEvenIfClosedTwice() throws {
        let model = CalibrationModel(runner: try stub())
        model.open()
        settle(model)
        model.close(waiting: true)
        model.close(waiting: true)
        XCTAssertEqual(log, ["status", "pause", "info", "resume"])
    }

    func testReopeningWaitsForTheOldWindowsResume() throws {
        let runner = try stub(firstReadSleep: 1)
        let first = CalibrationModel(runner: runner)
        first.open()
        first.close()

        let second = CalibrationModel(runner: runner)
        second.open()
        settle(second)
        second.close(waiting: true)
        XCTAssertEqual(log, ["status", "pause", "info", "resume",
                             "status", "pause", "info", "resume"])
        XCTAssertFalse(rotationPaused)
    }
}
