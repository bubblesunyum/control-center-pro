// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import AppKit
import Foundation
import Observation

/// The light as the user had it before quiet hours took over, kept on disk so
/// a relaunch or a crash inside the window still knows what to put back.
public struct KeyboardLightSnapshot: Codable, Sendable, Equatable {
    public var brightness: Double
    public var isAutoBrightnessEnabled: Bool

    public init(brightness: Double, isAutoBrightnessEnabled: Bool) {
        self.brightness = brightness
        self.isAutoBrightnessEnabled = isAutoBrightnessEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case brightness
        case isAutoBrightnessEnabled
    }
}

/// What keyboard-light.json holds. The keys are the on-disk contract.
public struct KeyboardLightPersisted: Codable, Sendable, Equatable {
    public var quietHours: QuietHours
    public var pausedUntil: Date?
    public var snapshot: KeyboardLightSnapshot?

    public init(
        quietHours: QuietHours = QuietHours(),
        pausedUntil: Date? = nil,
        snapshot: KeyboardLightSnapshot? = nil
    ) {
        self.quietHours = quietHours
        self.pausedUntil = pausedUntil
        self.snapshot = snapshot
    }

    private enum CodingKeys: String, CodingKey {
        case quietHours
        case pausedUntil
        case snapshot
    }
}

/// Where quiet hours stand right now.
public enum QuietHoursStatus: Equatable, Sendable {
    case inactive
    case active(until: Date)
    case paused(until: Date)
}

/// The Keyboard Light card's model, and the quiet hours schedule behind it.
///
/// The schedule runs whether the panel is open or not, so the app delegate
/// starts it at launch. Every decision goes through one idempotent
/// `reconcile()`, called at launch, at the next start or end time, on wake,
/// on clock and time zone changes, and after every edit. Outside quiet hours
/// nothing polls; inside them the client's change notification is what
/// catches a raise from the keys.
@MainActor
@Observable
public final class KeyboardLightStore {
    public static let shared = KeyboardLightStore()

    public var isAvailable: Bool { source != nil }
    public private(set) var brightness: Double = 0
    public private(set) var quietHours: QuietHours
    public private(set) var pausedUntil: Date?
    public private(set) var status: QuietHoursStatus = .inactive
    public private(set) var snapshot: KeyboardLightSnapshot?
    /// When the schedule next looks again. Nil when nothing is scheduled.
    public private(set) var nextCheck: Date?

    /// Quiet hours hold the light right now: inside the window and not paused.
    public var isActive: Bool {
        if case .active = status { return true }
        return false
    }

    @ObservationIgnored private let source: KeyboardBacklightSource?
    @ObservationIgnored private let file: JSONFileStore<KeyboardLightPersisted>
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private var boundaryTimer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var isStarted = false
    /// When this store last wrote a level. A readback inside the fade can
    /// still report the old value, so one that arrives this soon is ignored.
    @ObservationIgnored private var lastWriteAt: Date?

    /// How long after a write a readback is not trusted.
    static let readbackGrace: TimeInterval = 1
    /// Levels closer than this count as equal: the client reports floats.
    static let tolerance = 0.005

    public convenience init() {
        self.init(source: LiveKeyboardBacklightSource())
    }

    public init(
        source: KeyboardBacklightSource?,
        in directory: URL = .applicationSupport,
        clock: @escaping () -> Date = Date.init,
        calendar: @escaping () -> Calendar = { Calendar.autoupdatingCurrent }
    ) {
        self.source = source
        self.clock = clock
        self.calendar = calendar
        self.file = JSONFileStore(filename: "keyboard-light.json", default: KeyboardLightPersisted(), in: directory)
        // An undecodable file reads as the default and stays on disk: the
        // default asks for no writes, so nothing replaces it until the user
        // changes a setting.
        let saved = file.load()
        self.quietHours = saved.quietHours
        self.pausedUntil = saved.pausedUntil
        self.snapshot = saved.snapshot
        self.brightness = source?.brightness ?? 0
    }

    // MARK: - Lifecycle

    /// Begin following the light and the clock. Idempotent.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        source?.onChange = { [weak self] in self?.sourceDidChange() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification)
        observe(.default, .NSSystemClockDidChange)
        observe(.default, .NSSystemTimeZoneDidChange)
        observe(.default, .NSCalendarDayChanged)
        reconcile()
    }

    /// Put the light back as the user had it and stop following. Called at
    /// quit; the settings stay, so the next launch picks the schedule up.
    public func stop() {
        guard isStarted else { return }
        isStarted = false
        restoreIfNeeded()
        source?.onChange = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        nextCheck = nil
    }

    /// The panel opened: read the light again in case it moved while shut.
    public func refresh() {
        guard let source else { return }
        brightness = source.brightness
        reconcile()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        observers.append((center, token))
    }

    private func sourceDidChange() {
        guard let source else { return }
        if !isWithinReadbackGrace {
            brightness = source.brightness
        }
        if isActive { reconcile() }
    }

    private var isWithinReadbackGrace: Bool {
        guard let lastWriteAt else { return false }
        return clock().timeIntervalSince(lastWriteAt) < Self.readbackGrace
    }

    // MARK: - Actions

    /// The user's level. While quiet hours are active it cannot pass the
    /// ceiling; a lower level is the user's and stays.
    public func setBrightness(_ value: Double) {
        guard let source else { return }
        var target = min(max(value, 0), 1)
        if isActive { target = min(target, quietHours.maximumBrightness) }
        if source.setBrightness(target) {
            lastWriteAt = clock()
            brightness = target
        }
    }

    public func updateQuietHours(_ next: QuietHours) {
        let previous = quietHours
        guard next != previous else { return }
        quietHours = next
        if next.startMinute != previous.startMinute || next.endMinute != previous.endMinute {
            pausedUntil = nil
        }
        save()
        let wasActive = isActive
        reconcile()
        if wasActive, isActive,
           next.maximumBrightness != previous.maximumBrightness,
           let snapshot
        {
            write(min(snapshot.brightness, next.maximumBrightness))
        }
    }

    /// Lift quiet hours until this window ends.
    public func pause() {
        guard case let .active(until) = status else { return }
        pausedUntil = until
        save()
        reconcile()
    }

    public func resume() {
        guard pausedUntil != nil else { return }
        pausedUntil = nil
        save()
        reconcile()
    }

    // MARK: - Schedule

    /// Bring the light, the snapshot and the timer in line with the clock and
    /// the settings. Safe to call at any time and any number of times.
    public func reconcile() {
        let now = clock()
        let cal = calendar()
        let isInWindow = quietHours.isEnabled && quietHours.contains(now, calendar: cal)
        let windowEnd = isInWindow ? quietHours.nextEnd(after: now, calendar: cal) : nil

        if let until = pausedUntil, !isInWindow || now >= until {
            pausedUntil = nil
            save()
        }

        if isInWindow, source != nil, pausedUntil == nil {
            enforceQuiet()
        } else {
            restoreIfNeeded()
        }

        if let windowEnd {
            status = pausedUntil == nil ? .active(until: windowEnd) : .paused(until: pausedUntil ?? windowEnd)
        } else {
            status = .inactive
        }
        if let source, !isWithinReadbackGrace { brightness = source.brightness }
        scheduleNextCheck(after: now, calendar: cal)
    }

    private func enforceQuiet() {
        guard let source else { return }
        let ceiling = quietHours.maximumBrightness
        if snapshot == nil {
            // Straight after a restore the client can still report the quiet
            // level, and saving that would lose the user's own.
            let taken = KeyboardLightSnapshot(
                brightness: isWithinReadbackGrace ? brightness : source.brightness,
                isAutoBrightnessEnabled: source.isAutoBrightnessEnabled
            )
            snapshot = taken
            // The snapshot reaches disk before the light changes, or the
            // light does not change: a crash between the two must never
            // leave the dimmed level as the only record.
            guard save() else {
                snapshot = nil
                return
            }
            if taken.isAutoBrightnessEnabled { _ = source.setAutoBrightness(false) }
            write(min(taken.brightness, ceiling))
            return
        }
        if source.isAutoBrightnessEnabled { _ = source.setAutoBrightness(false) }
        // No readback grace here: a stale high reading costs one redundant
        // write of the ceiling, while ignoring a real raise from the keys
        // would leave the light up until the next change.
        if source.brightness > ceiling + Self.tolerance {
            write(ceiling)
        }
    }

    private func restoreIfNeeded() {
        guard let snapshot, let source else { return }
        // Automatic first: turning it on brings back the level macOS last
        // held under it, which would replace a level written before.
        let isAutoRestored = snapshot.isAutoBrightnessEnabled ? source.setAutoBrightness(true) : true
        let isLevelRestored = source.setBrightness(snapshot.brightness)
        guard isLevelRestored, isAutoRestored else { return }
        lastWriteAt = clock()
        brightness = snapshot.brightness
        self.snapshot = nil
        save()
    }

    private func write(_ value: Double) {
        guard let source, source.setBrightness(value) else { return }
        lastWriteAt = clock()
        brightness = value
    }

    private func scheduleNextCheck(after now: Date, calendar cal: Calendar) {
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        var next = quietHours.isEnabled ? quietHours.nextBoundary(after: now, calendar: cal) : nil
        if let until = pausedUntil { next = min(next ?? until, until) }
        // A restore that failed keeps its snapshot; the next boundary or wake
        // tries again, and so does this one-minute retry.
        if snapshot != nil, case .inactive = status {
            let retry = now.addingTimeInterval(60)
            next = min(next ?? retry, retry)
        }
        nextCheck = next
        guard isStarted, let next else { return }
        // A second past the boundary, so the clock reads the new side of it.
        let timer = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        boundaryTimer = timer
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try file.save(KeyboardLightPersisted(
                quietHours: quietHours,
                pausedUntil: pausedUntil,
                snapshot: snapshot
            ))
            return true
        } catch {
            return false
        }
    }
}
