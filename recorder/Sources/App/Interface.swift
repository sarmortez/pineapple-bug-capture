import AppKit
import Carbon.HIToolbox
import Core

/// System-wide shortcuts through Carbon, which needs no Accessibility permission.
final class HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            HotKeys.actions[id.id]?()
            return noErr
        }, 1, &spec, nil, nil)
    }

    static let codes: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I,
        "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9]

    func add(_ text: String, _ action: @escaping () -> Void) -> Bool {
        guard let s = Shortcut(text), let code = Self.codes[s.key] else { return false }
        var mods = 0
        if s.control { mods |= controlKey }; if s.option { mods |= optionKey }; if s.command { mods |= cmdKey }; if s.shift { mods |= shiftKey }
        let id = UInt32(refs.count + 1)
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(code), UInt32(mods), EventHotKeyID(signature: 0x53424321, id: id), GetApplicationEventTarget(), 0, &ref) == noErr else { return false }
        refs.append(ref); Self.actions[id] = action
        return true
    }

    func removeAll() {
        for r in refs { if let r { UnregisterEventHotKey(r) } }
        refs = []; Self.actions = [:]
    }
}
