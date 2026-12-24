import AppKit

struct CustomShortcut: Codable, Equatable {
  let keyCode: UInt16
  let modifiers: UInt
  let keyLabel: String

  var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
  var title: String {
    [(NSEvent.ModifierFlags.control, "Ctrl"), (.option, "Option"), (.shift, "Shift"), (.command, "Cmd")]
      .filter { flags.contains($0.0) }.map(\.1).joined(separator: "+") + "+" + keyLabel
  }

  var isValid: Bool {
    let allowed: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    guard modifiers == flags.intersection(allowed).rawValue,
          !flags.intersection([.control, .option, .command]).isEmpty,
          keyCode < 128, ![53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode),
          !keyLabel.isEmpty, keyLabel.count <= 16,
          !keyLabel.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { return false }
    // Common editing/system shortcuts must remain available in the target application.
    if flags == .command && [0, 6, 7, 8, 9, 12, 13, 48, 49].contains(keyCode) { return false }
    // macOS Screenshot shortcuts: Cmd+Shift+3 (20), Cmd+Shift+4 (21), Cmd+Shift+5 (23).
    if flags == [.command, .shift] && [20, 21, 23].contains(keyCode) { return false }
    if flags == [.control, .command] && keyCode == 12 { return false }
    return true
  }
}

struct CustomShortcutState {
  private(set) var isPressed = false

  mutating func transition(
    keyCode: UInt16, type: NSEvent.EventType, flags: NSEvent.ModifierFlags,
    isRepeat: Bool, shortcut: CustomShortcut
  ) -> PushToTalkTransition? {
    let held = flags.intersection([.control, .option, .shift, .command])
    if isPressed && ((type == .keyUp && keyCode == shortcut.keyCode)
      || (type == .flagsChanged && !held.isSuperset(of: shortcut.flags))) {
      isPressed = false
      return .released
    }
    if !isPressed && type == .keyDown && !isRepeat && keyCode == shortcut.keyCode
      && held == shortcut.flags && shortcut.isValid {
      isPressed = true
      return .pressed
    }
    return nil
  }
}

enum PushToTalkTransition {
  case pressed
  case released
}

enum PushToTalkShortcut: String, CaseIterable {
  case rightOption
  case rightControl
  case rightCommand

  var title: String {
    switch self {
    case .rightOption: "Right Option"
    case .rightControl: "Right Control"
    case .rightCommand: "Right Command"
    }
  }

  var keyCode: UInt16 {
    switch self {
    case .rightOption: 61
    case .rightControl: 62
    case .rightCommand: 54
    }
  }

  // Device-side masks from IOKit/IOLLEvent.h distinguish the two modifier keys.
  var deviceMask: UInt {
    switch self {
    case .rightOption: 0x40
    case .rightControl: 0x2000
    case .rightCommand: 0x10
    }
  }

  var leftDeviceMask: UInt {
    switch self {
    case .rightOption: 0x20
    case .rightControl: 0x01
    case .rightCommand: 0x08
    }
  }

  var modifierFlag: NSEvent.ModifierFlags {
    switch self {
    case .rightOption: .option
    case .rightControl: .control
    case .rightCommand: .command
    }
  }
}

func modifierKeyPressed(
  keyCode: UInt16,
  isPressed: Bool,
  shortcut: PushToTalkShortcut
) -> Bool? {
  keyCode == shortcut.keyCode ? isPressed : nil
}

/// Evaluates a `flagsChanged` event for a modifier-only push-to-talk shortcut:
/// - Distinguishes right vs left modifier using IOKit device masks (with fallback for virtual/KVM keyboards).
/// - Rejects starting a press when other unrelated modifiers (Cmd/Ctrl/Option/Shift) are simultaneously held.
func modifierKeyPressed(
  keyCode: UInt16,
  flags: NSEvent.ModifierFlags,
  currentlyPressed: Bool,
  shortcut: PushToTalkShortcut
) -> Bool? {
  guard keyCode == shortcut.keyCode else { return nil }
  let raw = flags.rawValue
  let hasSideSpecificBits = (raw & (shortcut.deviceMask | shortcut.leftDeviceMask)) != 0
  let isDown = hasSideSpecificBits
    ? (raw & shortcut.deviceMask) != 0
    : flags.contains(shortcut.modifierFlag)
  if isDown && !currentlyPressed {
    let unrelated = flags.intersection([.command, .control, .option, .shift]).subtracting(shortcut.modifierFlag)
    if !unrelated.isEmpty || (hasSideSpecificBits && (raw & shortcut.leftDeviceMask) != 0) {
      return nil
    }
  }
  return isDown
}

/// Returns true for event types that turn a held modifier-only shortcut into a chord
/// (e.g. Right Option + Arrow, Right Command + Click opening a browser tab, Right Option + Click for multi-cursor).
func isModifierChordEventType(_ type: NSEvent.EventType) -> Bool {
  switch type {
  case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
    true
  default:
    false
  }
}

struct PushToTalkState {
  private(set) var isPressed = false
  private(set) var chordCancelled = false

  mutating func transition(to pressed: Bool) -> PushToTalkTransition? {
    guard pressed != isPressed else { return nil }
    isPressed = pressed
    if pressed {
      chordCancelled = false
      return .pressed
    }
    if chordCancelled {
      chordCancelled = false
      return nil
    }
    return .released
  }

  /// Marks an active modifier hold as part of a keyboard or mouse chord
  /// (e.g. Right Option + Left Arrow, Right Command + Click)
  /// so releasing the modifier does not latch recording. Returns `true` if a live hold was cancelled.
  mutating func cancelActiveHoldForChord() -> Bool {
    guard isPressed, !chordCancelled else { return false }
    chordCancelled = true
    return true
  }

  /// Evaluates a keyboard or mouse-click event while a modifier-only shortcut may be held.
  /// Calls `cancelActiveSession` only when using a modifier-only shortcut with an active, uncancelled hold.
  /// Returns `true` if the active hold was cancelled.
  @discardableResult
  mutating func handleChordInterrupt(
    eventType: NSEvent.EventType,
    isRepeat: Bool = false,
    hasCustomShortcut: Bool = false,
    cancelActiveSession: () -> Bool
  ) -> Bool {
    guard !hasCustomShortcut,
          isModifierChordEventType(eventType),
          !isRepeat,
          isPressed,
          !chordCancelled,
          cancelActiveSession() else {
      return false
    }
    return cancelActiveHoldForChord()
  }
}

enum DictationShortcutAction {
  case start
  case continueRecording
  case stop
}

struct DictationShortcutState {
  private static let tapThreshold = 0.6
  private var pressedAt: Double?
  private(set) var isLatched = false

  var wantsRecording: Bool {
    pressedAt != nil || isLatched
  }

  mutating func press(at time: Double) -> DictationShortcutAction {
    if isLatched {
      isLatched = false
      pressedAt = nil
      return .stop
    }
    pressedAt = time
    return .start
  }

  mutating func release(at time: Double) -> DictationShortcutAction? {
    guard let pressedAt else { return nil }
    self.pressedAt = nil
    if max(0, time - pressedAt) < Self.tapThreshold {
      isLatched = true
      return .continueRecording
    }
    return .stop
  }

  mutating func reset() {
    pressedAt = nil
    isLatched = false
  }
}
