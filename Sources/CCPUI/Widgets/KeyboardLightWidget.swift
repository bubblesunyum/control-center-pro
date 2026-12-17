// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import CCPKit
import SwiftUI

/// The built-in keyboard's backlight, with optional quiet hours that hold it
/// at or under a ceiling overnight.
///
/// The schedule lives in `KeyboardLightStore` and runs with the panel shut;
/// the app delegate starts it. This card only reads and edits it.
@MainActor
public final class KeyboardLightWidget: CCPWidget {
    public static let descriptor = WidgetDescriptor(
        id: "keyboard-light",
        title: "Keyboard Light",
        symbolName: "light.max",
        size: .regular
    )

    private let store: KeyboardLightStore

    public init() {
        self.store = .shared
    }

    init(store: KeyboardLightStore) {
        self.store = store
    }

    public func makeView() -> some View {
        KeyboardLightContent(store: store)
    }

    public func activate() { store.refresh() }
}

// MARK: - Content

private struct KeyboardLightContent: View {
    let store: KeyboardLightStore

    var body: some View {
        WidgetCard(KeyboardLightWidget.descriptor) {
            if store.isAvailable {
                VStack(alignment: .leading, spacing: Space.one) {
                    BrightnessRow(store: store)
                    QuietHoursSection(store: store)
                }
                .animation(.snappy, value: store.quietHours.isEnabled)
                .animation(.snappy, value: store.status)
            } else {
                UnavailableBacklight()
            }
        }
    }
}

/// The light's level, between its dim and bright icons. While quiet hours are
/// active it stops at the ceiling, and with a ceiling of off it is disabled.
private struct BrightnessRow: View {
    let store: KeyboardLightStore
    @State private var draft: Double?

    private var ceiling: Double {
        store.isActive ? store.quietHours.maximumBrightness : 1
    }

    private var shown: Double {
        min(draft ?? store.brightness, ceiling)
    }

    var body: some View {
        HStack(spacing: Space.one) {
            Image(systemName: "light.min")
                .foregroundStyle(Color.labelMuted)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { shown },
                    set: { value in
                        let capped = min(value, ceiling)
                        draft = capped
                        store.setBrightness(capped)
                    }
                ),
                in: 0...1
            ) {
                EmptyView()
            } onEditingChanged: { isEditing in
                if !isEditing { draft = nil }
            }
            .disabled(store.isActive && ceiling == 0)
            .accessibilityLabel("Keyboard brightness")
            .accessibilityValue(KeyboardLightFormat.percent(shown))
            Image(systemName: "light.max")
                .foregroundStyle(Color.labelMuted)
                .accessibilityHidden(true)
            PercentReadout(value: shown)
        }
        .font(.callout)
    }
}

/// A percentage that keeps the width of "100%", so the slider beside it
/// does not shift as the number changes.
private struct PercentReadout: View {
    let value: Double
    var offText: String?

    var body: some View {
        Text("100%")
            .hidden()
            .overlay(alignment: .trailing) {
                Text(KeyboardLightFormat.percent(value, offText: offText))
                    .contentTransition(.numericText())
            }
            .monospacedDigit()
            .font(.caption.weight(.medium))
            .accessibilityHidden(true)
    }
}

/// The switch and where quiet hours stand right now. The times and the
/// ceiling are set once and then left alone, so they sit behind the settings
/// button rather than on the card.
private struct QuietHoursSection: View {
    let store: KeyboardLightStore
    @State private var isSettingsPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.one) {
            HStack(spacing: Space.half) {
                Label("Quiet hours", systemImage: "moon")
                Spacer(minLength: Space.one)
                HeaderIconButton(
                    systemImage: "gearshape",
                    label: "Quiet hours settings",
                    isActive: isSettingsPresented
                ) { isSettingsPresented = true }
                .popover(isPresented: $isSettingsPresented, arrowEdge: .top) {
                    QuietHoursSettingsPopover(store: store)
                }
                Toggle("Quiet hours", isOn: store.quietHoursBinding(\.isEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .font(.callout)

            StatusRow(store: store)
        }
    }
}

/// The window's times and its ceiling. Edits apply live.
private struct QuietHoursSettingsPopover: View {
    let store: KeyboardLightStore

    var body: some View {
        VStack(alignment: .leading, spacing: Space.two) {
            HStack(spacing: Space.two) {
                TimeField(title: "From", minute: store.quietHoursBinding(\.startMinute))
                TimeField(title: "To", minute: store.quietHoursBinding(\.endMinute))
            }
            MaximumRow(value: store.quietHoursBinding(\.maximumBrightness))
        }
        .padding(Space.two)
        .frame(minWidth: Layout.shelfMenuWidth)
    }
}

private extension KeyboardLightStore {
    func quietHoursBinding<Value>(_ keyPath: WritableKeyPath<QuietHours, Value>) -> Binding<Value> {
        Binding(
            get: { self.quietHours[keyPath: keyPath] },
            set: { value in
                var next = self.quietHours
                next[keyPath: keyPath] = value
                self.updateQuietHours(next)
            }
        )
    }
}

/// An hour and minute of the day, in the reader's 12 or 24 hour clock.
private struct TimeField: View {
    let title: String
    @Binding var minute: Int

    var body: some View {
        HStack(spacing: Space.half) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Color.labelMuted)
            DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
                .datePickerStyle(.compact)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Quiet hours \(title.lowercased())")
        }
    }

    private var date: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()
                ) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

/// The ceiling while quiet. Zero reads as off.
private struct MaximumRow: View {
    @Binding var value: Double

    var body: some View {
        HStack(spacing: Space.one) {
            Text("Max brightness")
                .font(.caption)
                .foregroundStyle(Color.labelMuted)
            Slider(value: $value, in: 0...1, step: KeyboardLightFormat.maximumStep) {
                EmptyView()
            }
            .controlSize(.small)
            .accessibilityLabel("Quiet hours maximum brightness")
            .accessibilityValue(KeyboardLightFormat.percent(value, offText: "Off"))
            PercentReadout(value: value, offText: "Off")
        }
    }
}

/// One line on where quiet hours stand, with the one action that fits it.
private struct StatusRow: View {
    let store: KeyboardLightStore

    var body: some View {
        switch store.status {
        case .inactive:
            EmptyView()
        case let .active(until):
            row(
                text: "Quiet until \(KeyboardLightFormat.time(until))",
                action: "Turn on",
                accessibility: "Turn on until \(KeyboardLightFormat.time(until))",
                perform: store.pause
            )
        case let .paused(until):
            row(
                text: "Paused until \(KeyboardLightFormat.time(until))",
                action: "Resume",
                accessibility: "Resume quiet hours",
                perform: store.resume
            )
        }
    }

    private func row(
        text: String,
        action: String,
        accessibility: String,
        perform: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Space.one) {
            Text(text)
                .font(.caption)
                .foregroundStyle(Color.labelMuted)
                .contentTransition(.numericText())
            Spacer(minLength: Space.one)
            Button(action, action: perform)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(accessibility)
                .accessibilityLabel(accessibility)
        }
        .transition(.blurReplace)
    }
}

/// No built-in backlit keyboard, or a macOS without the private client.
private struct UnavailableBacklight: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Space.half) {
            Label("No keyboard light", systemImage: "keyboard")
                .font(.headline)
                .lineLimit(1)
            Text("This Mac has no backlit built-in keyboard to control.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.labelMuted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard light: not available on this Mac")
    }
}

enum KeyboardLightFormat {
    static let maximumStep = 0.05

    static func percent(_ value: Double, offText: String? = nil) -> String {
        let whole = Int((value * 100).rounded())
        if whole == 0, let offText { return offText }
        return "\(whole)%"
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
