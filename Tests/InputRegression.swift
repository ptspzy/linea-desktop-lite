import AppKit
import Foundation

func runInputRegressionTests() async throws {
  let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("linea-instance-test-\(UUID()).lock")
  defer { try? FileManager.default.removeItem(at: lockURL) }
  var firstInstance: SingleInstance? = try SingleInstance(lockURL: lockURL)
  do {
    _ = try SingleInstance(lockURL: lockURL)
    preconditionFailure("A second process instance must not acquire the same lock")
  } catch let error as POSIXError {
    precondition(error.code == .EWOULDBLOCK)
  }
  withExtendedLifetime(firstInstance) {}
  firstInstance = nil
  let restartedInstance = try SingleInstance(lockURL: lockURL)
  withExtendedLifetime(restartedInstance) {}
  await MainActor.run {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let delivery = DictationPasteboard()
    _ = setPasteboardText("original", on: board)
    let first = delivery.write("first dictation", to: board)!
    let second = delivery.write("second dictation", to: board)!
    delivery.restore(board, after: first)
    precondition(board.string(forType: .string) == "second dictation")
    delivery.restore(board, after: second)
    precondition(board.string(forType: .string) == "original")
    let third = delivery.write("third dictation", to: board)!
    _ = setPasteboardText("user copied", on: board)
    delivery.restore(board, after: third)
    precondition(board.string(forType: .string) == "user copied")
    let fourth = delivery.write("copy fallback", to: board)!
    delivery.keepCopiedText()
    delivery.restore(board, after: fourth)
    precondition(board.string(forType: .string) == "copy fallback")
    // Oversized clipboard items must skip snapshot capture cleanly instead of hanging main thread.
    let hugeItem = NSPasteboardItem()
    hugeItem.setData(Data(repeating: 0xAB, count: 64), forType: NSPasteboard.PasteboardType("io.github.linea.huge"))
    board.clearContents()
    precondition(board.writeObjects([hugeItem]))
    let capped = PasteboardSnapshot(pasteboard: board, maximumBytes: 32)
    precondition(capped.exceededSizeLimit)
    let afterHuge = setPasteboardText("dictated", on: board)!
    precondition(!capped.restore(to: board, ifUnchangedSince: afterHuge))
    precondition(board.string(forType: .string) == "dictated")

    // Concealed/password-manager clipboard items must NEVER be snapshotted or resurrected.
    let secretItem = NSPasteboardItem()
    secretItem.setString("s3cr3t-passw0rd", forType: .string)
    secretItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    board.clearContents()
    precondition(board.writeObjects([secretItem]))
    let concealedSnapshot = PasteboardSnapshot(pasteboard: board)
    precondition(concealedSnapshot.containsConcealedOrTransient)
    let afterSecret = setPasteboardText("dictated text", on: board, transient: true)!
    precondition(!concealedSnapshot.restore(to: board, ifUnchangedSince: afterSecret))
    precondition(board.string(forType: .string) == "dictated text")

    // Retina screenshot item (compact PNG + huge redundant TIFF): skip redundant TIFF and preserve PNG cleanly.
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
    let hugeTiffBytes = Data(repeating: 0xEE, count: 256)
    let screenshotItem = NSPasteboardItem()
    screenshotItem.setData(pngBytes, forType: .png)
    screenshotItem.setData(hugeTiffBytes, forType: .tiff)
    board.clearContents()
    precondition(board.writeObjects([screenshotItem]))
    let screenshotSnapshot = PasteboardSnapshot(pasteboard: board, maximumBytes: 128)
    precondition(!screenshotSnapshot.exceededSizeLimit)
    let afterShot = setPasteboardText("temporary dictation", on: board, transient: true)!
    precondition(screenshotSnapshot.restore(to: board, ifUnchangedSince: afterShot))
    precondition(board.data(forType: .png) == pngBytes)
    precondition(board.data(forType: .tiff) != hugeTiffBytes)
  }
  let shortcut = CustomShortcut(keyCode: 2, modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue,
                                keyLabel: "D")
  precondition(shortcut.isValid)
  precondition(shortcut.title == "Ctrl+Option+D")
  precondition(applyWorkspaceVocabulary(to: "模型使用鲲三 A S R", entries: defaultDeveloperVocabulary) == "模型使用Qwen3-ASR")
  precondition(NSEvent.ModifierFlags.option.rawValue & PushToTalkShortcut.rightOption.deviceMask == 0)
  precondition((NSEvent.ModifierFlags.option.rawValue | 0x40) & PushToTalkShortcut.rightOption.deviceMask != 0)
  // macOS screenshot shortcuts (Cmd+Shift+3/4/5 -> keyCodes 20/21/23) are blocked; Cmd+Shift+F/H/G (3/4/5) remain valid.
  for screenshotCode: UInt16 in [20, 21, 23] {
    precondition(!CustomShortcut(keyCode: screenshotCode, modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue, keyLabel: "Shot").isValid)
  }
  for validLetterCode: UInt16 in [3, 4, 5] {
    precondition(CustomShortcut(keyCode: validLetterCode, modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue, keyLabel: "Key").isValid)
  }
  // Modifier-only shortcut rejects chords with unrelated modifiers held and supports virtual/KVM fallback.
  let rightOptFlags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | PushToTalkShortcut.rightOption.deviceMask)
  let cmdPlusRightOptFlags = NSEvent.ModifierFlags(rawValue: rightOptFlags.rawValue | NSEvent.ModifierFlags.command.rawValue)
  precondition(modifierKeyPressed(keyCode: 61, flags: cmdPlusRightOptFlags, currentlyPressed: false, shortcut: .rightOption) == nil)
  precondition(modifierKeyPressed(keyCode: 61, flags: rightOptFlags, currentlyPressed: false, shortcut: .rightOption) == true)
  precondition(modifierKeyPressed(keyCode: 61, flags: .option, currentlyPressed: false, shortcut: .rightOption) == true, "Virtual/KVM fallback without side bits")
  let leftOptFlags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | PushToTalkShortcut.rightOption.leftDeviceMask)
  precondition(modifierKeyPressed(keyCode: 61, flags: leftOptFlags, currentlyPressed: false, shortcut: .rightOption) == false)
  precondition(!CustomShortcut(keyCode: 9, modifiers: NSEvent.ModifierFlags.command.rawValue,
                              keyLabel: "V").isValid)
  precondition(!CustomShortcut(keyCode: 2, modifiers: 0, keyLabel: "D").isValid)
  precondition(!CustomShortcut(keyCode: 53, modifiers: shortcut.modifiers, keyLabel: "Escape").isValid)
  var state = CustomShortcutState()
  precondition(state.transition(keyCode: 2, type: .keyDown, flags: shortcut.flags,
                                isRepeat: false, shortcut: shortcut) == .pressed)
  precondition(state.transition(keyCode: 2, type: .keyDown, flags: shortcut.flags,
                                isRepeat: true, shortcut: shortcut) == nil)
  precondition(state.transition(keyCode: 58, type: .flagsChanged, flags: .control,
                                isRepeat: false, shortcut: shortcut) == .released)
  precondition(state.transition(keyCode: 2, type: .keyUp, flags: [],
                                isRepeat: false, shortcut: shortcut) == nil)
  precondition(state.transition(keyCode: 2, type: .keyDown, flags: [.control, .option, .shift],
                                isRepeat: false, shortcut: shortcut) == nil)
  precondition(state.transition(keyCode: 2, type: .keyDown, flags: shortcut.flags,
                                isRepeat: false, shortcut: shortcut) == .pressed)
  precondition(state.transition(keyCode: 2, type: .keyUp, flags: shortcut.flags,
                                isRepeat: false, shortcut: shortcut) == .released)
  for subrole in [nil, "AXTextField", "AXUnknown"] {
    precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
      modifiers: [], secureInput: false, focusedSubrole: subrole) == nil,
      "Missing AX focus metadata must not block current-cursor dictation")
  }
  precondition(automaticPasteBlockReason(allowInsertion: false, accessibilityTrusted: true,
    modifiers: [], secureInput: false, focusedSubrole: nil) == "retry-copy-only")
  precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: false,
    modifiers: [], secureInput: false, focusedSubrole: nil) == "accessibility-not-trusted")
  for modifier: NSEvent.ModifierFlags in [.option, .control, .command, .shift] {
    precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
      modifiers: modifier, secureInput: false, focusedSubrole: nil) == "modifiers-still-held")
  }
  precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
    modifiers: [], secureInput: true, focusedSubrole: nil) == "secure-field")
  precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
    modifiers: [], secureInput: false, focusedSubrole: "AXSecureTextField") == "secure-field")
  precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
    modifiers: [], secureInput: false, focusedSubrole: nil, targetPID: 100, frontmostPID: 200) == "target-app-changed")
  precondition(automaticPasteBlockReason(allowInsertion: true, accessibilityTrusted: true,
    modifiers: [], secureInput: false, focusedSubrole: nil, targetPID: 100, frontmostPID: 100) == nil)

  // Round 2 regressions: direct Accessibility insertion allowlist & role/multiline guards.
  precondition(shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.TextEdit", role: "AXTextArea", subrole: nil, text: "第一行\n第二行"
  ))
  precondition(shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.Notes", role: "AXTextField", subrole: nil, text: "单行标题"
  ))
  precondition(!shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.Notes", role: "AXTextField", subrole: nil, text: "多行\n内容"
  ), "single-line AXTextField must fall back to Cmd+V for multiline text")
  precondition(!shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.TextEdit", role: "AXWebArea", subrole: nil, text: "hello"
  ), "AXWebArea must not use direct AX insertion")
  precondition(!shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.mail", role: "AXTextArea", subrole: nil, text: "hello"
  ), "Mail must use Cmd+V instead of direct AX insertion")
  precondition(!shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.spotlight", role: "AXSearchField", subrole: nil, text: "hello"
  ), "Spotlight must use Cmd+V instead of direct AX insertion")
  precondition(!shouldAttemptDirectAccessibilityInsertion(
    bundleIdentifier: "com.apple.TextEdit", role: "AXTextField", subrole: kAXSecureTextFieldSubrole as String, text: "secret"
  ), "secure subrole must block direct AX insertion")

  // Modifier-chord cancellation: holding Right Option + pressing Arrow cancels without latching on release.
  var chordState = PushToTalkState()
  precondition(chordState.transition(to: true) == .pressed)
  precondition(chordState.cancelActiveHoldForChord())
  precondition(!chordState.cancelActiveHoldForChord())
  precondition(chordState.transition(to: false) == nil, "releasing chord-cancelled modifier must not trigger .released/latch")
  precondition(chordState.transition(to: true) == .pressed && chordState.transition(to: false) == .released, "next standalone modifier press works normally")

  // Mouse-click chord protection: Right Command/Option + Left/Right/Other click cancels active hold without latching.
  for chordType: NSEvent.EventType in [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
    precondition(isModifierChordEventType(chordType), "\(chordType) must qualify as a modifier chord event")
  }
  for nonChordType: NSEvent.EventType in [.flagsChanged, .leftMouseUp, .rightMouseUp, .mouseMoved, .scrollWheel] {
    precondition(!isModifierChordEventType(nonChordType), "\(nonChordType) must not cancel modifier holds")
  }
  for clickType: NSEvent.EventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown] {
    var mouseChord = PushToTalkState()
    var dictationState = DictationShortcutState()
    var cancelCalls = 0
    precondition(mouseChord.transition(to: true) == .pressed)
    precondition(dictationState.press(at: 10.0) == .start)
    precondition(mouseChord.handleChordInterrupt(eventType: clickType, hasCustomShortcut: false) {
      cancelCalls += 1
      dictationState.reset()
      return true
    })
    precondition(cancelCalls == 1 && mouseChord.chordCancelled)
    // Duplicate clicks during the same hold must not re-invoke cancelActiveSession.
    precondition(!mouseChord.handleChordInterrupt(eventType: clickType, hasCustomShortcut: false) {
      cancelCalls += 1
      return true
    })
    precondition(cancelCalls == 1)
    // Releasing the modifier shortly after a mouse click must NEVER trigger .released or latched recording.
    precondition(mouseChord.transition(to: false) == nil)
    precondition(!dictationState.isLatched && !dictationState.wantsRecording)
    // Next standalone modifier tap/hold works normally.
    precondition(mouseChord.transition(to: true) == .pressed && mouseChord.transition(to: false) == .released)
  }
  // Custom shortcuts, inactive/latched holds, and declined cancellations must ignore mouse clicks.
  var customModeState = PushToTalkState()
  precondition(customModeState.transition(to: true) == .pressed)
  var unexpectedCancels = 0
  precondition(!customModeState.handleChordInterrupt(eventType: .leftMouseDown, hasCustomShortcut: true) {
    unexpectedCancels += 1
    return true
  })
  precondition(unexpectedCancels == 0 && !customModeState.chordCancelled)
  precondition(customModeState.transition(to: false) == .released)

  var idleClickState = PushToTalkState()
  precondition(!idleClickState.handleChordInterrupt(eventType: .leftMouseDown, hasCustomShortcut: false) {
    unexpectedCancels += 1
    return true
  })
  precondition(unexpectedCancels == 0)

  var longHoldState = PushToTalkState()
  precondition(longHoldState.transition(to: true) == .pressed)
  precondition(!longHoldState.handleChordInterrupt(eventType: .leftMouseDown, hasCustomShortcut: false) { false })
  precondition(!longHoldState.chordCancelled && longHoldState.transition(to: false) == .released)

  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("retry.wav")
  let now = Date(timeIntervalSince1970: 1_000)
  let recovery = CaptureRecovery()
  precondition(recovery.available(at: now) == nil)
  try Data([1, 2, 3]).write(to: url)
  recovery.retain(url: url, duration: 32, now: now, appName: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92")
  precondition(recovery.available(at: now)?.duration == 32)
  precondition(recovery.available(at: now)?.appName == "Cursor")
  precondition(recovery.available(at: now)?.bundleIdentifier == "com.todesktop.230313mzl4w4u92")
  let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
  precondition(permissions == 0o600)
  precondition(recovery.available(at: now.addingTimeInterval(599)) != nil)
  precondition(recovery.available(at: now.addingTimeInterval(600)) == nil)
  precondition(!FileManager.default.fileExists(atPath: url.path))
  try Data([1]).write(to: url)
  recovery.retain(url: url, duration: 1, now: now)
  recovery.discard(ifMatching: directory.appendingPathComponent("different.wav"))
  precondition(recovery.available(at: now) != nil)
  recovery.discard(ifMatching: url)
  precondition(recovery.available(at: now) == nil)
  let log = directory.appendingPathComponent("linea-lite-process-test.log.stderr")
  try Data([1]).write(to: log)
  try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-601)], ofItemAtPath: log.path)
  removeStaleCaptureFiles(in: directory, now: now)
  precondition(!FileManager.default.fileExists(atPath: log.path))
  let cancelStarted = ProcessInfo.processInfo.systemUptime
  let processTask = Task.detached {
    try processOutput(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], timeout: 10)
  }
  try await Task.sleep(for: .milliseconds(50))
  processTask.cancel()
  do {
    _ = try await processTask.value
    preconditionFailure("Cancelled recognition process must not finish as a success")
  } catch is CancellationError {
    precondition(ProcessInfo.processInfo.systemUptime - cancelStarted < 2, "Cancellation must stop work promptly")
  }
  print("PASS: custom shortcuts, current-cursor delivery and private retry lifecycle")
}
