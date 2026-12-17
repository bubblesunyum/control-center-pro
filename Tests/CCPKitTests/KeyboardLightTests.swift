// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import Foundation
@testable import CCPKit
import XCTest

@MainActor
final class FakeKeyboardBacklight: KeyboardBacklightSource {
    private var level: Double
    /// What a read reports while a fade is still running, in place of the level.
    var staleReading: Double?
    var brightness: Double {
        get { staleReading ?? level }
        set { level = newValue }
    }
    /// The level macOS last held under automatic brightness. Turning
    /// automatic back on returns to it, as the real client does.
    var automaticLevel: Double?
    var isAutoBrightnessEnabled: Bool
    var onChange: (@MainActor () -> Void)?
    var isSetBrightnessFailing = false
    var isSetAutoFailing = false
    private(set) var brightnessWrites: [Double] = []
    private(set) var autoWrites: [Bool] = []

    init(brightness: Double = 0.8, isAutoBrightnessEnabled: Bool = true) {
        self.level = brightness
        self.isAutoBrightnessEnabled = isAutoBrightnessEnabled
    }

    func setBrightness(_ value: Double) -> Bool {
        brightnessWrites.append(value)
        guard !isSetBrightnessFailing else { return false }
        brightness = value
        if isAutoBrightnessEnabled { automaticLevel = value }
        return true
    }

    func setAutoBrightness(_ isEnabled: Bool) -> Bool {
        autoWrites.append(isEnabled)
        guard !isSetAutoFailing else { return false }
        isAutoBrightnessEnabled = isEnabled
        if isEnabled, let automaticLevel { brightness = automaticLevel }
        return true
    }

    /// The keys or Control Center moving the light.
    func externalSet(brightness: Double? = nil, auto: Bool? = nil) {
        if let brightness { self.brightness = brightness }
        if let auto { isAutoBrightnessEnabled = auto }
        onChange?()
    }
}

final class ManualKeyboardClock: @unchecked Sendable {
    // Unchecked because tests drive it from the main actor only.
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
}

@MainActor
final class KeyboardLightTests: XCTestCase {
    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }()

    private func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    private func freshDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ccp-kbl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeStore(
        source: FakeKeyboardBacklight?,
        clock: ManualKeyboardClock,
        directory: URL
    ) -> KeyboardLightStore {
        let cal = calendar
        return KeyboardLightStore(source: source, in: directory, clock: { clock.now }, calendar: { cal })
    }

    private func enabled(start: Int = 22 * 60, end: Int = 7 * 60, maximum: Double = 0) -> QuietHours {
        QuietHours(isEnabled: true, startMinute: start, endMinute: end, maximumBrightness: maximum)
    }

    private func fileURL(_ directory: URL) -> URL {
        directory.appendingPathComponent("keyboard-light.json")
    }

    // MARK: - Schedule maths

    func testWindowCrossingMidnightHonoursBothBoundaries() {
        let quiet = enabled()
        XCTAssertFalse(quiet.contains(at(2026, 12, 17, 21, 59), calendar: calendar))
        XCTAssertTrue(quiet.contains(at(2026, 12, 17, 22, 0), calendar: calendar))
        XCTAssertTrue(quiet.contains(at(2026, 12, 18, 0, 0), calendar: calendar))
        XCTAssertTrue(quiet.contains(at(2026, 12, 18, 6, 59), calendar: calendar))
        XCTAssertFalse(quiet.contains(at(2026, 12, 18, 7, 0), calendar: calendar))
    }

    func testSameDayWindow() {
        let quiet = enabled(start: 13 * 60, end: 14 * 60)
        XCTAssertFalse(quiet.contains(at(2026, 12, 17, 12, 59), calendar: calendar))
        XCTAssertTrue(quiet.contains(at(2026, 12, 17, 13, 0), calendar: calendar))
        XCTAssertFalse(quiet.contains(at(2026, 12, 17, 14, 0), calendar: calendar))
    }

    func testStartEqualToEndIsNeverQuiet() {
        let quiet = enabled(start: 8 * 60, end: 8 * 60)
        for hour in 0..<24 {
            XCTAssertFalse(quiet.contains(at(2026, 12, 17, hour), calendar: calendar))
        }
        XCTAssertNil(quiet.nextBoundary(after: at(2026, 12, 17, 9), calendar: calendar))
    }

    func testNextBoundaryAndEnd() {
        let quiet = enabled()
        XCTAssertEqual(quiet.nextBoundary(after: at(2026, 12, 17, 12), calendar: calendar), at(2026, 12, 17, 22))
        XCTAssertEqual(quiet.nextBoundary(after: at(2026, 12, 17, 23), calendar: calendar), at(2026, 12, 18, 7))
        XCTAssertEqual(quiet.nextEnd(after: at(2026, 12, 18, 1), calendar: calendar), at(2026, 12, 18, 7))
    }

    func testBoundaryFollowsDaylightSaving() {
        // 2027-03-14 is the spring-forward night in New York: the 7:00 end is
        // still 7:00 on the wall, one hour fewer after 22:00.
        let quiet = enabled()
        let end = quiet.nextEnd(after: at(2027, 3, 13, 23), calendar: calendar)!
        XCTAssertEqual(calendar.component(.hour, from: end), 7)
        XCTAssertEqual(end.timeIntervalSince(at(2027, 3, 13, 23)), 7 * 3600)
    }

    // MARK: - Entering and holding

    func testEnteringSnapshotsThenDimsAndTurnsAutoOff() throws {
        let dir = freshDirectory()
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 21, 30))
        let store = makeStore(source: light, clock: clock, directory: dir)
        store.updateQuietHours(enabled(maximum: 0.3))
        XCTAssertEqual(store.status, .inactive)
        XCTAssertTrue(light.brightnessWrites.isEmpty)

        clock.advance(minutes: 31)
        store.reconcile()
        XCTAssertEqual(store.status, .active(until: at(2026, 12, 18, 7)))
        XCTAssertEqual(light.brightness, 0.3)
        XCTAssertFalse(light.isAutoBrightnessEnabled)
        XCTAssertEqual(store.snapshot, KeyboardLightSnapshot(brightness: 0.8, isAutoBrightnessEnabled: true))
        let onDisk = try JSONDecoder().decode(KeyboardLightPersisted.self, from: Data(contentsOf: fileURL(dir)))
        XCTAssertEqual(onDisk.snapshot?.brightness, 0.8)
    }

    func testEnteringKeepsALowerLevel() {
        let light = FakeKeyboardBacklight(brightness: 0.2, isAutoBrightnessEnabled: false)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let store = makeStore(source: light, clock: clock, directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0.5))
        XCTAssertEqual(light.brightness, 0.2)
        XCTAssertTrue(light.autoWrites.isEmpty)
    }

    func testSnapshotIsTakenOnceAcrossRelaunch() {
        let dir = freshDirectory()
        let light = FakeKeyboardBacklight(brightness: 0.9, isAutoBrightnessEnabled: true)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let first = makeStore(source: light, clock: clock, directory: dir)
        first.updateQuietHours(enabled(maximum: 0.1))
        XCTAssertEqual(light.brightness, 0.1)

        // A crash: no stop(), the dimmed level is what a relaunch reads.
        clock.advance(minutes: 60)
        let second = makeStore(source: light, clock: clock, directory: dir)
        second.reconcile()
        XCTAssertEqual(second.snapshot, KeyboardLightSnapshot(brightness: 0.9, isAutoBrightnessEnabled: true))

        clock.now = at(2026, 12, 18, 7, 1)
        second.reconcile()
        XCTAssertEqual(light.brightness, 0.9)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
        XCTAssertNil(second.snapshot)
    }

    func testLaunchOutsideWindowWithLeftoverSnapshotRestores() throws {
        let dir = freshDirectory()
        let leftover = KeyboardLightPersisted(
            quietHours: enabled(maximum: 0),
            snapshot: KeyboardLightSnapshot(brightness: 0.7, isAutoBrightnessEnabled: true)
        )
        let data = try JSONEncoder().encode(leftover)
        try data.write(to: fileURL(dir))
        let light = FakeKeyboardBacklight(brightness: 0, isAutoBrightnessEnabled: false)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 18, 12)), directory: dir)
        store.reconcile()
        XCTAssertEqual(light.brightness, 0.7)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
        XCTAssertNil(store.snapshot)
        let onDisk = try JSONDecoder().decode(KeyboardLightPersisted.self, from: Data(contentsOf: fileURL(dir)))
        XCTAssertNil(onDisk.snapshot)
    }

    func testExternalRaiseIsClampedAndLowerValueKept() {
        let light = FakeKeyboardBacklight(brightness: 0.8)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let store = makeStore(source: light, clock: clock, directory: freshDirectory())
        store.start()
        defer { store.stop() }
        store.updateQuietHours(enabled(maximum: 0.4))
        XCTAssertEqual(light.brightness, 0.4)

        light.externalSet(brightness: 0.9)
        XCTAssertEqual(light.brightness, 0.4)

        light.externalSet(brightness: 0.1)
        XCTAssertEqual(light.brightness, 0.1)
        store.reconcile()
        XCTAssertEqual(light.brightness, 0.1)

        store.setBrightness(1)
        XCTAssertEqual(light.brightness, 0.4)
        store.setBrightness(0.2)
        XCTAssertEqual(light.brightness, 0.2)
    }

    func testAutoBrightnessTurnedBackOnIsTurnedOff() {
        let light = FakeKeyboardBacklight(brightness: 0.5)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.start()
        defer { store.stop() }
        store.updateQuietHours(enabled(maximum: 0.3))
        light.externalSet(auto: true)
        XCTAssertFalse(light.isAutoBrightnessEnabled)
    }

    func testCapChangeAppliesAtOnce() {
        let light = FakeKeyboardBacklight(brightness: 0.6)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        XCTAssertEqual(light.brightness, 0)

        var next = store.quietHours
        next.maximumBrightness = 0.3
        store.updateQuietHours(next)
        XCTAssertEqual(light.brightness, 0.3)

        next.maximumBrightness = 0.9
        store.updateQuietHours(next)
        XCTAssertEqual(light.brightness, 0.6, "never above the user's own level")

        next.maximumBrightness = 0.2
        store.updateQuietHours(next)
        XCTAssertEqual(light.brightness, 0.2)
    }

    // MARK: - Leaving

    func testPauseResumeAndExpiry() {
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let store = makeStore(source: light, clock: clock, directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        XCTAssertEqual(light.brightness, 0)

        store.pause()
        let end = at(2026, 12, 18, 7)
        XCTAssertEqual(store.status, .paused(until: end))
        XCTAssertEqual(store.pausedUntil, end)
        XCTAssertEqual(light.brightness, 0.8)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
        XCTAssertNil(store.snapshot)

        store.resume()
        XCTAssertEqual(store.status, .active(until: end))
        XCTAssertEqual(light.brightness, 0)

        store.pause()
        light.externalSet(brightness: 0.95)
        clock.now = end.addingTimeInterval(1)
        store.reconcile()
        XCTAssertNil(store.pausedUntil)
        XCTAssertEqual(store.status, .inactive)
        XCTAssertEqual(light.brightness, 0.95)

        // The next night is quiet again.
        clock.now = at(2026, 12, 18, 22, 5)
        store.reconcile()
        XCTAssertEqual(store.status, .active(until: at(2026, 12, 19, 7)))
        XCTAssertEqual(light.brightness, 0)
    }

    func testPauseSurvivesRelaunch() {
        let dir = freshDirectory()
        let light = FakeKeyboardBacklight(brightness: 0.8)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let first = makeStore(source: light, clock: clock, directory: dir)
        first.updateQuietHours(enabled(maximum: 0))
        first.pause()

        let second = makeStore(source: light, clock: clock, directory: dir)
        second.reconcile()
        XCTAssertEqual(second.status, .paused(until: at(2026, 12, 18, 7)))
        XCTAssertEqual(light.brightness, 0.8)
    }

    func testDisablingRestores() {
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        var next = store.quietHours
        next.isEnabled = false
        store.updateQuietHours(next)
        XCTAssertEqual(store.status, .inactive)
        XCTAssertEqual(light.brightness, 0.8)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
        XCTAssertNil(store.snapshot)
    }

    /// Off and straight back on: the client still reports the quiet level, and
    /// the user's own level is what the snapshot has to hold.
    func testQuickOffAndOnKeepsTheUsersLevel() {
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        light.staleReading = 0
        var next = store.quietHours
        next.isEnabled = false
        store.updateQuietHours(next)
        next.isEnabled = true
        store.updateQuietHours(next)
        XCTAssertEqual(store.snapshot?.brightness, 0.8)
    }

    func testRestoreWinsOverMacOSsRememberedLevel() {
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        light.automaticLevel = 0
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        var next = store.quietHours
        next.isEnabled = false
        store.updateQuietHours(next)
        XCTAssertEqual(light.brightness, 0.8)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
    }

    func testQuitRestoresAndKeepsSettings() throws {
        let dir = freshDirectory()
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: dir)
        store.start()
        store.updateQuietHours(enabled(maximum: 0))
        store.stop()
        XCTAssertEqual(light.brightness, 0.8)
        XCTAssertTrue(light.isAutoBrightnessEnabled)
        XCTAssertNil(light.onChange)
        let onDisk = try JSONDecoder().decode(KeyboardLightPersisted.self, from: Data(contentsOf: fileURL(dir)))
        XCTAssertNil(onDisk.snapshot)
        XCTAssertTrue(onDisk.quietHours.isEnabled)
    }

    func testFailedRestoreKeepsSnapshot() throws {
        let dir = freshDirectory()
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let store = makeStore(source: light, clock: clock, directory: dir)
        store.updateQuietHours(enabled(maximum: 0))

        light.isSetBrightnessFailing = true
        clock.now = at(2026, 12, 18, 7, 1)
        store.reconcile()
        XCTAssertNotNil(store.snapshot)
        let onDisk = try JSONDecoder().decode(KeyboardLightPersisted.self, from: Data(contentsOf: fileURL(dir)))
        XCTAssertNotNil(onDisk.snapshot)
        XCTAssertNotNil(store.nextCheck, "a failed restore retries")

        light.isSetBrightnessFailing = false
        store.reconcile()
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(light.brightness, 0.8)
    }

    func testFailedAutoRestoreKeepsSnapshot() {
        let light = FakeKeyboardBacklight(brightness: 0.8, isAutoBrightnessEnabled: true)
        let clock = ManualKeyboardClock(at(2026, 12, 17, 23))
        let store = makeStore(source: light, clock: clock, directory: freshDirectory())
        store.updateQuietHours(enabled(maximum: 0))
        light.isSetAutoFailing = true
        clock.now = at(2026, 12, 18, 8)
        store.reconcile()
        XCTAssertNotNil(store.snapshot)
    }

    func testOutsideWindowNothingIsScheduledButTheNextBoundary() {
        let light = FakeKeyboardBacklight()
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 12)), directory: freshDirectory())
        store.reconcile()
        XCTAssertNil(store.nextCheck, "disabled: nothing scheduled")
        store.updateQuietHours(enabled())
        XCTAssertEqual(store.nextCheck, at(2026, 12, 17, 22))
        XCTAssertTrue(light.brightnessWrites.isEmpty)
    }

    func testUnavailableSourceDoesNothing() {
        let store = makeStore(source: nil, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: freshDirectory())
        store.updateQuietHours(enabled())
        XCTAssertFalse(store.isAvailable)
        XCTAssertNil(store.snapshot)
    }

    // MARK: - Persistence

    func testStoredKeysArePinned() throws {
        let persisted = KeyboardLightPersisted(
            quietHours: QuietHours(isEnabled: true, startMinute: 1320, endMinute: 420, maximumBrightness: 0.25),
            pausedUntil: Date(timeIntervalSinceReferenceDate: 0),
            snapshot: KeyboardLightSnapshot(brightness: 0.5, isAutoBrightnessEnabled: true)
        )
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(persisted)) as! [String: Any]
        XCTAssertEqual(Set(object.keys), ["quietHours", "pausedUntil", "snapshot"])
        let quiet = object["quietHours"] as! [String: Any]
        XCTAssertEqual(Set(quiet.keys), ["isEnabled", "startMinute", "endMinute", "maximumBrightness"])
        let snapshot = object["snapshot"] as! [String: Any]
        XCTAssertEqual(Set(snapshot.keys), ["brightness", "isAutoBrightnessEnabled"])

        let json = """
        {"quietHours":{"isEnabled":true,"startMinute":1380,"endMinute":360,"maximumBrightness":0.1},
         "snapshot":{"brightness":0.4,"isAutoBrightnessEnabled":false}}
        """
        let decoded = try JSONDecoder().decode(KeyboardLightPersisted.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.quietHours.startMinute, 1380)
        XCTAssertEqual(decoded.snapshot?.brightness, 0.4)
        XCTAssertNil(decoded.pausedUntil)
    }

    func testUndecodableFileIsLeftUntouched() throws {
        let dir = freshDirectory()
        let garbage = Data("{\"quietHours\": \"not this\"}".utf8)
        try garbage.write(to: fileURL(dir))
        let light = FakeKeyboardBacklight(brightness: 0.6)
        let store = makeStore(source: light, clock: ManualKeyboardClock(at(2026, 12, 17, 23)), directory: dir)
        store.start()
        store.reconcile()
        store.refresh()
        store.setBrightness(0.3)
        store.stop()
        XCTAssertEqual(try Data(contentsOf: fileURL(dir)), garbage)
        XCTAssertFalse(store.quietHours.isEnabled)
    }
}
