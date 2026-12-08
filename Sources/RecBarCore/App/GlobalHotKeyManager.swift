import Carbon
import Foundation

private func recBarCarbonHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let box = Unmanaged<HotKeyCallbackBox>.fromOpaque(userData).takeUnretainedValue()
    box.fire()
    return noErr
}

private final class HotKeyCallbackBox: @unchecked Sendable {
    let handler: @Sendable () -> Void

    init(handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    func fire() {
        handler()
    }
}

@MainActor
public final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var callbackBox: HotKeyCallbackBox?
    private let onTrigger: @MainActor () -> Void

    public init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            registerDefaultHotKeyIfNeeded()
        } else {
            unregister()
        }
    }

    /// Registers Option + Command + R (`⌥⌘R`) system-wide without requiring Accessibility permissions.
    public func registerDefaultHotKeyIfNeeded() {
        guard hotKeyRef == nil else { return }

        let triggerCallback = onTrigger
        let box = HotKeyCallbackBox {
            Task { @MainActor in
                triggerCallback()
            }
        }
        self.callbackBox = box

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(box).toOpaque()
        var installedHandler: EventHandlerRef?
        let statusHandler = InstallEventHandler(
            GetApplicationEventTarget(),
            recBarCarbonHotKeyCallback,
            1,
            &eventType,
            selfPtr,
            &installedHandler
        )
        if statusHandler == noErr {
            self.eventHandlerRef = installedHandler
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x52434252), id: 1) // 'RCBR'
        var registeredRef: EventHotKeyRef?
        let modifiers = UInt32(cmdKey | optionKey)
        let keyCode = UInt32(kVK_ANSI_R)

        let statusReg = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &registeredRef
        )
        if statusReg == noErr {
            self.hotKeyRef = registeredRef
        }
    }

    public func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        callbackBox = nil
    }
}
