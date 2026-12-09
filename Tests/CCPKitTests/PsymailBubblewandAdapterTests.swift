// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

@testable import CCPKit
import Foundation
import XCTest

@MainActor
final class PsymailBubblewandAdapterTests: XCTestCase {
    // MARK: - Launch

    func testLaunchPassesThroughLaunchedInThePsymailMiniCheckout() async {
        let source = FakePsymailBubblewandSource(result: .launched)
        let adapter = PsymailBubblewandAdapter(source: source)

        let outcome = await adapter.launch()

        XCTAssertEqual(outcome, .launched)
        XCTAssertEqual(source.runRoots, ["/Users/bubbles/dev/psymail-mini"])
        XCTAssertEqual(source.runCount, 1)
    }

    func testLaunchPassesThroughFailed() async {
        let source = FakePsymailBubblewandSource(result: .failed)
        let adapter = PsymailBubblewandAdapter(source: source)

        let outcome = await adapter.launch()

        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(source.runCount, 1)
    }

    // MARK: - Busy

    func testBusyDuringHeldRunAndClearsAfterBothOutcomes() async {
        for result in [PsymailBubblewandOutcome.launched, .failed] {
            let source = FakePsymailBubblewandSource(result: result)
            source.hold = true
            let adapter = PsymailBubblewandAdapter(source: source)

            XCTAssertFalse(adapter.isBusy)
            let run = Task { await adapter.launch() }
            while source.runCount == 0 { await Task.yield() }
            XCTAssertTrue(adapter.isBusy)

            source.hold = false
            let outcome = await run.value

            XCTAssertEqual(outcome, result)
            XCTAssertFalse(adapter.isBusy)
        }
    }

    func testSecondLaunchWhileBusyDoesNotStartAnotherRun() async {
        let source = FakePsymailBubblewandSource(result: .launched)
        source.hold = true
        let adapter = PsymailBubblewandAdapter(source: source)

        let first = Task { await adapter.launch() }
        while source.runCount == 0 { await Task.yield() }
        XCTAssertTrue(adapter.isBusy)

        let second = await adapter.launch()
        XCTAssertEqual(second, .failed)
        XCTAssertEqual(source.runCount, 1, "a tap mid-build must not spawn a second build")

        source.hold = false
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .launched)
        XCTAssertFalse(adapter.isBusy)
    }

    // MARK: - Fixed target

    func testFixedTargetIsPsymailMiniOnBubblewand() {
        XCTAssertEqual(LivePsymailBubblewandSource.rootPath, "/Users/bubbles/dev/psymail-mini")
        XCTAssertEqual(LivePsymailBubblewandSource.deviceName, "bubblewand")
        XCTAssertEqual(LivePsymailBubblewandSource.runArguments, ["scripts/ios.sh", "run"])
    }

    func testEnvironmentMergesBubblewandDeviceIntoBase() {
        let base = ["PATH": "/usr/bin:/bin", "HOME": "/Users/bubbles"]

        let environment = LivePsymailBubblewandSource.environment(base: base)

        XCTAssertEqual(environment["PSYMAIL_DEVICE"], "bubblewand")
        XCTAssertEqual(environment["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(environment["HOME"], "/Users/bubbles")
        XCTAssertNil(base["PSYMAIL_DEVICE"], "the base environment is left untouched")
    }

    func testEnvironmentPinsBubblewandOverInheritedDevice() {
        let base = ["PATH": "/usr/bin:/bin", "PSYMAIL_DEVICE": "some-other-phone"]

        let environment = LivePsymailBubblewandSource.environment(base: base)

        XCTAssertEqual(environment["PSYMAIL_DEVICE"], "bubblewand")
        XCTAssertEqual(environment["PATH"], "/usr/bin:/bin")
    }

    func testLiveSourceDefaultInitStillCompiles() {
        _ = LivePsymailBubblewandSource()
    }
}

// MARK: - Fake

/// `run` executes off the MainActor (the adapter awaits it), so every bit of
/// state shared with the test thread goes behind a lock.
final class FakePsymailBubblewandSource: PsymailBubblewandSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _result: PsymailBubblewandOutcome
    /// When true, `run` waits until flipped back rather than returning.
    private var _hold = false

    private var _runCount = 0
    private var _runRoots: [String] = []

    var result: PsymailBubblewandOutcome {
        get { lock.withLock { _result } }
        set { lock.withLock { _result = newValue } }
    }

    var hold: Bool {
        get { lock.withLock { _hold } }
        set { lock.withLock { _hold = newValue } }
    }

    var runCount: Int { lock.withLock { _runCount } }
    var runRoots: [String] { lock.withLock { _runRoots } }

    init(result: PsymailBubblewandOutcome) {
        self._result = result
    }

    func run(rootPath: String) async -> PsymailBubblewandOutcome {
        lock.withLock {
            _runCount += 1
            _runRoots.append(rootPath)
        }
        while hold {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return result
    }
}
