// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import CCPKit
import SwiftUI

// The v1 set, declared ahead of the engines behind it. The ids are the ones the
// real widgets will keep, so a layout saved against these placeholders survives
// each engine landing.
//
// SystemStatsWidget lives in `SystemStatsWidget.swift` — it is the first real
// widget, over the Metrics and SystemMonitor samplers.

@MainActor
final class NowPlayingWidget: PlaceholderWidget {
    static let descriptor = WidgetDescriptor(
        id: "now-playing",
        title: "Now Playing",
        symbolName: "play.circle"
    )
}

@MainActor
final class AudioMixerWidget: PlaceholderWidget {
    static let descriptor = WidgetDescriptor(
        id: "audio-mixer",
        title: "Audio",
        symbolName: "slider.vertical.3",
        permissions: [.audioCapture]
    )
}

/// Where the widgets sit before anyone has moved them.
///
/// It lives beside the registry because it names the same ids: a widget added
/// to one and forgotten in the other is a first launch missing a card. Only
/// first launch reads it — once the arrangement is on disk, that file wins.
public let standardLayout = PanelLayout([
    ["system-stats", "ai-usage", "clipboard"],
    ["mail"],
    ["quick-toggles", "keyboard-light", "weather", "now-playing", "audio-mixer", "focus"],
    ["shelf", "scratchpad", "passwords"],
])

/// Every widget this build offers, in the order a gallery lists them.
@MainActor
public func makeStandardRegistry() -> WidgetRegistry {
    let registry = WidgetRegistry()
    registry.register(SystemStatsWidget.self)
    registry.register(UsageWidget.self)
    registry.register(QuickTogglesWidget.self)
    registry.register(KeyboardLightWidget.self)
    registry.register(WeatherWidget.self)
    registry.register(ProjectsWidget.self)
    registry.register(NowPlayingWidget.self)
    registry.register(AudioMixerWidget.self)
    registry.register(ClipboardWidget.self)
    registry.register(FocusWidget.self)
    registry.register(MailWidget.self)
    registry.register(ShelfWidget.self)
    registry.register(NotesWidget.self)
    registry.register(PasswordsWidget.self)
    registry.register(WebsiteWidget.self)
    // Dynamic website-xxx ids resolve through the template: the registry
    // cannot name per-site ids, so the fallback mints them. The descriptor
    // carries the site's id and host; the instance carries that same
    // descriptor so LaneSlot.id (and currentWidgetID) is the site's id.
    let websiteDescriptor: @MainActor (WidgetID) -> WidgetDescriptor? = { id in
        guard id.isWebsiteInstance else { return nil }
        let template = WebsiteWidget.descriptor
        var title = template.title
        if let raw = WebsiteStore.shared.entry(for: id)?.url,
           let host = URL(string: raw)?.host, !host.isEmpty
        {
            title = host
        }
        return WidgetDescriptor(
            id: id,
            title: title,
            symbolName: template.symbolName,
            size: template.size,
            permissions: template.permissions,
            isMinimizable: template.isMinimizable
        )
    }
    registry.fallbackDescriptor = websiteDescriptor
    registry.fallback = { id in
        guard let d = websiteDescriptor(id) else { return nil }
        return WidgetInstance.erasing(WebsiteWidget(), descriptor: d)
    }
    return registry
}
