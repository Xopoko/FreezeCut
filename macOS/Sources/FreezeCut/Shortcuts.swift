import Carbon.HIToolbox

@MainActor
final class Shortcuts {
    private var handler: EventHandlerRef?
    private var keys: [EventHotKeyRef] = []
    private var held = Set<UInt32>()
    private(set) var screenKeys = ""
    private(set) var regionKeys = ""
    private let capture: (Bool) -> Void

    init(capture: @escaping (Bool) -> Void) { self.capture = capture }

    func install(systemRegion: Bool) -> String? {
        stop()
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x46724374 else { return OSStatus(eventNotHandledErr) }
            let id = key.id
            let released = GetEventKind(event) == kEventHotKeyReleased
            MainActor.assumeIsolated {
                let owner = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                if released {
                    owner.held.remove(id)
                } else if owner.held.insert(id).inserted {
                    owner.capture(id == 2)
                }
            }
            return noErr
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)

        func register(_ code: Int, modifiers: Int, id: UInt32, exclusive: Bool = false) -> Bool {
            var key: EventHotKeyRef?
            let hotkey = EventHotKeyID(signature: 0x46724374, id: id)
            guard status == noErr, RegisterEventHotKey(UInt32(code), UInt32(modifiers), hotkey, target,
                    exclusive ? OptionBits(kEventHotKeyExclusive) : 0, &key) == noErr, let key else { return false }
            keys.append(key)
            return true
        }

        let modifiers = cmdKey | optionKey | shiftKey
        let full = register(kVK_ANSI_1, modifiers: modifiers, id: 1)
        let region = systemRegion
            ? !Self.systemUsesRegion && register(kVK_ANSI_5, modifiers: cmdKey | shiftKey, id: 2, exclusive: true)
            : register(kVK_ANSI_2, modifiers: modifiers, id: 2)
        screenKeys = full ? "⌘⌥⇧1" : ""
        regionKeys = region ? (systemRegion ? "⌘⇧5" : "⌘⌥⇧2") : ""
        if systemRegion && !region {
            return L("⌘⇧5 is unavailable. Disable Screenshot and recording options in System Settings → Keyboard → Keyboard Shortcuts → Screenshots, then restart FreezeCut.")
        }
        return full && region ? nil : L("Some shortcuts could not be registered. You can still capture from the FreezeCut window.")
    }

    private static var systemUsesRegion: Bool {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr, let array = result?.takeRetainedValue() else { return false }
        let entries = array as NSArray
        for case let entry as NSDictionary in entries {
            if entry[kHISymbolicHotKeyEnabled] as? Bool == true,
               entry[kHISymbolicHotKeyCode] as? Int == kVK_ANSI_5,
               entry[kHISymbolicHotKeyModifiers] as? Int == cmdKey | shiftKey { return true }
        }
        return false
    }

    func stop() {
        for key in keys { UnregisterEventHotKey(key) }
        keys.removeAll()
        held.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
