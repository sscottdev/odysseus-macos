import Carbon.HIToolbox
import Foundation

/// One system-wide hotkey through Carbon `RegisterEventHotKey` (no Accessibility permission
/// needed). Defaults to ⌥Space; override with `defaults write <domain> quickChatHotKey
/// -dict keyCode <virtual key> modifiers <Carbon mask>` (cmdKey 256, shiftKey 512, optionKey 2048, controlKey 4096).
@MainActor
enum GlobalHotKey {
    static let defaultsKey = "quickChatHotKey"
    nonisolated(unsafe) private static var action: (() -> Void)?
    private static var ref: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    static var configured: (keyCode: UInt32, modifiers: UInt32) {
        let d = UserDefaults.standard.dictionary(forKey: defaultsKey)
        return (UInt32(d?["keyCode"] as? Int ?? kVK_Space), UInt32(d?["modifiers"] as? Int ?? optionKey))
    }

    static func register(_ run: @escaping () -> Void) {
        unregister()
        action = run
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { GlobalHotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handler)
        let (code, mods) = configured
        RegisterEventHotKey(code, mods, EventHotKeyID(signature: OSType(0x4F445953), id: 1),  // 'ODYS'
                            GetApplicationEventTarget(), 0, &ref)
    }

    static func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        ref = nil
        handler = nil
    }
}
