import AppKit
import QuartzCore

@MainActor
final class CaptureHUD {
  private let size = NSSize(width: 118, height: 30)
  private let panel: NSPanel
  private let previewPanel: NSPanel
  private let previewContainer: NSView
  private let previewBackgroundLayer: CALayer
  private let previewLabel: NSTextField
  private let previewFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
  private let previewParagraphStyle: NSParagraphStyle
  private let previewConfirmedColor = NSColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 0.97)
  private let previewDraftColor = NSColor(srgbRed: 0.78, green: 0.76, blue: 0.70, alpha: 0.84)
  private var bars: [(layer: CALayer, height: CGFloat)] = []
  private var phase: CGFloat = 0
  private var hideWorkItem: DispatchWorkItem?
  private var currentScreen: NSScreen?
  private var previewAnchorRect: NSRect?
  private var lastPreviewConfirmed = ""
  private var lastPreviewDraft = ""
  private var lastPreviewAnchorRect: NSRect?
  private weak var processingFillLayer: CALayer?

  var isLivePreviewVisible: Bool { previewPanel.isVisible }
  var livePreviewText: String { previewLabel.stringValue }
  var livePreviewFrameForTesting: NSRect { previewPanel.frame }

  init() {
    panel = Self.makeFloatingPanel(size: size, hasShadow: false)
    previewPanel = Self.makeFloatingPanel(size: NSSize(width: 118, height: 34), hasShadow: true)

    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 2.5
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.alignment = .left
    previewParagraphStyle = paragraph

    let container = NSView(frame: NSRect(origin: .zero, size: NSSize(width: 118, height: 34)))
    container.wantsLayer = true
    let layer = CALayer()
    layer.frame = container.bounds
    layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
    layer.backgroundColor = NSColor(srgbRed: 0.118, green: 0.114, blue: 0.106, alpha: 0.94).cgColor
    layer.cornerRadius = 12
    layer.borderWidth = 1
    layer.borderColor = NSColor(srgbRed: 0.78, green: 0.76, blue: 0.70, alpha: 0.24).cgColor
    container.layer = layer
    previewContainer = container
    previewBackgroundLayer = layer

    let label = NSTextField(wrappingLabelWithString: "")
    label.font = previewFont
    label.maximumNumberOfLines = 3
    label.lineBreakMode = .byTruncatingHead
    label.isSelectable = false
    label.isEditable = false
    label.drawsBackground = false
    label.isBezeled = false
    container.addSubview(label)
    previewLabel = label
  }

  private static func makeFloatingPanel(size: NSSize, hasShadow: Bool) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel, .hudWindow],
      backing: .buffered,
      defer: false
    )
    panel.collectionBehavior = [
      .canJoinAllSpaces,
      .stationary,
      .fullScreenAuxiliary,
      .transient,
      .ignoresCycle,
    ]
    panel.level = .screenSaver
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.hidesOnDeactivate = false
    panel.canHide = false
    panel.isMovable = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hasShadow = hasShadow
    panel.alphaValue = 0.98
    panel.animationBehavior = .none
    panel.isReleasedWhenClosed = false
    return panel
  }

  func showStarting() {
    currentScreen = nil
    hideLivePreview()
    showProcessing("准备中")
    panel.setAccessibilityLabel("麦克风启动中")
  }

  func showRecording(latched: Bool = false, modeBadge: String? = nil) {
    let wasAlreadyRecording = !bars.isEmpty && panel.isVisible
    if !wasAlreadyRecording {
      currentScreen = nil
      hideLivePreview()
    }
    cancelPendingHide()
    phase = 0
    let trimmedBadge = modeBadge?.trimmingCharacters(in: .whitespacesAndNewlines)
    let badgeText = (trimmedBadge?.isEmpty == false) ? trimmedBadge : nil
    let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    let badgeLabel: NSTextField?
    let badgeWidth: CGFloat
    let badgeHeight: CGFloat
    if let badgeText {
      let label = NSTextField(labelWithString: badgeText)
      label.font = badgeFont
      label.textColor = NSColor(srgbRed: 0.667, green: 0.647, blue: 0.604, alpha: 0.96)
      label.alignment = .center
      label.usesSingleLineMode = true
      label.maximumNumberOfLines = 1
      label.lineBreakMode = .byClipping
      label.sizeToFit()
      badgeWidth = ceil(min(96, max(48, label.frame.width + 6)))
      badgeHeight = ceil(label.frame.height)
      badgeLabel = label
    } else {
      badgeWidth = 0
      badgeHeight = 0
      badgeLabel = nil
    }
    let pillSize: NSSize = badgeLabel != nil
      ? NSSize(width: size.width + 18 + badgeWidth, height: size.height)
      : size
    let root = makeRoot(customSize: badgeLabel != nil ? pillSize : nil)
    let indicator = CALayer()
    indicator.name = "recording-indicator"
    indicator.frame = NSRect(x: 9, y: 10, width: 10, height: 10)
    indicator.cornerRadius = 5
    indicator.borderWidth = 1
    indicator.borderColor = NSColor(srgbRed: 0.933, green: 0.498, blue: 0.471, alpha: 0.48).cgColor
    let mark = CALayer()
    mark.frame = NSRect(x: 3, y: 3, width: 4, height: 4)
    mark.cornerRadius = latched ? 0.8 : 2
    mark.backgroundColor = NSColor(srgbRed: 0.933, green: 0.498, blue: 0.471, alpha: 0.92).cgColor
    indicator.addSublayer(mark)
    root.addSublayer(indicator)
    let modeSuffix = badgeText.map { "，\($0)" } ?? ""
    panel.setAccessibilityLabel(
      latched ? "持续录音中\(modeSuffix)，再按快捷键结束" : "录音中\(modeSuffix)，松开快捷键结束"
    )
    let heights: [CGFloat] = [8, 14, 21, 12, 26, 17, 23, 13, 19, 15, 9, 18, 11]
    let width: CGFloat = 3
    let gap: CGFloat = 3.5
    let startX: CGFloat = 26
    let foreground = NSColor(srgbRed: 0.90, green: 0.89, blue: 0.84, alpha: 0.92).cgColor
    let accent = NSColor(srgbRed: 0.72, green: 0.70, blue: 0.64, alpha: 0.88).cgColor

    bars = heights.enumerated().map { index, baseHeight in
      let layer = CALayer()
      layer.name = "recording-wave"
      layer.frame = NSRect(x: startX + CGFloat(index) * (width + gap), y: 13, width: width, height: 4)
      layer.backgroundColor = (4...6).contains(index) ? accent : foreground
      layer.cornerRadius = 1.5
      layer.opacity = 0.22
      root.addSublayer(layer)
      return (layer, baseHeight)
    }

    if let badgeLabel {
      let sepX = size.width - 2
      let separator = CALayer()
      separator.name = "recording-mode-separator"
      separator.frame = NSRect(x: sepX, y: 9, width: 1, height: pillSize.height - 18)
      separator.backgroundColor = NSColor(srgbRed: 0.78, green: 0.76, blue: 0.70, alpha: 0.22).cgColor
      root.addSublayer(separator)

      show(root, customSize: pillSize)
      if let contentView = panel.contentView {
        let labelY = floor((pillSize.height - badgeHeight) / 2)
        badgeLabel.frame = NSRect(x: sepX + 7, y: labelY, width: badgeWidth, height: badgeHeight)
        contentView.addSubview(badgeLabel)
      }
    } else {
      show(root)
    }
    if wasAlreadyRecording && previewPanel.isVisible {
      repositionLivePreview()
    }
  }

  func updateLiveTranscript(confirmed: String, draft: String, anchorRect: NSRect? = nil) {
    let cleanConfirmed = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanConfirmed.isEmpty || !cleanDraft.isEmpty else {
      hideLivePreview()
      return
    }
    if previewPanel.isVisible,
       cleanConfirmed == lastPreviewConfirmed,
       cleanDraft == lastPreviewDraft,
       anchorRect == lastPreviewAnchorRect {
      return
    }
    lastPreviewConfirmed = cleanConfirmed
    lastPreviewDraft = cleanDraft
    lastPreviewAnchorRect = anchorRect
    previewAnchorRect = anchorRect

    func makeAttributed(confirmedText: String, draftText: String) -> NSMutableAttributedString {
      let result = NSMutableAttributedString()
      if !confirmedText.isEmpty {
        result.append(NSAttributedString(string: confirmedText, attributes: [
          .font: previewFont,
          .foregroundColor: previewConfirmedColor,
          .paragraphStyle: previewParagraphStyle,
        ]))
      }
      if !draftText.isEmpty {
        if !confirmedText.isEmpty,
           let last = confirmedText.last, let first = draftText.first,
           last.isASCII, first.isASCII, (last.isLetter || last.isNumber || ".?!,:;".contains(last)),
           (first.isLetter || first.isNumber) {
          result.append(NSAttributedString(string: " ", attributes: [
            .font: previewFont,
            .foregroundColor: previewDraftColor,
            .paragraphStyle: previewParagraphStyle,
          ]))
        }
        result.append(NSAttributedString(string: draftText, attributes: [
          .font: previewFont,
          .foregroundColor: previewDraftColor,
          .paragraphStyle: previewParagraphStyle,
        ]))
      }
      return result
    }

    let screen = screenForLivePreview()
    let maxTextWidth = min(500, max(220, (screen?.visibleFrame.width ?? 800) - 88))
    var displayConfirmed = cleanConfirmed
    var displayDraft = cleanDraft
    var attributed = makeAttributed(confirmedText: displayConfirmed, draftText: displayDraft)
    var measured = attributed.boundingRect(
      with: NSSize(width: maxTextWidth, height: 400),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    // Trim oldest leading characters with "…" when text overflows 3 lines so newest tail words stay visible.
    let maxThreeLineHeight: CGFloat = 72
    var trimGuard = 0
    while measured.height > maxThreeLineHeight && trimGuard < 16 {
      trimGuard += 1
      let bodyConfirmed = displayConfirmed.hasPrefix("…") ? String(displayConfirmed.dropFirst()) : displayConfirmed
      if bodyConfirmed.count > 6 {
        let drop = max(4, bodyConfirmed.count / 3)
        displayConfirmed = "…" + String(bodyConfirmed.dropFirst(drop))
      } else if !bodyConfirmed.isEmpty {
        displayConfirmed = ""
      } else {
        let bodyDraft = displayDraft.hasPrefix("…") ? String(displayDraft.dropFirst()) : displayDraft
        guard bodyDraft.count > 12 else { break }
        let drop = max(4, bodyDraft.count / 3)
        displayDraft = "…" + String(bodyDraft.dropFirst(drop))
      }
      attributed = makeAttributed(confirmedText: displayConfirmed, draftText: displayDraft)
      measured = attributed.boundingRect(
        with: NSSize(width: maxTextWidth, height: 400),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      )
    }
    let textWidth = ceil(min(maxTextWidth, max(90, measured.width + 8)))
    let textHeight = ceil(min(88, max(19, measured.height + 4)))
    let horizontalPad: CGFloat = 14
    let verticalPad: CGFloat = 8
    let bubbleSize = NSSize(
      width: max(size.width, textWidth + horizontalPad * 2),
      height: textHeight + verticalPad * 2
    )
    let targetFrame = livePreviewFrame(for: bubbleSize)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    previewContainer.frame = NSRect(origin: .zero, size: bubbleSize)
    previewBackgroundLayer.frame = previewContainer.bounds
    previewBackgroundLayer.contentsScale = screen?.backingScaleFactor ?? 2
    previewLabel.attributedStringValue = attributed
    previewLabel.frame = NSRect(
      x: horizontalPad,
      y: verticalPad,
      width: bubbleSize.width - horizontalPad * 2,
      height: bubbleSize.height - verticalPad * 2
    )
    if previewLabel.superview !== previewContainer {
      previewLabel.removeFromSuperview()
      previewContainer.addSubview(previewLabel)
    }
    if previewPanel.contentView !== previewContainer {
      previewPanel.contentView = previewContainer
    }
    if previewPanel.frame != targetFrame {
      previewPanel.setFrame(targetFrame, display: true)
    }
    CATransaction.commit()

    previewPanel.setAccessibilityLabel("实时识别：\(attributed.string)")
    if !previewPanel.isVisible {
      previewPanel.orderFrontRegardless()
    }
  }

  func hideLivePreview() {
    previewAnchorRect = nil
    lastPreviewConfirmed = ""
    lastPreviewDraft = ""
    lastPreviewAnchorRect = nil
    if previewPanel.isVisible {
      previewPanel.orderOut(nil)
    }
    if previewPanel.contentView != nil {
      previewPanel.contentView = nil
    }
    previewLabel.stringValue = ""
  }

  func setLevel(_ level: Double) {
    guard !bars.isEmpty else { return }
    let level = CGFloat(level.isFinite ? max(0, min(level, 1)) : 0)
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    phase = level == 0 || reduceMotion ? 0 : phase + 0.40 + level * 1.18

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (index, bar) in bars.enumerated() {
      let wave = level == 0 ? 0 : 0.22 + (sin(phase + CGFloat(index) * 0.72) + 1) / 2 * 0.78
      let height = min(max(4 + bar.height * level * wave * 2.1, 4), size.height - 7)
      bar.layer.frame.origin.y = (size.height - height) / 2
      bar.layer.frame.size.height = height
      bar.layer.opacity = Float(0.22 + level * (0.42 + wave * 0.36))
      bar.layer.cornerRadius = min(1.5, height / 2)
    }
    CATransaction.commit()
  }

  func showProcessing(_ title: String = "识别中") {
    cancelPendingHide()
    let carriedWidth: CGFloat
    if let prev = processingFillLayer,
       let w = prev.presentation()?.bounds.width ?? Optional(prev.bounds.width),
       w.isFinite, w > 4 {
      carriedWidth = min(w, (size.width - 4) * 0.85)
    } else {
      carriedWidth = 4
    }
    bars = []
    let root = makeRoot()
    let clip = CALayer()
    clip.frame = NSRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4)
    clip.cornerRadius = clip.bounds.height / 2
    clip.masksToBounds = true
    root.addSublayer(clip)

    let fill = CALayer()
    fill.name = "processing-fill"
    fill.anchorPoint = CGPoint(x: 0, y: 0.5)
    fill.position = CGPoint(x: 0, y: clip.bounds.midY)
    fill.bounds = NSRect(x: 0, y: 0, width: clip.bounds.width * 0.9, height: clip.bounds.height)
    fill.masksToBounds = true
    fill.backgroundColor = NSColor(srgbRed: 0.73, green: 0.72, blue: 0.68, alpha: 0.32).cgColor
    clip.addSublayer(fill)
    processingFillLayer = fill

    // A waiting affordance, not measured ASR progress: reserve the last 10% for completion.
    let advance = CABasicAnimation(keyPath: "bounds.size.width")
    advance.fromValue = carriedWidth
    advance.toValue = fill.bounds.width
    advance.duration = 8
    advance.timingFunction = CAMediaTimingFunction(name: .easeOut)
    fill.add(advance, forKey: "processing-advance")

    show(root)
    panel.setAccessibilityLabel(title)
  }

  func showComplete() {
    hideLivePreview()
    let previous = processingFillLayer
    let previousWidth = previous?.name == "processing-fill"
      ? (previous?.presentation()?.bounds.width ?? previous?.bounds.width) : nil
    processingFillLayer = nil
    let root = makeRoot()
    let clip = CALayer()
    clip.frame = NSRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4)
    clip.cornerRadius = clip.bounds.height / 2
    clip.masksToBounds = true
    root.addSublayer(clip)
    let fill = CALayer()
    fill.anchorPoint = CGPoint(x: 0, y: 0.5)
    fill.frame = clip.bounds
    fill.backgroundColor = NSColor(srgbRed: 0.73, green: 0.72, blue: 0.68, alpha: 0.32).cgColor
    if let previousWidth {
      let finish = CABasicAnimation(keyPath: "bounds.size.width")
      finish.fromValue = previousWidth
      finish.toValue = fill.bounds.width
      finish.duration = 0.16
      fill.add(finish, forKey: "processing-complete")
    }
    clip.addSublayer(fill)
    show(root)
    panel.setAccessibilityLabel("已完成")
    hide(after: 0.22)
  }

  func showCopied() {
    showNotice(
      "已复制 · ⌘V 粘贴",
      accessibilityLabel: "已复制，未自动写入，请手动粘贴",
      color: .systemYellow,
      duration: 3
    )
  }

  func showNotice(
    _ text: String,
    accessibilityLabel: String? = nil,
    color: NSColor = NSColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 0.97),
    duration: TimeInterval = 2.6
  ) {
    hideLivePreview()
    processingFillLayer = nil
    let message = NSTextField(labelWithString: text)
    message.font = .systemFont(ofSize: 11, weight: .medium)
    message.textColor = color
    message.alignment = .center
    message.lineBreakMode = .byTruncatingTail
    let maxPillWidth = max(240, ((currentScreen ?? activeScreen())?.visibleFrame.width ?? 800) - 48)
    let pillWidth = min(maxPillWidth, max(size.width, ceil(message.intrinsicContentSize.width) + 18))
    let pillSize = NSSize(width: pillWidth, height: size.height)
    let root = makeRoot(customSize: pillSize)
    show(root, customSize: pillSize)
    message.frame = NSRect(x: 6, y: 8, width: pillSize.width - 12, height: 15)
    panel.contentView?.addSubview(message)
    panel.setAccessibilityLabel(accessibilityLabel ?? text)
    hide(after: duration)
  }

  func showError() {
    hideLivePreview()
    processingFillLayer = nil
    let root = makeRoot(error: true)
    let heights: [CGFloat] = [6, 14, 6]
    let width: CGFloat = 3
    let gap: CGFloat = 8
    let startX = (size.width - CGFloat(heights.count) * width - CGFloat(heights.count - 1) * gap) / 2
    let color = NSColor(srgbRed: 0.92, green: 0.42, blue: 0.38, alpha: 0.84).cgColor
    for (index, height) in heights.enumerated() {
      let layer = CALayer()
      layer.frame = NSRect(
        x: startX + CGFloat(index) * (width + gap),
        y: (size.height - height) / 2,
        width: width,
        height: height
      )
      layer.backgroundColor = color
      layer.cornerRadius = 1.5
      root.addSublayer(layer)
    }
    show(root)
    panel.setAccessibilityLabel("处理失败")
    hide(after: 1.2)
  }

  func hide() {
    cancelPendingHide()
    hideLivePreview()
    currentScreen = nil
    processingFillLayer = nil
    bars = []
    if let rootLayer = panel.contentView?.layer {
      Self.removeAnimationsRecursively(from: rootLayer)
    }
    panel.orderOut(nil)
    panel.contentView = nil
  }

  private static func removeAnimationsRecursively(from layer: CALayer) {
    layer.removeAllAnimations()
    for sublayer in layer.sublayers ?? [] {
      removeAnimationsRecursively(from: sublayer)
    }
  }

  private func makeRoot(error: Bool = false, customSize: NSSize? = nil) -> CALayer {
    bars = []
    let pillSize = customSize ?? size
    let root = CALayer()
    root.frame = NSRect(origin: .zero, size: pillSize)
    root.contentsScale = activeScreen()?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    root.backgroundColor = error
      ? NSColor(srgbRed: 0.12, green: 0.095, blue: 0.092, alpha: 0.92).cgColor
      : NSColor(srgbRed: 0.118, green: 0.114, blue: 0.106, alpha: 0.92).cgColor
    root.cornerRadius = pillSize.height / 2
    root.borderWidth = 1
    root.borderColor = error
      ? NSColor(srgbRed: 0.92, green: 0.42, blue: 0.38, alpha: 0.25).cgColor
      : NSColor(srgbRed: 0.78, green: 0.76, blue: 0.70, alpha: 0.22).cgColor
    return root
  }

  private func show(_ root: CALayer, customSize: NSSize? = nil) {
    cancelPendingHide()
    let pillSize = customSize ?? size
    let view = NSView(frame: NSRect(origin: .zero, size: pillSize))
    view.wantsLayer = true
    view.layer = root
    panel.contentView = view
    panel.setFrame(panelFrame(for: pillSize), display: true)
    panel.orderFrontRegardless()
  }

  private func activeScreen() -> NSScreen? {
    if let anchor = previewAnchorRect {
      let center = NSPoint(x: anchor.midX, y: anchor.midY)
      if let matched = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
        return matched
      }
    }
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
  }

  private func panelFrame(for pillSize: NSSize? = nil) -> NSRect {
    let pill = pillSize ?? size
    let screen = (previewAnchorRect == nil ? currentScreen : nil) ?? activeScreen()
    currentScreen = screen
    guard let screen else { return NSRect(x: 420, y: 80, width: pill.width, height: pill.height) }
    let minY = max(screen.visibleFrame.minY + 24, screen.frame.minY + 104)
    return NSRect(
      x: screen.frame.midX - pill.width / 2,
      y: minY,
      width: pill.width,
      height: pill.height
    )
  }

  private func screenForLivePreview() -> NSScreen? {
    if let anchor = previewAnchorRect {
      let center = NSPoint(x: anchor.midX, y: anchor.midY)
      if let matched = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
        currentScreen = matched
        return matched
      }
    }
    return currentScreen ?? activeScreen()
  }

  private func livePreviewFrame(for bubbleSize: NSSize) -> NSRect {
    let screen = screenForLivePreview()
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    if let anchor = previewAnchorRect {
      let minX = visible.minX + 16
      let maxX = max(minX, visible.maxX - bubbleSize.width - 16)
      let clampedX = min(max(anchor.midX - bubbleSize.width / 2, minX), maxX)
      let aboveY = anchor.maxY + 12
      let y: CGFloat
      if aboveY + bubbleSize.height <= visible.maxY - 12 {
        y = max(visible.minY + 12, aboveY)
      } else {
        let belowY = anchor.minY - bubbleSize.height - 12
        let maxY = max(visible.minY + 12, visible.maxY - bubbleSize.height - 12)
        y = min(max(belowY, visible.minY + 12), maxY)
      }
      return NSRect(x: clampedX, y: y, width: bubbleSize.width, height: bubbleSize.height)
    }
    let baseFrame = panel.isVisible ? panel.frame : panelFrame()
    let rawX = baseFrame.midX - bubbleSize.width / 2
    let minX = visible.minX + 20
    let maxX = max(minX, visible.maxX - bubbleSize.width - 20)
    let clampedX = min(max(rawX, minX), maxX)
    let y = min(baseFrame.maxY + 10, visible.maxY - bubbleSize.height - 16)
    return NSRect(x: clampedX, y: y, width: bubbleSize.width, height: bubbleSize.height)
  }

  private func repositionLivePreview() {
    guard previewPanel.isVisible else { return }
    previewPanel.setFrame(livePreviewFrame(for: previewPanel.frame.size), display: true)
  }

  private func hide(after delay: TimeInterval) {
    cancelPendingHide()
    let workItem = DispatchWorkItem { [weak self] in self?.hide() }
    hideWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  private func cancelPendingHide() {
    hideWorkItem?.cancel()
    hideWorkItem = nil
  }
}
