// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Control Center Pro contributors

import Foundation
import ObjectiveC

/// The built-in keyboard's backlight: its level, macOS's own automatic
/// brightness, and word when either changes.
///
/// The seam a test stands a fake in for: a test should never move the real
/// light.
@MainActor
public protocol KeyboardBacklightSource: AnyObject {
    /// 0...1.
    var brightness: Double { get }
    /// Whether the write was accepted. macOS fades to the new level, so a
    /// read straight after may still report the old one.
    func setBrightness(_ value: Double) -> Bool
    var isAutoBrightnessEnabled: Bool { get }
    func setAutoBrightness(_ isEnabled: Bool) -> Bool
    /// Called on the main actor after the level or the automatic setting
    /// changes, whoever changed it: the keys, Control Center, or this app.
    var onChange: (@MainActor () -> Void)? { get set }
}

/// The real one, over CoreBrightness's private `KeyboardBrightnessClient`.
///
/// There is no public API for the keyboard light, so the class and each method
/// are resolved at runtime. The initializer fails when the framework, the
/// class, a method, or a built-in backlit keyboard is missing, and the card
/// shows its unavailable state instead.
@MainActor
public final class LiveKeyboardBacklightSource: KeyboardBacklightSource {
    private typealias CopyIDsFunction = @convention(c) (NSObject, Selector) -> Unmanaged<AnyObject>?
    private typealias KeyboardBoolFunction = @convention(c) (NSObject, Selector, UInt64) -> Bool
    private typealias GetBrightnessFunction = @convention(c) (NSObject, Selector, UInt64) -> Float
    private typealias SetBrightnessFunction = @convention(c)
        (NSObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    private typealias SetAutoFunction = @convention(c) (NSObject, Selector, Bool, UInt64) -> Bool
    private typealias NotificationBlock = @convention(block) (AnyObject?, AnyObject?) -> Void
    private typealias RegisterFunction = @convention(c)
        (NSObject, Selector, NSArray, UInt64, NotificationBlock) -> Void
    private typealias UnregisterFunction = @convention(c) (NSObject, Selector) -> Void

    private static let getSelector = NSSelectorFromString("brightnessForKeyboard:")
    private static let setSelector = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")
    private static let isAutoSelector = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private static let setAutoSelector = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
    private static let registerSelector = NSSelectorFromString("registerNotificationForKeys:keyboardID:block:")
    private static let unregisterSelector = NSSelectorFromString("unregisterKeyboardNotificationBlock")
    /// The client's preference keys for the level and the automatic setting.
    private static let watchedKeys = ["KeyboardBacklightBrightness", "KeyboardBacklightABEnabled"]
    /// Milliseconds of fade on a write: quick enough to feel direct, long
    /// enough not to flash.
    private static let fadeMilliseconds: Int32 = 150

    private let client: NSObject
    private let keyboardID: UInt64
    private let getBrightness: GetBrightnessFunction
    private let setBrightnessValue: SetBrightnessFunction
    private let isAuto: KeyboardBoolFunction
    private let setAuto: SetAutoFunction
    private let register: RegisterFunction
    private let unregister: UnregisterFunction
    private var isRegistered = false

    public var onChange: (@MainActor () -> Void)? {
        didSet { updateRegistration() }
    }

    public init?() {
        guard let framework = Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework"),
              framework.load(),
              let clientClass = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type
        else { return nil }
        let client = clientClass.init()
        let copySelector = NSSelectorFromString("copyKeyboardBacklightIDs")
        let builtInSelector = NSSelectorFromString("isKeyboardBuiltIn:")
        guard let copyIDs = Self.implementation(client, copySelector, as: CopyIDsFunction.self),
              let isBuiltIn = Self.implementation(client, builtInSelector, as: KeyboardBoolFunction.self),
              let getBrightness = Self.implementation(client, Self.getSelector, as: GetBrightnessFunction.self),
              let setBrightness = Self.implementation(client, Self.setSelector, as: SetBrightnessFunction.self),
              let isAuto = Self.implementation(client, Self.isAutoSelector, as: KeyboardBoolFunction.self),
              let setAuto = Self.implementation(client, Self.setAutoSelector, as: SetAutoFunction.self),
              let register = Self.implementation(client, Self.registerSelector, as: RegisterFunction.self),
              let unregister = Self.implementation(client, Self.unregisterSelector, as: UnregisterFunction.self),
              let ids = copyIDs(client, copySelector)?.takeRetainedValue() as? [NSNumber],
              let keyboardID = ids.map(\.uint64Value).first(where: {
                  isBuiltIn(client, builtInSelector, $0)
              })
        else { return nil }
        self.client = client
        self.keyboardID = keyboardID
        self.getBrightness = getBrightness
        self.setBrightnessValue = setBrightness
        self.isAuto = isAuto
        self.setAuto = setAuto
        self.register = register
        self.unregister = unregister
    }

    public var brightness: Double {
        Double(getBrightness(client, Self.getSelector, keyboardID))
    }

    public func setBrightness(_ value: Double) -> Bool {
        let clamped = Float(min(max(value, 0), 1))
        return setBrightnessValue(client, Self.setSelector, clamped, Self.fadeMilliseconds, true, keyboardID)
    }

    public var isAutoBrightnessEnabled: Bool {
        isAuto(client, Self.isAutoSelector, keyboardID)
    }

    public func setAutoBrightness(_ isEnabled: Bool) -> Bool {
        setAuto(client, Self.setAutoSelector, isEnabled, keyboardID)
    }

    /// The client calls its block on a private queue, once per changed key,
    /// for writes from any process. One block per client, so registering
    /// again replaces it.
    private func updateRegistration() {
        if onChange != nil, !isRegistered {
            let block: NotificationBlock = { [weak self] _, _ in
                Task { @MainActor in self?.onChange?() }
            }
            register(client, Self.registerSelector, Self.watchedKeys as NSArray, keyboardID, block)
            isRegistered = true
        } else if onChange == nil, isRegistered {
            unregister(client, Self.unregisterSelector)
            isRegistered = false
        }
    }

    private static func implementation<Function>(
        _ object: NSObject,
        _ selector: Selector,
        as type: Function.Type
    ) -> Function? {
        guard let cls = object_getClass(object),
              let method = class_getInstanceMethod(cls, selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }
}
