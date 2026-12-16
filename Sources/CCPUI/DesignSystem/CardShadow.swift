// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import AppKit
import SwiftUI

/// The soft shadow under a card, drawn from the card's outline alone.
///
/// SwiftUI's `.shadow` takes its shape from whatever the view is showing, so a
/// shadow around live glass is worked out again whenever anything in the panel
/// redraws. With a panel full of cards that held scrolling to 60 updates a
/// second on a 120 Hz screen. A layer with a `shadowPath` already knows its
/// shape, and costs nothing until the card changes size.
///
/// Only the part outside the card is drawn. The card is glass, so a shadow
/// left whole underneath would darken it from behind.
struct CardShadow: NSViewRepresentable {
    var color: Color
    var radius: CGFloat
    var y: CGFloat
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> ShadowView { ShadowView() }

    func updateNSView(_ view: ShadowView, context: Context) {
        view.apply(color: NSColor(color), radius: radius, y: y, cornerRadius: cornerRadius)
    }

    final class ShadowView: NSView {
        private var cornerRadius: CGFloat = 0
        private var tracedSize: CGSize = .zero
        private let outside = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            outside.fillRule = .evenOdd
            layer?.mask = outside
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        // Top-left origin, so a positive y falls below the card as it does in SwiftUI.
        override var isFlipped: Bool { true }

        // Decoration: clicks belong to the card and to what is behind the panel.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(color: NSColor, radius: CGFloat, y: CGFloat, cornerRadius: CGFloat) {
            guard let layer else { return }
            // The colour carries its own alpha, so the layer adds none.
            layer.shadowColor = color.cgColor
            layer.shadowOpacity = 1
            layer.shadowRadius = radius
            layer.shadowOffset = CGSize(width: 0, height: y)
            self.cornerRadius = cornerRadius
            tracedSize = .zero
            trace()
        }

        // SwiftUI sets the frame straight through here as a card is resized.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            trace()
        }

        private func trace() {
            guard let layer, bounds.size != tracedSize else { return }
            tracedSize = bounds.size
            let card = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .path(in: bounds).cgPath
            // Past three radii a shadow has faded to nothing.
            let reach = layer.shadowRadius * 3 + abs(layer.shadowOffset.height)
            let halo = CGMutablePath()
            halo.addRect(bounds.insetBy(dx: -reach, dy: -reach))
            halo.addPath(card)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.shadowPath = card
            outside.path = halo
            CATransaction.commit()
        }
    }
}
