// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import Foundation
import Observation

/// What a Psymail-on-Bubblewand tap came to.
public enum PsymailBubblewandOutcome: Sendable, Equatable {
    /// `scripts/ios.sh run` built, installed, and launched the app.
    case launched
    case failed
}

// MARK: - Source

/// The seam a test stands a fake in for: spawning an iOS build and install
/// is not something a test should trigger.
public protocol PsymailBubblewandSource: AnyObject, Sendable {
    func run(rootPath: String) async -> PsymailBubblewandOutcome
}

/// The real one, running `scripts/ios.sh run` in the psymail-mini checkout
/// with `PSYMAIL_DEVICE` pinned to the phone in `../psymail-mini/scripts/ios.sh`.
public final class LivePsymailBubblewandSource: PsymailBubblewandSource {
    /// The sibling psymail-mini checkout, hardcoded like
    /// `HarnessDashboard`'s root paths: the two repos are developed as a pair.
    public static let rootPath = "/Users/bubbles/dev/psymail-mini"

    /// The iPhone `scripts/ios.sh` targets when `PSYMAIL_DEVICE` is unset.
    public static let deviceName = "bubblewand"

    /// `run` builds, installs, and launches — the script's default action,
    /// spelled out so a future default change cannot silently narrow this.
    public static let runArguments = ["scripts/ios.sh", "run"]

    public init() {}

    public func run(rootPath: String) async -> PsymailBubblewandOutcome {
        await Task.detached(priority: .userInitiated) {
            Self.runScript(rootPath: rootPath)
        }.value
    }

    /// The base environment with the device pinned, everything else kept:
    /// replacing the environment wholesale would lose `PATH` and break the
    /// script's `xcrun`/`xcodebuild` lookups.
    nonisolated static func environment(base: [String: String]) -> [String: String] {
        var environment = base
        environment["PSYMAIL_DEVICE"] = deviceName
        return environment
    }

    /// Runs the script and reports its exit status. No timeout: a cold iOS
    /// build takes minutes. Output goes to a log file rather than a pipe
    /// read after exit — `xcodebuild` writes enough to fill a pipe buffer
    /// and deadlock a reader that only drains once the process ends. A
    /// spawn failure is `.failed`, never a throw.
    nonisolated static func runScript(rootPath: String) -> PsymailBubblewandOutcome {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccp-psymail-bubblewand.log")
        try? FileManager.default.removeItem(at: logURL)
        guard FileManager.default.createFile(atPath: logURL.path, contents: nil),
              let logHandle = try? FileHandle(forWritingTo: logURL)
        else { return .failed }
        defer { try? logHandle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = runArguments
        process.currentDirectoryURL = URL(fileURLWithPath: rootPath)
        process.environment = environment(base: ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle
        do {
            try process.run()
        } catch {
            return .failed
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .launched : .failed
    }
}

// MARK: - Adapter

/// The Tools strip's model for running Psymail on Bubblewand.
///
/// A tap runs the full build-install-launch; the busy flag guards against a
/// second tap while the first build is still running.
@MainActor
@Observable
public final class PsymailBubblewandAdapter {
    public private(set) var isBusy = false

    @ObservationIgnored private let source: PsymailBubblewandSource

    public convenience init() {
        self.init(source: LivePsymailBubblewandSource())
    }

    public init(source: PsymailBubblewandSource) {
        self.source = source
    }

    /// Build, install, and launch Psymail on Bubblewand. A re-entrant call
    /// while busy returns `.failed` rather than starting a second build;
    /// the button is disabled while busy so this is unreachable from the UI.
    public func launch() async -> PsymailBubblewandOutcome {
        guard !isBusy else { return .failed }
        isBusy = true
        defer { isBusy = false }
        return await source.run(rootPath: LivePsymailBubblewandSource.rootPath)
    }
}
