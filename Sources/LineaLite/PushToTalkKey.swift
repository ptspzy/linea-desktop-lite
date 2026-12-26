import AppKit
import Carbon

func resolvePasteKeyCode() -> CGKeyCode {
  let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    ?? TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
  guard let source,
        let rawLayout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
    return 9
  }
  let data = unsafeBitCast(rawLayout, to: CFData.self) as Data
  return data.withUnsafeBytes { rawBuffer -> CGKeyCode in
    guard let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
      return 9
    }
    let keyboardType = UInt32(LMGetKbdType())
    // Check Command-modified plane first so Dvorak-QWERTY ⌘ maps ⌘V to physical QWERTY V (keyCode 9),
    // then fall back to the unshifted plane for layouts without a dedicated Command table.
    let cmdModifierState = UInt32((cmdKey >> 8) & 0xFF)
    for modifierState in [cmdModifierState, 0] {
      for keyCode in ([9] + Array(0..<50)) {
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = UCKeyTranslate(
          ptr,
          UInt16(keyCode),
          UInt16(kUCKeyActionDisplay),
          modifierState,
          keyboardType,
          OptionBits(kUCKeyTranslateNoDeadKeysBit),
          &deadKeyState,
          chars.count,
          &length,
          &chars
        )
        if status == noErr, length == 1, chars[0] == 0x76 || chars[0] == 0x56 {
          return CGKeyCode(keyCode)
        }
      }
    }
    return 9
  }
}

@MainActor
final class PushToTalkKey {
  private var globalMonitor: Any?
  private var localMonitor: Any?
  private var state = PushToTalkState()
  private var customState = CustomShortcutState()
  private var shortcut: PushToTalkShortcut
  private var customShortcut: CustomShortcut?
  private var registeredHotKey: EventHotKeyRef?
  private var hotKeyHandler: EventHandlerRef?
  private let onPress: () -> Void
  private let onRelease: () -> Void
  private let onCancel: () -> Void
  private let onChordCancel: () -> Bool
  var isSuspended = false {
    didSet {
      if !isSuspended {
        resetState()
      }
    }
  }

  var isPressed: Bool {
    state.isPressed || customState.isPressed
  }

  func resetState() {
    state = PushToTalkState()
    customState = CustomShortcutState()
  }

  func unregister() {
    if let globalMonitor {
      NSEvent.removeMonitor(globalMonitor)
      self.globalMonitor = nil
    }
    if let localMonitor {
      NSEvent.removeMonitor(localMonitor)
      self.localMonitor = nil
    }
    if let registeredHotKey {
      UnregisterEventHotKey(registeredHotKey)
      self.registeredHotKey = nil
    }
    if let hotKeyHandler {
      RemoveEventHandler(hotKeyHandler)
      self.hotKeyHandler = nil
    }
    resetState()
  }

  init(
    shortcut: PushToTalkShortcut,
    customShortcut: CustomShortcut?,
    onPress: @escaping () -> Void,
    onRelease: @escaping () -> Void,
    onCancel: @escaping () -> Void,
    onChordCancel: @escaping () -> Bool
  ) {
    self.shortcut = shortcut
    self.customShortcut = customShortcut
    self.onPress = onPress
    self.onRelease = onRelease
    self.onCancel = onCancel
    self.onChordCancel = onChordCancel
  }

  @discardableResult
  func updateShortcut(_ shortcut: PushToTalkShortcut, custom: CustomShortcut? = nil) -> Bool {
    if custom != customShortcut || (custom != nil && registeredHotKey == nil) {
      var replacement: EventHotKeyRef?
      if let custom {
        guard installHotKeyHandler() else { return false }
        let flags = custom.flags
        let modifiers = (flags.contains(.control) ? controlKey : 0)
          | (flags.contains(.option) ? optionKey : 0)
          | (flags.contains(.command) ? cmdKey : 0)
          | (flags.contains(.shift) ? shiftKey : 0)
        guard RegisterEventHotKey(UInt32(custom.keyCode), UInt32(modifiers),
                                  EventHotKeyID(signature: 0x4C494E41, id: 1),
                                  GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive),
                                  &replacement) == noErr else { return false }
      }
      if let registeredHotKey { UnregisterEventHotKey(registeredHotKey) }
      registeredHotKey = replacement
    }
    self.shortcut = shortcut
    customShortcut = custom
    state = PushToTalkState()
    customState = CustomShortcutState()
    return true
  }

  @discardableResult
  func register() -> Bool {
    let bindingReady = updateShortcut(shortcut, custom: customShortcut)
    guard globalMonitor == nil, localMonitor == nil else { return bindingReady }
    let events: NSEvent.EventTypeMask = [
      .flagsChanged,
      .keyDown,
      .leftMouseDown,
      .rightMouseDown,
      .otherMouseDown,
    ]
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
      self?.enqueue(event)
    }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
      self?.enqueue(event)
      return event
    }
    return bindingReady
  }

  private func installHotKeyHandler() -> Bool {
    guard hotKeyHandler == nil else { return true }
    var types = [
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
      guard let event, let context else { return OSStatus(eventNotHandledErr) }
      let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
      let monitor = Unmanaged<PushToTalkKey>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { monitor.handleCustomHotKey(pressed: pressed) }
      return noErr
    }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler) == noErr
  }

  private func handleCustomHotKey(pressed: Bool) {
    guard !isSuspended, let customShortcut else { return }
    switch customState.transition(keyCode: customShortcut.keyCode, type: pressed ? .keyDown : .keyUp,
                                  flags: customShortcut.flags, isRepeat: false, shortcut: customShortcut) {
    case .pressed: onPress()
    case .released: onRelease()
    case nil: break
    }
  }

  nonisolated private func enqueue(_ event: NSEvent) {
    let type = event.type
    let flags = event.modifierFlags
    let keyCode: UInt16 = (type == .keyDown || type == .keyUp || type == .flagsChanged) ? event.keyCode : 0
    let isRepeat = type == .keyDown && event.isARepeat
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        self.handle(keyCode: keyCode, flags: flags, type: type, isRepeat: isRepeat)
      }
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.handle(keyCode: keyCode, flags: flags, type: type, isRepeat: isRepeat)
      }
    }
  }

  private func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags, type: NSEvent.EventType, isRepeat: Bool) {
    guard !isSuspended else { return }
    if type == .keyDown && keyCode == 53 {
      onCancel()
      resetState()
      return
    }
    // If the user presses a non-modifier key or clicks the mouse while holding a modifier-only shortcut
    // (e.g. Right Option + Arrow, Right Command + Click, Right Option + Click), cancel the active hold
    // so releasing the modifier never triggers latched recording.
    if isModifierChordEventType(type) {
      _ = state.handleChordInterrupt(
        eventType: type,
        isRepeat: isRepeat,
        hasCustomShortcut: customShortcut != nil,
        cancelActiveSession: onChordCancel
      )
      return
    }
    guard type == .flagsChanged else { return }
    if let customShortcut {
      if customState.isPressed,
         customState.transition(
           keyCode: keyCode, type: .flagsChanged, flags: flags, isRepeat: false, shortcut: customShortcut
         ) == .released {
        onRelease()
      }
      return
    }
    if let pressed = modifierKeyPressed(
      keyCode: keyCode,
      flags: flags,
      currentlyPressed: state.isPressed,
      shortcut: shortcut
    ) {
      handle(pressed)
    } else if state.isPressed {
      let sideMaskActive = flags.rawValue & shortcut.deviceMask != 0
      let fallbackActive = (flags.rawValue & (shortcut.deviceMask | shortcut.leftDeviceMask)) == 0
        && flags.contains(shortcut.modifierFlag)
      if !sideMaskActive && !fallbackActive {
        // Auto-heal if macOS swallowed the shortcut key-up event across Secure Input or Mission Control.
        handle(false)
      }
    }
  }

  private func handle(_ pressed: Bool) {
    switch state.transition(to: pressed) {
    case .pressed:
      onPress()
    case .released:
      onRelease()
    case nil:
      break
    }
  }
}
