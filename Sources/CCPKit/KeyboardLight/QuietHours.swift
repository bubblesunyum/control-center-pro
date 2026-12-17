// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import Foundation

/// A daily window during which the keyboard light is held at or under a
/// ceiling. Times are minutes of the local day, so the window follows the
/// wall clock through time zone and daylight saving changes.
///
/// The start is inclusive and the end exclusive. A start later than the end
/// crosses midnight; a start equal to the end is never quiet.
public struct QuietHours: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var startMinute: Int
    public var endMinute: Int
    /// The ceiling while quiet, 0...1. Zero means the light is off.
    public var maximumBrightness: Double

    public static let minutesPerDay = 24 * 60

    public init(
        isEnabled: Bool = false,
        startMinute: Int = 22 * 60,
        endMinute: Int = 7 * 60,
        maximumBrightness: Double = 0
    ) {
        self.isEnabled = isEnabled
        self.startMinute = Self.wrapped(startMinute)
        self.endMinute = Self.wrapped(endMinute)
        self.maximumBrightness = min(max(maximumBrightness, 0), 1)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case startMinute
        case endMinute
        case maximumBrightness
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decode(Bool.self, forKey: .isEnabled),
            startMinute: try container.decode(Int.self, forKey: .startMinute),
            endMinute: try container.decode(Int.self, forKey: .endMinute),
            maximumBrightness: try container.decode(Double.self, forKey: .maximumBrightness)
        )
    }

    /// Whether the window covers this moment, ignoring `isEnabled`.
    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        guard startMinute != endMinute else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }

    /// The next moment after `date` when the end time comes round. Inside the
    /// window, that is when this window closes.
    public func nextEnd(after date: Date, calendar: Calendar) -> Date? {
        Self.next(endMinute, after: date, calendar: calendar)
    }

    /// The next start or end after `date`, whichever comes first. Nil when
    /// the window is empty.
    public func nextBoundary(after date: Date, calendar: Calendar) -> Date? {
        guard startMinute != endMinute else { return nil }
        let candidates = [
            Self.next(startMinute, after: date, calendar: calendar),
            Self.next(endMinute, after: date, calendar: calendar),
        ].compactMap { $0 }
        return candidates.min()
    }

    private static func next(_ minute: Int, after date: Date, calendar: Calendar) -> Date? {
        calendar.nextDate(
            after: date,
            matching: DateComponents(hour: minute / 60, minute: minute % 60, second: 0),
            matchingPolicy: .nextTime
        )
    }

    private static func wrapped(_ minute: Int) -> Int {
        ((minute % minutesPerDay) + minutesPerDay) % minutesPerDay
    }
}
