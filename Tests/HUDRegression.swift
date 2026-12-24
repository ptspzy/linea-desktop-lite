#if HUD_REGRESSION_STANDALONE
import AppKit

@main
enum HUDRegression {
  @MainActor
  static func main() throws {
    _ = NSApplication.shared
    let hud = CaptureHUD()
    defer { hud.hide() }
    hud.showProcessing()
    let panel = NSApplication.shared.windows.first { $0 is NSPanel && $0.isVisible }!
    let frame = panel.frame
    for title in ["识别中", "准备中", "导入模型"] {
      if title == "准备中" { hud.showStarting() } else { hud.showProcessing(title) }
      let view = panel.contentView!
      let clip = view.layer!.sublayers!.first!
      let fill = clip.sublayers!.first!
      let advance = fill.animation(forKey: "processing-advance") as! CABasicAnimation
      precondition(fill.sublayers?.isEmpty != false, "Progress must have no glow or sheen overlay")
      precondition(view.subviews.isEmpty && panel.frame == frame, "No spinner/text or layout shift")
      precondition(fill.anchorPoint.x == 0 && fill.position.x == 0)
      precondition(fill.cornerRadius == 0, "The moving progress edge must be a vertical line")
      precondition(advance.keyPath == "bounds.size.width" && !advance.autoreverses && advance.repeatCount == 0)
      precondition((advance.fromValue as! CGFloat) < (advance.toValue as! CGFloat))
      precondition(fill.bounds.width < clip.bounds.width && clip.bounds.contains(fill.frame))
      precondition(panel.accessibilityLabel() == (title == "准备中" ? "麦克风启动中" : title))
      if title == "识别中" {
        var previous: CGFloat = 0
        // Sample across the old reversal and beyond the new waiting cap.
        for delay in [0.1, 0.5, 2.1, 2.5, 3.2] {
          RunLoop.current.run(until: Date().addingTimeInterval(delay))
          let width = fill.presentation()?.bounds.width ?? fill.bounds.width
          precondition(width + 0.01 >= previous && width < clip.bounds.width, "Waiting fill must never retreat or finish early")
          previous = width
        }
        try snapshot(view, named: "processing")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.bounds.size.width = clip.bounds.width / 2
        CATransaction.commit()
        let bitmap = try snapshot(view, named: "processing-midpoint")
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let edge = Int((clip.frame.minX + fill.frame.maxX) * scale)
        for y: CGFloat in [6, 15, 24] {
          let inside = bitmap.colorAt(x: edge - 2, y: Int(y * scale))!.usingColorSpace(.deviceRGB)!
          let outside = bitmap.colorAt(x: edge + 2, y: Int(y * scale))!.usingColorSpace(.deviceRGB)!
          precondition(inside.redComponent > outside.redComponent + 0.08,
                       "The rendered leading edge must stay filled from top to bottom, not form an arc")
        }
      }
      for latched in [false, true] {
        hud.showRecording(latched: latched)
        let layers = panel.contentView!.layer!.sublayers!
        let indicator = layers.first { $0.name == "recording-indicator" }!
        let mark = indicator.sublayers!.first!
        precondition(indicator.bounds.contains(mark.frame) && mark.bounds.size == NSSize(width: 4, height: 4))
        precondition(mark.cornerRadius == (latched ? 0.8 : 2))
        for level in [0.0, 0.5, 1.0] {
          hud.setLevel(level)
          for wave in layers where wave.name == "recording-wave" {
            precondition(wave.frame.minX >= indicator.frame.maxX + 7)
            precondition(panel.contentView!.bounds.contains(wave.frame))
          }
        }
        if title == "识别中" { try snapshot(panel.contentView!, named: latched ? "recording-tap" : "recording-hold") }
      }
    }
    hud.showRecording()
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    let waves = panel.contentView!.layer!.sublayers!.filter { $0.name == "recording-wave" }
    for level in [1.0, 0.15, 0.85, 0.0, 0.7, 0.3] {
      hud.setLevel(level)
      for wave in waves {
        precondition(abs(wave.frame.midY - frame.height / 2) < 0.01)
        precondition(wave.bounds.height >= 4 && wave.bounds.height <= frame.height - 7)
        precondition(panel.contentView!.bounds.contains(wave.frame))
        precondition(wave.animationKeys()?.isEmpty != false, "Original waveform must not add animation lag")
      }
    }
    hud.setLevel(0)
    precondition(waves.allSatisfy { $0.bounds.height == 4 }, "Silence must settle immediately")
    hud.setLevel(0.5)
    let firstHeights = waves.map { $0.bounds.height }
    hud.setLevel(0)
    hud.setLevel(0.5)
    precondition(waves.map { $0.bounds.height } == firstHeights, "Silence must reset the original waveform phase")
    for invalid in [Double.nan, .infinity, -.infinity, -1] {
      hud.setLevel(invalid)
      precondition(waves.allSatisfy { $0.bounds.height == 4 && $0.opacity.isFinite })
    }
    hud.showProcessing()
    let oldHeights = waves.map { $0.bounds.height }
    hud.setLevel(1)
    precondition(waves.map { $0.bounds.height } == oldHeights, "State changes must detach recording bars")

    for (show, label) in [(hud.showComplete, "已完成"), (hud.showCopied, "已复制，未自动写入，请手动粘贴"),
                           (hud.showError, "处理失败")] {
      hud.showProcessing()
      show()
      precondition(panel.accessibilityLabel() == label)
      if label == "已完成" {
        let clip = panel.contentView!.layer!.sublayers!.first!
        let fill = clip.sublayers!.first!
        let finish = fill.animation(forKey: "processing-complete") as! CABasicAnimation
        precondition(clip.masksToBounds && clip.cornerRadius > 0 && fill.cornerRadius == 0,
                     "Completion must keep the same straight moving edge inside the fixed track")
        precondition(fill.bounds.width == frame.width - 4 && !finish.autoreverses)
        precondition((finish.fromValue as! CGFloat) < (finish.toValue as! CGFloat))
      } else if label.hasPrefix("已复制") {
        let view = panel.contentView!
        let message = view.subviews.compactMap { $0 as? NSTextField }.first!
        precondition(view.bounds.contains(message.frame))
        precondition(message.intrinsicContentSize.width <= message.bounds.width)
        precondition(message.stringValue.contains("⌘V"))
        try snapshot(view, named: "copied-only")
      }
      hud.showProcessing()
      RunLoop.current.run(until: Date().addingTimeInterval(1.3))
      precondition(panel.isVisible, "An older terminal-state timer must not hide new processing")
    }

    hud.showRecording(latched: false)
    precondition(!hud.isLivePreviewVisible, "Live preview stays hidden until speech arrives")
    hud.updateLiveTranscript(confirmed: "第一句已经确认，", draft: "第二句正在实时更新中")
    precondition(hud.isLivePreviewVisible, "Live preview shows when transcript is non-empty")
    precondition(hud.livePreviewText == "第一句已经确认，第二句正在实时更新中")
    let previewPanel = NSApplication.shared.windows.first { $0 is NSPanel && $0.isVisible && $0 !== panel }!
    precondition(previewPanel.frame.minY >= panel.frame.maxY + 8, "Live preview must float cleanly above recording pill")
    precondition(previewPanel.accessibilityLabel()?.contains("实时识别") == true)
    try snapshot(previewPanel.contentView!, named: "live-preview")
    hud.showRecording(latched: true)
    precondition(hud.isLivePreviewVisible, "Switching hold to latched must preserve active live preview")
    hud.showProcessing()
    precondition(hud.isLivePreviewVisible, "Brief finalization keeps live preview steady without blinking")
    hud.updateLiveTranscript(confirmed: "Hello", draft: "world")
    precondition(hud.livePreviewText == "Hello world", "ASCII boundary between confirmed and draft adds space")

    // Cursor/input-anchored placement: above anchor normally, flips below near top screen edge.
    let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let midAnchor = NSRect(x: visible.midX, y: visible.midY, width: 2, height: 20)
    hud.updateLiveTranscript(confirmed: "光标附近预览", draft: "测试", anchorRect: midAnchor)
    let midFrame = hud.livePreviewFrameForTesting
    precondition(midFrame.minY >= midAnchor.maxY + 10, "Anchored preview places above mid-screen caret")
    precondition(visible.contains(midFrame), "Anchored preview stays clamped inside visible screen")

    let topAnchor = NSRect(x: visible.minX + 4, y: visible.maxY - 22, width: 2, height: 18)
    hud.updateLiveTranscript(confirmed: "顶部地址栏附近", draft: "自动下翻", anchorRect: topAnchor)
    let topFrame = hud.livePreviewFrameForTesting
    precondition(topFrame.maxY <= topAnchor.minY - 8, "Anchored preview flips below caret near top edge")
    precondition(topFrame.minX >= visible.minX + 14, "Anchored preview clamps away from left screen edge")

    hud.showComplete()
    precondition(!hud.isLivePreviewVisible, "Completion hides live preview")
    hud.showRecording()
    hud.updateLiveTranscript(confirmed: "测试", draft: "")
    precondition(hud.isLivePreviewVisible)
    hud.updateLiveTranscript(confirmed: " ", draft: " ")
    precondition(!hud.isLivePreviewVisible, "Empty transcript hides live preview")
    hud.updateLiveTranscript(confirmed: "错误测试", draft: "")
    hud.showError()
    precondition(!hud.isLivePreviewVisible, "Error hides live preview")

    // Long showNotice must clamp cleanly inside screen bounds.
    hud.showNotice(String(repeating: "这是一条非常长的状态提示消息用于检查屏幕宽度裁切与省略号展示", count: 6))
    precondition(panel.frame.width <= visible.width - 40, "Long notice pill must clamp within visible screen width")

    // Very long live preview must trim oldest leading text so the newest tail remains visible.
    hud.showRecording()
    hud.updateLiveTranscript(
      confirmed: String(repeating: "这是很长很长的历史确认语音片段内容用于触发三行高度裁剪保护。", count: 8),
      draft: "最新尾部关键字XYZ"
    )
    precondition(hud.livePreviewText.contains("最新尾部关键字XYZ"), "Live preview overflow must keep newest tail visible")
    hud.hide()

    // Recording pill with capture mode badge widens cleanly without overlapping waveform bars.
    hud.showRecording(latched: false, modeBadge: "近场聚焦")
    hud.setLevel(0.65)
    let badgeView = panel.contentView!
    let badgeField = badgeView.subviews.compactMap { $0 as? NSTextField }.first!
    precondition(badgeView.bounds.width > frame.width + 30, "Mode badge should widen recording pill cleanly")
    precondition(badgeView.bounds.contains(badgeField.frame), "Mode badge label must fit inside widened pill")
    precondition(badgeField.intrinsicContentSize.width <= badgeField.bounds.width, "Mode badge text must never truncate with ellipsis")
    precondition(badgeField.stringValue == "近场聚焦", "Mode badge displays exact short label")
    precondition(panel.accessibilityLabel()?.contains("近场聚焦") == true, "Accessibility label includes active capture mode")
    let badgeWaves = badgeView.layer!.sublayers!.filter { $0.name == "recording-wave" }
    precondition(badgeWaves.allSatisfy { $0.frame.maxX < badgeField.frame.minX - 6 }, "Waveform bars must never collide with mode badge")
    try snapshot(badgeView, named: "recording-nearfield")
    hud.hide()

    // 100-cycle HUD endurance: repeated recording -> 20x live preview updates -> processing -> terminal/hide
    for cycle in 0..<100 {
      hud.showRecording(latched: cycle % 2 == 0)
      for step in 0..<20 {
        hud.setLevel(Double((cycle + step) % 10) / 10.0)
        hud.updateLiveTranscript(
          confirmed: step >= 10 ? "第\(cycle)轮确认文本" : "",
          draft: "实时草稿第\(step)步",
          anchorRect: step % 5 == 0 ? midAnchor : nil
        )
      }
      precondition(hud.isLivePreviewVisible, "cycle \(cycle): live preview must stay visible after 20 updates")
      if let previewContent = previewPanel.contentView {
        precondition(previewContent.subviews.count <= 4, "cycle \(cycle): preview subviews must not accumulate")
      }
      hud.showProcessing()
      switch cycle % 3 {
      case 0: hud.showComplete()
      case 1: hud.showError()
      default: hud.hide()
      }
      precondition(!hud.isLivePreviewVisible, "cycle \(cycle): terminal state must hide live preview")
    }
    let panelCount = NSApplication.shared.windows.filter { $0 is NSPanel }.count
    precondition(panelCount <= 2, "100 HUD cycles must not leak NSPanels (found \(panelCount))")

    hud.hide()
    precondition(!panel.isVisible && panel.contentView == nil, "Hidden HUD must release all animation layers")
    precondition(!hud.isLivePreviewVisible, "Hidden HUD must also dismiss live preview")

    // Multi-monitor anchor-screen cohesion & MacBook notch / visibleFrame clamping regressions.
    let builtInFullscreenNotched = HUDScreenMetrics(
      frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
      visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
      safeAreaTop: 37
    )
    let externalMonitor = HUDScreenMetrics(
      frame: NSRect(x: 1512, y: 0, width: 2560, height: 1440),
      visibleFrame: NSRect(x: 1512, y: 0, width: 2560, height: 1415),
      safeAreaTop: 0
    )
    let screens = [builtInFullscreenNotched, externalMonitor]

    // Anchor on external monitor wins over mouse on built-in display; both capsule & bubble stay on the SAME screen.
    let externalAnchor = NSRect(x: 2400, y: 720, width: 2, height: 20)
    let resolvedAnchorIdx = HUDLayout.resolveScreenIndex(
      screens: screens,
      anchorRect: externalAnchor,
      mouseLocation: NSPoint(x: 400, y: 400),
      keyWindowFrame: NSRect(x: 100, y: 100, width: 800, height: 600),
      mainScreenIndex: 0
    )
    precondition(resolvedAnchorIdx == 1, "Anchor screen must take precedence over mouse and key window")
    let cohesiveScreen = screens[resolvedAnchorIdx!]
    let cohesiveCapsule = HUDLayout.capsuleFrame(pillSize: NSSize(width: 118, height: 30), on: cohesiveScreen)
    let cohesiveBubble = HUDLayout.livePreviewFrame(
      bubbleSize: NSSize(width: 320, height: 54),
      capsuleFrame: cohesiveCapsule,
      anchorRect: externalAnchor,
      on: cohesiveScreen
    )
    precondition(externalMonitor.visibleFrame.contains(cohesiveCapsule), "Capsule must resolve onto anchor's screen")
    precondition(externalMonitor.visibleFrame.contains(cohesiveBubble), "Live preview must resolve onto the SAME screen as capsule")
    precondition(!builtInFullscreenNotched.frame.intersects(cohesiveCapsule))
    precondition(!builtInFullscreenNotched.frame.intersects(cohesiveBubble))

    // Screen fallback order when anchorRect is nil: mouse -> keyWindow -> main.
    precondition(HUDLayout.resolveScreenIndex(
      screens: screens, anchorRect: nil, mouseLocation: NSPoint(x: 2000, y: 500),
      keyWindowFrame: NSRect(x: 100, y: 100, width: 400, height: 300), mainScreenIndex: 0
    ) == 1, "Mouse screen wins when anchorRect is nil")
    precondition(HUDLayout.resolveScreenIndex(
      screens: screens, anchorRect: nil, mouseLocation: nil,
      keyWindowFrame: NSRect(x: 1800, y: 300, width: 600, height: 400), mainScreenIndex: 0
    ) == 1, "Key window screen wins when anchor and mouse are unavailable")
    precondition(HUDLayout.resolveScreenIndex(
      screens: screens, anchorRect: nil, mouseLocation: nil, keyWindowFrame: nil, mainScreenIndex: 0
    ) == 0, "Main screen is final fallback")

    // Fullscreen MacBook notch clamping: visibleFrame == frame, but safeAreaTop == 37 must still protect the notch!
    let notchTopLimit = builtInFullscreenNotched.frame.maxY - builtInFullscreenNotched.safeAreaTop
    precondition(builtInFullscreenNotched.safeVisibleFrame.maxY == notchTopLimit)
    let notchCapsule = HUDLayout.capsuleFrame(pillSize: NSSize(width: 118, height: 30), on: builtInFullscreenNotched)
    precondition(builtInFullscreenNotched.safeVisibleFrame.contains(notchCapsule))
    for topAnchorY: CGFloat in [960, 930, 910] {
      let highAnchor = NSRect(x: 756, y: topAnchorY, width: 2, height: 18)
      let clampedBubble = HUDLayout.livePreviewFrame(
        bubbleSize: NSSize(width: 300, height: 64),
        capsuleFrame: notchCapsule,
        anchorRect: highAnchor,
        on: builtInFullscreenNotched
      )
      precondition(clampedBubble.maxY <= notchTopLimit, "Preview must never overlap MacBook notch even in fullscreen (y=\(topAnchorY))")
      precondition(builtInFullscreenNotched.visibleFrame.contains(clampedBubble), "Preview must stay inside visibleFrame")
    }

    // Compact / tight vertical display: both capsule and unanchored bubble clamp strictly inside visibleFrame & below notch.
    let tightNotched = HUDScreenMetrics(
      frame: NSRect(x: 0, y: 0, width: 800, height: 120),
      visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 84),
      safeAreaTop: 36
    )
    let tightCapsule = HUDLayout.capsuleFrame(pillSize: NSSize(width: 118, height: 30), on: tightNotched)
    let tightBubble = HUDLayout.livePreviewFrame(
      bubbleSize: NSSize(width: 240, height: 48),
      capsuleFrame: tightCapsule,
      anchorRect: nil,
      on: tightNotched
    )
    precondition(tightNotched.safeVisibleFrame.contains(tightCapsule), "Capsule Y must clamp strictly inside visibleFrame")
    precondition(tightNotched.safeVisibleFrame.contains(tightBubble), "Unanchored bubble Y must clamp strictly inside visibleFrame")

    // Side Dock clamping: neither capsule nor anchored preview overlaps left Dock.
    let leftDockScreen = HUDScreenMetrics(
      frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: NSRect(x: 84, y: 0, width: 1356, height: 875),
      safeAreaTop: 0
    )
    let dockCapsule = HUDLayout.capsuleFrame(pillSize: NSSize(width: 118, height: 30), on: leftDockScreen)
    let dockBubble = HUDLayout.livePreviewFrame(
      bubbleSize: NSSize(width: 280, height: 44),
      capsuleFrame: dockCapsule,
      anchorRect: NSRect(x: 90, y: 400, width: 2, height: 18),
      on: leftDockScreen
    )
    precondition(leftDockScreen.visibleFrame.contains(dockCapsule) && leftDockScreen.visibleFrame.contains(dockBubble))

    print("PASS: original responsive waveform, live subtitle preview, plain one-way progress without glow, 100-cycle HUD endurance, multi-monitor/notch clamping and state cleanup")
  }

  @MainActor @discardableResult
  private static func snapshot(_ view: NSView, named name: String) throws -> NSBitmapImageRep {
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    if CommandLine.arguments.count > 1 {
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name).png")
      )
    }
    return bitmap
  }
}
#endif
