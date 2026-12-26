import AppKit
import ApplicationServices

/// Reads active window title, open document URL, non-secure focused input snippet (<= 400 chars),
/// selected text (for Voice-to-Edit), and optional caret/input anchor rect in ONE batched AX IPC pass.
func fetchFocusedContextAndAnchor(
  processID: pid_t,
  appName: String?,
  bundleIdentifier: String?,
  isSecure: Bool,
  wantAnchor: Bool,
  primaryScreenHeight: CGFloat?,
  includeSelectedText: Bool = true,
  includeSurroundingText: Bool = true
) -> (context: CapturedContextSnapshot, anchorRect: NSRect?) {
  let app = AXUIElementCreateApplication(processID)
  // Electron apps (Cursor/VS Code/Slack/Feishu/WeChat) routinely take 60-130 ms for AX IPC.
  AXUIElementSetMessagingTimeout(app, 0.15)

  var windowTitle: String?
  var documentPath: String?
  if !isSecure {
    var windowValue: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowValue) == .success,
       let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() {
      let window = unsafeBitCast(windowValue, to: AXUIElement.self)
      AXUIElementSetMessagingTimeout(window, 0.15)
      let windowAttrs = [kAXTitleAttribute as CFString, kAXDocumentAttribute as CFString] as CFArray
      var windowValues: CFArray?
      if AXUIElementCopyMultipleAttributeValues(window, windowAttrs, [], &windowValues) == .success,
         let values = windowValues as? [Any] {
        if values.count > 0, let title = values[0] as? String {
          let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
          if !trimmed.isEmpty { windowTitle = String(trimmed.prefix(160)) }
        }
        if values.count > 1, let rawDoc = values[1] as? String {
          if let docURL = URL(string: rawDoc), docURL.isFileURL {
            documentPath = docURL.path
          } else if rawDoc.hasPrefix("/") {
            documentPath = rawDoc
          }
        }
      }
    }
  }

  var surroundingText: String?
  var selectedText: String?
  var anchorRect: NSRect?
  var focusedValue: CFTypeRef?
  if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
     let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() {
    let element = unsafeBitCast(focusedValue, to: AXUIElement.self)
    AXUIElementSetMessagingTimeout(element, 0.15)

    let elemAttrs = [
      kAXRoleAttribute as CFString,
      kAXSubroleAttribute as CFString,
      kAXSelectedTextRangeAttribute as CFString,
      kAXSelectedTextAttribute as CFString,
      kAXNumberOfCharactersAttribute as CFString,
      kAXPositionAttribute as CFString,
      kAXSizeAttribute as CFString,
    ] as CFArray
    var elemValues: CFArray?
    var role: String?
    var subrole: String?
    var rangeValue: CFTypeRef?
    var rawSelectedText: String?
    var charCount: Int?
    var posValue: CFTypeRef?
    var sizeValue: CFTypeRef?

    if AXUIElementCopyMultipleAttributeValues(element, elemAttrs, [], &elemValues) == .success,
       let array = elemValues as? [AnyObject], array.count == 7 {
      role = array[0] as? String
      subrole = array[1] as? String
      if CFGetTypeID(array[2]) == AXValueGetTypeID() { rangeValue = array[2] }
      rawSelectedText = array[3] as? String
      charCount = (array[4] as? NSNumber)?.intValue
      if CFGetTypeID(array[5]) == AXValueGetTypeID() { posValue = array[5] }
      if CFGetTypeID(array[6]) == AXValueGetTypeID() { sizeValue = array[6] }
    } else {
      var rVal: CFTypeRef?
      if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rVal) == .success {
        rangeValue = rVal
      }
    }

    if !isSecure {
      let isSecureField = role == "AXSecureTextField"
        || subrole == (kAXSecureTextFieldSubrole as String)
      if !isSecureField {
        if includeSelectedText, let rawSelectedText {
          let trimmedSel = rawSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
          if trimmedSel.count >= 2 && trimmedSel.count <= 4_000 {
            selectedText = trimmedSel
          }
        }
        // Prefer an O(1) caret-centered text slice, clamped against charCount so EOF carets succeed!
        if includeSurroundingText, let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() {
          var selected = CFRange(location: 0, length: 0)
          if AXValueGetValue(unsafeBitCast(rangeValue, to: AXValue.self), .cfRange, &selected),
             selected.location >= 0 {
            let startLoc = max(0, selected.location - 260)
            let desiredEnd = selected.location + max(0, selected.length) + 160
            let clampedEnd = charCount.map { min(desiredEnd, max(0, $0)) } ?? desiredEnd
            let length = min(420, max(0, clampedEnd - startLoc))
            if length > 0 {
              var sliceRange = CFRange(location: startLoc, length: length)
              if let axSlice = AXValueCreate(.cfRange, &sliceRange) {
                var sliceText: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                  element,
                  kAXStringForRangeParameterizedAttribute as CFString,
                  axSlice,
                  &sliceText
                ) == .success, let rawSlice = sliceText as? String {
                  let trimmed = rawSlice.trimmingCharacters(in: .whitespacesAndNewlines)
                  if !trimmed.isEmpty { surroundingText = String(trimmed.suffix(400)) }
                }
              }
            }
          }
        }
        if includeSurroundingText, surroundingText == nil, let charCount, charCount > 0, charCount <= 8_000 {
          var textValue: CFTypeRef?
          if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &textValue) == .success,
             let rawText = textValue as? String {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
              surroundingText = String(trimmed.suffix(400))
            }
          }
        }
      }
    }

    if wantAnchor, let primaryHeight = primaryScreenHeight {
      var caretQuartz: CGRect?
      if let rangeValue {
        var boundsValue: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
          element,
          kAXBoundsForRangeParameterizedAttribute as CFString,
          rangeValue,
          &boundsValue
        ) == .success,
           let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID() {
          var rect = CGRect.zero
          if AXValueGetValue(unsafeBitCast(boundsValue, to: AXValue.self), .cgRect, &rect) {
            caretQuartz = rect
          }
        }
      }

      var elementQuartz: CGRect?
      if let posValue, let sizeValue,
         CFGetTypeID(posValue) == AXValueGetTypeID(),
         CFGetTypeID(sizeValue) == AXValueGetTypeID() {
        var origin = CGPoint.zero
        var size = CGSize.zero
        if AXValueGetValue(unsafeBitCast(posValue, to: AXValue.self), .cgPoint, &origin),
           AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size) {
          elementQuartz = CGRect(origin: origin, size: size)
        }
      }

      anchorRect = usableFocusedAnchorRect(
        caretQuartzRect: caretQuartz,
        elementQuartzRect: elementQuartz,
        primaryScreenHeight: primaryHeight
      )
    }
  }

  return (
    CapturedContextSnapshot(
      appName: appName,
      bundleIdentifier: bundleIdentifier,
      windowTitle: windowTitle,
      surroundingText: surroundingText,
      selectedText: selectedText,
      documentPath: documentPath
    ),
    anchorRect
  )
}
