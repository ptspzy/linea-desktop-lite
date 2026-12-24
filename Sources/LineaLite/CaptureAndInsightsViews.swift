import AppKit
import SwiftUI

// MARK: - Page 1: Voice Input (Open Editorial Stage + Native macOS 26 Liquid Glass Control)

struct VoiceInputPageView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        if !viewModel.isSetupComplete {
          guidedOnboardingSection(theme: theme)
        } else {
          captureStage(theme: theme)
          if !viewModel.inputMonitoringAuthorized {
            LineaStatusNotice(
              tone: .warning,
              message: "未授权「输入监控」，全局快捷键或组合键防误触可能无法生效；更新重签后若已勾选仍无效，请先点「−」移除再点「+」重新添加"
            ) {
              Button("开启输入监控") { viewModel.onFixInputMonitoring?() }
                .buttonStyle(LineaQuietButtonStyle(compact: true))
            }
          }
        }

        if let audioNotice = viewModel.audioRouteNotice {
          LineaStatusNotice(tone: .info, message: audioNotice) {
            Button("知道了") { viewModel.audioRouteNotice = nil }
              .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
        }

        if viewModel.hasFailedRecordingToRetry {
          LineaStatusNotice(
            tone: .info,
            message: "有一段未完成识别的本地暂存录音可供重试"
          ) {
            HStack(spacing: 8) {
              Button("重试") { viewModel.onRetryFailedRecording?() }
                .buttonStyle(LineaInkButtonStyle(compact: true))
              Button("删除") { viewModel.onDiscardFailedRecording?() }
                .buttonStyle(LineaQuietButtonStyle(compact: true))
            }
          }
        }

        if let latest = viewModel.latestTranscript, !latest.isEmpty {
          latestRecognitionSpecimen(latest: latest, theme: theme)
        }

        inputAndAudioSection(theme: theme)
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
  }

  private func guidedOnboardingSection(theme: LineaTheme) -> some View {
    let rec = viewModel.hardwareRecommendation
    let step1Done = viewModel.hasActiveInstalledModel
    let step2Done = viewModel.microphoneAuthorized && viewModel.accessibilityAuthorized
    let step3Done = step1Done && step2Done && !viewModel.historyEntries.isEmpty

    return VStack(alignment: .leading, spacing: 10) {
      SectionTitleBar(title: "快速开始（3 步完成配置）", trailing: rec.summaryText)

      LineaGroupedSurface {
        onboardingStepRow(
          index: 1,
          done: step1Done,
          title: step1Done ? "本地语音模型已就绪（\(viewModel.selectedModelProfile.displayName)）" : "安装推荐语音模型 · \(rec.profile.displayName)",
          caption: step1Done ? "完全离线运行，随时可在「模型引擎」切换其他模型" : rec.reason,
          theme: theme
        ) {
          if !step1Done {
            onboardingModelAction(recommendedProfile: rec.profile)
          }
        }

        HairlineDivider().padding(.leading, 16)

        onboardingStepRow(
          index: 2,
          done: step2Done && viewModel.inputMonitoringAuthorized,
          title: step2Title,
          caption: step2Caption,
          theme: theme
        ) {
          if !step2Done || !viewModel.inputMonitoringAuthorized {
            HStack(spacing: 8) {
              if !viewModel.microphoneAuthorized {
                Button("授权麦克风") { viewModel.onFixMicrophone?() }
                  .buttonStyle(LineaQuietButtonStyle(compact: true))
              }
              if !viewModel.accessibilityAuthorized {
                Button("开启辅助功能") { viewModel.onFixAccessibility?() }
                  .buttonStyle(LineaInkButtonStyle(compact: true))
              }
              if !viewModel.inputMonitoringAuthorized {
                Button("输入监控") { viewModel.onFixInputMonitoring?() }
                  .buttonStyle(LineaQuietButtonStyle(compact: true))
              }
            }
          }
        }

        HairlineDivider().padding(.leading, 16)

        onboardingStepRow(
          index: 3,
          done: step3Done,
          title: "按住 \(viewModel.shortcutTitle) 试说一句",
          caption: "长按说话、松开即上屏；轻按一次也可进入持续录音模式",
          theme: theme
        ) {
          Button(viewModel.isRecording ? "停止录音" : "开始试说") {
            viewModel.onToggleCapture?()
          }
          .buttonStyle(LineaInkButtonStyle(compact: true, danger: viewModel.isRecording))
          .disabled(!step1Done || !viewModel.microphoneAuthorized || (viewModel.isBusy && !viewModel.isRecording))
        }
      }
    }
  }

  private var step2Title: String {
    if viewModel.microphoneAuthorized && viewModel.accessibilityAuthorized && viewModel.inputMonitoringAuthorized {
      return "系统权限已就绪"
    }
    if viewModel.microphoneAuthorized && viewModel.accessibilityAuthorized {
      return "建议补齐「输入监控」权限"
    }
    return "授权麦克风与辅助功能"
  }

  private var step2Caption: String {
    if !viewModel.accessibilityAuthorized && !viewModel.inputMonitoringAuthorized {
      return "更新重签后若辅助功能已勾选但仍未生效，请先点「−」移除再点「+」重新添加；全局快捷键还需允许「输入监控」"
    }
    if !viewModel.accessibilityAuthorized {
      return "更新重签后若辅助功能已勾选但仍未生效，请先点「−」移除再点「+」重新添加"
    }
    if !viewModel.inputMonitoringAuthorized {
      return "全局快捷键与组合键防误触需「输入监控」权限；若已勾选仍无效，请先点「−」移除再点「+」重新添加"
    }
    return "仅用于本地收音与自动上屏到当前光标，录音不离开本机"
  }

  @ViewBuilder
  private func onboardingModelAction(recommendedProfile: QwenModelProfile) -> some View {
    if let dl = viewModel.activeDownload {
      HStack(spacing: 8) {
        Text("\(Int(dl.fractionCompleted * 100))%")
          .font(.system(size: 12, design: .monospaced))
        Button("取消") { viewModel.onCancelModelDownload?() }
          .buttonStyle(LineaQuietButtonStyle(compact: true))
      }
    } else if let artifact = viewModel.artifactForDownload(profile: recommendedProfile) {
      HStack(spacing: 8) {
        Button("导入本地…") { viewModel.onImportLocalModel?(nil) }
          .buttonStyle(LineaQuietButtonStyle(compact: true))
          .disabled(!viewModel.canModifyModel)
        Button("下载推荐模型") { viewModel.onDownloadModel?(artifact) }
          .buttonStyle(LineaInkButtonStyle(compact: true))
          .disabled(!viewModel.canModifyModel)
      }
    } else {
      Button("前往模型引擎") { viewModel.selectedTab = .modelEngine }
        .buttonStyle(LineaInkButtonStyle(compact: true))
    }
  }

  private func onboardingStepRow<Accessory: View>(
    index: Int,
    done: Bool,
    title: String,
    caption: String,
    theme: LineaTheme,
    @ViewBuilder accessory: () -> Accessory
  ) -> some View {
    HStack(alignment: .center, spacing: 12) {
      ZStack {
        Circle()
          .fill(done ? theme.success : theme.subtleSurface)
          .frame(width: 22, height: 22)
        if done {
          Image(systemName: "checkmark")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundColor(.white)
        } else {
          Text("\(index)")
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
            .foregroundColor(theme.text)
            .overlay(Circle().stroke(theme.borderStrong, lineWidth: 1).frame(width: 22, height: 22))
        }
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.system(size: 13, weight: .medium))
          .foregroundColor(theme.text)
        Text(caption)
          .font(.system(size: 11.5))
          .foregroundColor(theme.muted)
          .lineLimit(3)
      }

      Spacer(minLength: 12)

      accessory()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private func captureStage(theme: LineaTheme) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return HStack(alignment: .center, spacing: 20) {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 7) {
          Circle()
            .fill(stageDotColor(theme: theme))
            .frame(width: 7, height: 7)
          Text(stageEyebrowText)
            .font(.system(size: 12))
            .foregroundColor(theme.muted)
        }

        stageHeadline(theme: theme)

        Text(stageStatsSummary)
          .font(.system(size: 12).monospacedDigit())
          .foregroundColor(theme.muted)
          .lineLimit(1)

        HStack(spacing: 8) {
          captureActionButton(theme: theme)
        }
        .padding(.top, 4)
      }

      Spacer(minLength: 12)

      shortcutKeycapCard(theme: theme)
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.subtleSurface, in: shape)
    .overlay(
      shape.stroke(
        viewModel.isRecording ? theme.danger.opacity(0.65) : theme.border,
        lineWidth: 1
      )
    )
  }

  @ViewBuilder
  private func stageHeadline(theme: LineaTheme) -> some View {
    if viewModel.isRecording {
      Text("正在聆听，松开即上屏…")
        .font(.system(size: 20, weight: .semibold))
        .tracking(-0.35)
        .foregroundColor(theme.text)
    } else if !viewModel.hasActiveInstalledModel {
      Text("安装本地模型以开始听写")
        .font(.system(size: 20, weight: .semibold))
        .tracking(-0.35)
        .foregroundColor(theme.text)
    } else {
      Text("按住 \(viewModel.shortcutTitle) 说话，松开即上屏")
        .font(.system(size: 20, weight: .semibold))
        .tracking(-0.35)
        .foregroundColor(theme.text)
    }
  }

  private var stageStatsSummary: String {
    let privacy = viewModel.isStrictlyLocal ? "本地离线" : "本地识别 + 远端润色"
    if viewModel.historyRetention == .never {
      return "无痕模式（不保存历史） · \(privacy)"
    }
    return "今日 \(viewModel.todayCount) 条（\(HistoryFormatters.number(viewModel.todayCharacters)) 字） · 连续活跃 \(viewModel.activeStreakDays) 天 · \(privacy)"
  }

  @ViewBuilder
  private func captureActionButton(theme: LineaTheme) -> some View {
    let captureDisabled = (viewModel.isBusy && !viewModel.isRecording) || viewModel.isImportingModel
    if !viewModel.hasActiveInstalledModel {
      Button {
        viewModel.selectedTab = .modelEngine
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "arrow.down.circle")
            .font(.system(size: 12, weight: .medium))
          Text("安装本地模型")
        }
      }
      .buttonStyle(LineaInkButtonStyle())
    } else {
      Button {
        viewModel.onToggleCapture?()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: viewModel.isRecording ? "stop.fill" : "mic.fill")
            .font(.system(size: 11, weight: .semibold))
          Text(viewModel.isRecording ? "停止录音" : "开始测试录音")
        }
      }
      .buttonStyle(LineaInkButtonStyle(danger: viewModel.isRecording))
      .disabled(captureDisabled)
    }
  }

  private func shortcutKeycapCard(theme: LineaTheme) -> some View {
    let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    let keyShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
    return Button {
      viewModel.onRecordCustomShortcut?()
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        Text("全局触发键")
          .font(.system(size: 11))
          .foregroundColor(theme.muted)

        HStack(spacing: 5) {
          if let symbol = shortcutGlyph {
            Text(symbol)
              .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
              .foregroundColor(theme.text)
              .padding(.horizontal, 7)
              .frame(height: 24)
              .background(theme.subtleSurface, in: keyShape)
              .overlay(keyShape.stroke(theme.borderStrong, lineWidth: 1))
          }

          Text(viewModel.shortcutTitle)
            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
            .foregroundColor(theme.text)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(theme.subtleSurface, in: keyShape)
            .overlay(keyShape.stroke(theme.borderStrong, lineWidth: 1))
            .lineLimit(1)
        }

        Text("轻按开关 · 长按松手")
          .font(.system(size: 10.5))
          .foregroundColor(theme.muted)
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 10)
      .frame(minWidth: 146, alignment: .leading)
      .background(theme.controlFill, in: cardShape)
      .overlay(cardShape.stroke(theme.border, lineWidth: 1))
    }
    .buttonStyle(.plain)
    .disabled(viewModel.isBusy)
    .opacity(viewModel.isBusy ? 0.55 : 1.0)
    .help("点击自定义全局触发快捷键")
  }

  private var shortcutGlyph: String? {
    guard viewModel.customShortcut == nil else { return nil }
    switch viewModel.shortcutChoice {
    case .rightOption: return "⌥"
    case .rightControl: return "⌃"
    case .rightCommand: return "⌘"
    }
  }

  private func latestRecognitionSpecimen(latest: String, theme: LineaTheme) -> some View {
    let showDiff = viewModel.latestLLMApplied
      && viewModel.latestRawTranscript != nil
      && viewModel.latestRawTranscript != latest
    let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    return VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 8) {
        Text("最近识别")
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundColor(theme.text)
        if let app = viewModel.latestAppName, !app.isEmpty {
          Text("· \(app)")
            .font(.system(size: 12))
            .foregroundColor(theme.muted)
        }
        if viewModel.latestDuration > 0 {
          Text(String(format: "· %.1fs%@", viewModel.latestDuration, viewModel.latestLLMApplied ? " · 已润色" : ""))
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundColor(theme.muted)
        }
        Spacer(minLength: 8)
        if viewModel.lastPolishedAvailable {
          Button("复制润色前原文") { viewModel.onRevertLastPolish?() }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
        }
        Button("复制") { viewModel.onCopyText?(latest) }
          .buttonStyle(LineaQuietButtonStyle(compact: true))
      }

      if showDiff, let raw = viewModel.latestRawTranscript {
        HStack(alignment: .top, spacing: 0) {
          VStack(alignment: .leading, spacing: 6) {
            Text("原始识别")
              .font(.system(size: 11, weight: .semibold))
              .foregroundColor(theme.muted)
            Text(raw)
              .font(.system(size: 12.5))
              .lineSpacing(3.5)
              .foregroundColor(theme.muted)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .background(theme.subtleSurface)

          Rectangle()
            .fill(theme.border)
            .frame(width: 1)

          VStack(alignment: .leading, spacing: 6) {
            Text("最终上屏")
              .font(.system(size: 11, weight: .semibold))
              .foregroundColor(theme.success)
            Text(latest)
              .font(.system(size: 13))
              .lineSpacing(3.5)
              .foregroundColor(theme.text)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .background(theme.canvas)
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(cardShape)
        .overlay(cardShape.stroke(theme.border, lineWidth: 1))
      } else {
        Text(latest)
          .font(.system(size: 13.5))
          .lineSpacing(4)
          .foregroundColor(theme.text)
          .textSelection(.enabled)
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(theme.subtleSurface, in: cardShape)
          .overlay(cardShape.stroke(theme.border, lineWidth: 1))
      }
    }
  }

  private func inputAndAudioSection(theme: LineaTheme) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitleBar(title: "快捷键与收音", trailing: activeAudioInputTrailing)

      LineaGroupedSurface {
        LineaSettingsRow("收音模式", caption: captureModeCaption(viewModel.audioCaptureMode)) {
          LineaCaptureModeChips(
            selection: Binding(
              get: { viewModel.audioCaptureMode },
              set: { viewModel.onSelectCaptureMode?($0) }
            )
          )
          .disabled(viewModel.isBusy)
          .opacity(viewModel.isBusy ? 0.55 : 1.0)
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("触发快捷键", caption: "轻按开关，长按松手出字") {
          HStack(spacing: 8) {
            LineaShortcutModifierChips(
              activeChoice: viewModel.customShortcut == nil ? viewModel.shortcutChoice : nil,
              onSelect: { viewModel.onSelectShortcutChoice?($0) }
            )
            .disabled(viewModel.isBusy)
            .opacity(viewModel.isBusy ? 0.55 : 1.0)

            Button(viewModel.customShortcut.map { "自定义：\($0.title)" } ?? "自定义…") {
              viewModel.onRecordCustomShortcut?()
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
            .fixedSize()
            .disabled(viewModel.isBusy)
          }
          .fixedSize()
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("麦克风输入", caption: "优先内置麦可规避蓝牙 HFP 降质与延迟") {
          Picker("", selection: Binding(
            get: { viewModel.audioInputSelection },
            set: { viewModel.onSelectAudioInput?($0) }
          )) {
            Text("跟随系统默认").tag(AudioInputSelection.systemDefault)
            Text("优先内置麦克风（无蓝牙延迟）").tag(AudioInputSelection.builtInPreferred)
            if !viewModel.availableInputDevices.isEmpty {
              Divider()
              ForEach(viewModel.availableInputDevices, id: \.uid) { device in
                Text(device.name).tag(AudioInputSelection.deviceUID(device.uid))
              }
            }
          }
          .labelsHidden()
          .frame(maxWidth: 260, alignment: .trailing)
          .disabled(viewModel.isBusy)
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("标点风格", caption: viewModel.punctuationStyle.caption) {
          Picker("", selection: Binding(
            get: { viewModel.punctuationStyle },
            set: { viewModel.onSelectPunctuationStyle?($0) }
          )) {
            ForEach(PunctuationStyle.allCases, id: \.self) { style in
              Text(style.shortTitle).tag(style)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("实时悬浮字幕", caption: "说话时在光标附近低干扰预览已确认与草稿文字") {
          Toggle("", isOn: Binding(
            get: { viewModel.liveTranscriptPreview },
            set: { viewModel.onToggleLivePreview?($0) }
          ))
          .toggleStyle(.switch)
          .labelsHidden()
        }

        if viewModel.liveTranscriptPreview {
          HairlineDivider().padding(.leading, 32)

          HStack(alignment: .center, spacing: 16) {
            Text("跟随输入框光标")
              .font(.system(size: 12.5))
              .foregroundColor(theme.muted)
            Spacer(minLength: 16)
            Toggle("", isOn: Binding(
              get: { viewModel.livePreviewNearCursor },
              set: { viewModel.onToggleLivePreviewNearCursor?($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
          }
          .padding(.leading, 32)
          .padding(.trailing, 16)
          .padding(.vertical, 9)
        }
      }
    }
  }

  private var activeAudioInputTrailing: String? {
    effectiveAudioInputDevice(
      selection: viewModel.audioInputSelection,
      available: viewModel.availableInputDevices
    )?.name
  }

  private func stageDotColor(theme: LineaTheme) -> Color {
    if viewModel.isRecording { return theme.danger }
    if !viewModel.hasActiveInstalledModel { return theme.warning }
    return theme.success
  }

  private var stageEyebrowText: String {
    if viewModel.isRecording { return "正在聆听 · \(viewModel.audioCaptureMode.shortTitle)" }
    if !viewModel.hasActiveInstalledModel { return "尚未安装语音模型" }
    if viewModel.isBusy { return "正在处理语音…" }
    return "离线就绪 · \(viewModel.audioCaptureMode.shortTitle) · \(viewModel.selectedModelProfile.displayName)"
  }

  private func captureModeCaption(_ mode: AudioCaptureMode) -> String {
    switch mode {
    case .softGateOnly: "默认秒启（~40 ms），近场软门限抗背景干扰，不压低后台音频"
    case .standard: "秒启原始直录，安静环境高保真采集"
    case .nearFieldFocus: "苹果语音隔离（VPIO），极嘈杂多人环境可选，启动需约 0.5 秒"
    }
  }
}

private struct LineaCaptureModeChips: View {
  @Environment(\.colorScheme) private var colorScheme
  @Binding var selection: AudioCaptureMode

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let containerShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    let pillShape = RoundedRectangle(cornerRadius: 5, style: .continuous)

    HStack(spacing: 2) {
      ForEach(AudioCaptureMode.allCases, id: \.self) { mode in
        let isOn = selection == mode
        Button {
          selection = mode
        } label: {
          Text(shortChipTitle(mode))
            .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
            .foregroundColor(isOn ? theme.text : theme.muted)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(isOn ? theme.controlFill : Color.clear, in: pillShape)
            .overlay(
              pillShape.stroke(isOn ? theme.border : Color.clear, lineWidth: 0.75)
            )
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(theme.softSurface, in: containerShape)
    .overlay(containerShape.stroke(theme.border, lineWidth: 1))
  }

  private func shortChipTitle(_ mode: AudioCaptureMode) -> String {
    switch mode {
    case .softGateOnly: "极速降噪"
    case .standard: "标准直录"
    case .nearFieldFocus: "深度隔离"
    }
  }
}

private struct LineaShortcutModifierChips: View {
  @Environment(\.colorScheme) private var colorScheme
  let activeChoice: PushToTalkShortcut?
  let onSelect: (PushToTalkShortcut) -> Void

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let containerShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    let pillShape = RoundedRectangle(cornerRadius: 5, style: .continuous)

    HStack(spacing: 2) {
      ForEach(PushToTalkShortcut.allCases, id: \.self) { choice in
        let isOn = activeChoice == choice
        Button {
          onSelect(choice)
        } label: {
          Text(choice.title)
            .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
            .foregroundColor(isOn ? theme.text : theme.muted)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(isOn ? theme.controlFill : Color.clear, in: pillShape)
            .overlay(
              pillShape.stroke(isOn ? theme.border : Color.clear, lineWidth: 0.75)
            )
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(theme.softSurface, in: containerShape)
    .overlay(containerShape.stroke(theme.border, lineWidth: 1))
  }
}

// MARK: - Page 3: History & Insights (Faithful to Full Linea insights-current.png)

private enum HistorySubTab: Hashable {
  case overview
  case history
}

@MainActor
private enum HistoryFormatters {
  static let decimal: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
  }()

  static let timestamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm:ss"
    return f
  }()

  static func number(_ value: Int) -> String {
    decimal.string(from: NSNumber(value: value)) ?? "\(value)"
  }

  static func date(_ value: Date) -> String {
    timestamp.string(from: value)
  }
}

struct HistoryPageView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel
  @State private var subTab: HistorySubTab = .overview
  @State private var searchQuery: String = ""
  @State private var selectedEntryID: String? = nil
  @State private var cachedFilteredEntries: [HistoryEntry] = []

  private func refreshFilteredEntries() {
    cachedFilteredEntries = filteredHistoryEntries(viewModel.historyEntries, query: searchQuery)
  }

  private func resolvedSelectedEntry(in entries: [HistoryEntry]) -> HistoryEntry? {
    if let selectedEntryID, let match = entries.first(where: { $0.id == selectedEntryID }) {
      return match
    }
    return entries.first
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    VStack(spacing: 0) {
      LineaUnderlineTabBar(
        items: [
          LineaUnderlineTabItem(id: HistorySubTab.overview, title: "概览"),
          LineaUnderlineTabItem(
            id: HistorySubTab.history,
            title: "全部历史",
            badge: viewModel.historyEntries.isEmpty ? nil : "\(viewModel.historyEntries.count)"
          ),
        ],
        selection: $subTab
      )
      .padding(.horizontal, 32)
      .padding(.top, 10)

      if subTab == .overview {
        overviewTab(theme: theme)
      } else {
        historySplitTab(theme: theme)
      }
    }
    .onAppear { refreshFilteredEntries() }
    .onChange(of: searchQuery) { _ in refreshFilteredEntries() }
    .onChange(of: viewModel.historyEntries) { _ in refreshFilteredEntries() }
  }

  // MARK: Overview Tab (Flat Editorial Hairline Grid — insights-current.png)

  private func overviewTab(theme: LineaTheme) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if viewModel.historyRetention == .never {
          LineaStatusNotice(
            tone: .info,
            message: "当前为无痕模式，不保存听写历史与活跃统计"
          ) {
            Button("恢复保存") { viewModel.onSetHistoryRetention?(.keep500) }
              .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
          .padding(.bottom, 20)
        }

        HStack(alignment: .top, spacing: 0) {
          // Left Column (~58%): Hero Character Metric & Saved Time
          VStack(alignment: .leading, spacing: 0) {
            Text("保留听写")
              .font(.system(size: 13, weight: .medium))
              .foregroundColor(theme.muted)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(HistoryFormatters.number(viewModel.totalRetainedCharacters))
                .font(.system(size: 42, weight: .bold, design: .monospaced))
                .tracking(-1.5)
                .foregroundColor(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
              Text("字")
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(theme.muted)
            }
            .padding(.top, 10)

            HStack(spacing: 7) {
              Image(systemName: "clock")
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(theme.muted)
              Text("预计节省约 \(viewModel.estimatedMinutesSaved) 分钟")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
                .foregroundColor(theme.text)
            }
            .padding(.top, 12)

            Spacer(minLength: 24)

            HStack(alignment: .center, spacing: 12) {
              Text("共 \(viewModel.historyEntries.count) 条 · 今日 \(viewModel.todayCount) 条")
                .font(.system(size: 12).monospacedDigit())
                .foregroundColor(theme.muted)
              Spacer(minLength: 8)
              Button {
                subTab = .history
              } label: {
                HStack(spacing: 5) {
                  Text("查看历史")
                  Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .medium))
                }
              }
              .buttonStyle(LineaQuietButtonStyle())
            }
          }
          .padding(.trailing, 28)
          .frame(maxWidth: .infinity, alignment: .topLeading)

          Rectangle()
            .fill(theme.border)
            .frame(width: 1)

          // Right Column (~42%): Main Apps Distribution
          VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text("常用应用")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.25)
                .foregroundColor(theme.text)
              Spacer(minLength: 8)
              if let top = viewModel.topAppsUsage.first {
                Text("最常用于 \(top.name)")
                  .font(.system(size: 12))
                  .foregroundColor(theme.muted)
                  .lineLimit(1)
              }
            }

            if viewModel.topAppsUsage.isEmpty {
              Text("暂无应用分布统计")
                .font(.system(size: 12.5))
                .foregroundColor(theme.muted)
                .padding(.top, 18)
            } else {
              VStack(alignment: .leading, spacing: 14) {
                ForEach(viewModel.topAppsUsage.prefix(4)) { slice in
                  HStack(spacing: 11) {
                    appTile(name: slice.name, theme: theme)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(slice.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                      Text("\(Int((slice.share * 100).rounded()))% · \(slice.count) 条")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundColor(theme.muted)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    GeometryReader { geo in
                      ZStack(alignment: .leading) {
                        Capsule()
                          .fill(theme.border)
                        Capsule()
                          .fill(theme.action)
                          .frame(width: max(6, geo.size.width * slice.share))
                      }
                    }
                    .frame(width: 104, height: 6)
                  }
                }
              }
              .padding(.top, 16)
            }
          }
          .padding(.leading, 28)
          .frame(minWidth: 270, idealWidth: 310, maxWidth: 318, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)

        HairlineDivider()
          .padding(.vertical, 24)

        // Lower Full-Width Activity Calendar
        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("连续活跃 \(viewModel.activeStreakDays) 天")
              .font(.system(size: 17, weight: .semibold))
              .tracking(-0.25)
              .foregroundColor(theme.text)
            Spacer(minLength: 8)
            Text("最长连续  |  \(viewModel.longestStreakDays) 天")
              .font(.system(size: 12).monospacedDigit())
              .foregroundColor(theme.muted)
          }

          LineaActivityCalendar(entries: viewModel.historyEntries)
            .padding(.top, 18)

          HStack(spacing: 5) {
            Text("少")
              .font(.system(size: 11))
              .foregroundColor(theme.muted)
            ForEach(0..<5, id: \.self) { level in
              RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(theme.heatmapColor(level: level))
                .frame(width: 11, height: 11)
            }
            Text("多")
              .font(.system(size: 11))
              .foregroundColor(theme.muted)
            Spacer(minLength: 0)
          }
          .padding(.top, 14)

          HairlineDivider()
            .padding(.top, 14)
        }
      }
      .frame(maxWidth: 880, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
  }

  private func appTile(name: String, theme: LineaTheme) -> some View {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let isGeneric = trimmed.isEmpty || trimmed == "其他应用"
    return ZStack {
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(theme.softSurface)
      if isGeneric {
        Image(systemName: "macwindow")
          .font(.system(size: 12.5, weight: .regular))
          .foregroundColor(theme.text)
      } else {
        Text(String(trimmed.prefix(1)).uppercased())
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(theme.text)
      }
    }
    .frame(width: 28, height: 28)
  }

  // MARK: Full History Master-Detail Tab

  private func historySplitTab(theme: LineaTheme) -> some View {
    let entries = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? viewModel.historyEntries
      : cachedFilteredEntries
    let currentSelected = resolvedSelectedEntry(in: entries)
    return HStack(spacing: 0) {
      // Left Master List (inset selection pills — zero safe-area bleed)
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 12))
            .foregroundColor(theme.muted)
          TextField("搜索历史记录…", text: $searchQuery)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundColor(theme.text)
          if !searchQuery.isEmpty {
            Button { searchQuery = "" } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundColor(theme.muted)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)

        HairlineDivider()

        if entries.isEmpty {
          Text(
            viewModel.historyRetention == .never
              ? "无痕模式已开启，不保存历史记录"
              : (searchQuery.isEmpty ? "暂无听写历史" : "无匹配记录")
          )
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(entries, id: \.id) { entry in
                HistoryMasterRow(
                  entry: entry,
                  isSelected: currentSelected?.id == entry.id,
                  theme: theme
                ) {
                  selectedEntryID = entry.id
                }
              }
            }
            .padding(.vertical, 6)
          }
          .lineaSoftScrollEdge()
        }
      }
      .frame(width: 310)

      Rectangle()
        .fill(theme.border)
        .frame(width: 1)

      // Right Detail Reader
      VStack(alignment: .leading, spacing: 16) {
        if let entry = currentSelected {
          HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
              Text(HistoryFormatters.date(entry.createdAt))
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(theme.text)
              Text("\(entry.appName ?? "未记录应用") · \(String(format: "%.1f", entry.duration)) 秒 · \(entry.text.count) 字")
                .font(.system(size: 12).monospacedDigit())
                .foregroundColor(theme.muted)
            }
            Spacer(minLength: 8)
            Button("复制") { viewModel.onCopyText?(entry.text) }
              .buttonStyle(LineaInkButtonStyle(compact: true))
            Button("修正入库") { viewModel.onCorrectHistoryEntry?(entry) }
              .buttonStyle(LineaQuietButtonStyle(compact: true))
            Button {
              viewModel.onDeleteHistoryEntry?(entry)
            } label: {
              Image(systemName: "trash")
                .font(.system(size: 11.5))
                .frame(width: 14, height: 14)
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
            .help("删除此记录")
          }

          HairlineDivider()

          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              Text(entry.text)
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundColor(theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

              if let raw = entry.rawText, !raw.isEmpty, raw != entry.text {
                VStack(alignment: .leading, spacing: 8) {
                  HStack {
                    Text("润色前原文")
                      .font(.system(size: 12, weight: .medium))
                      .foregroundColor(theme.muted)
                    Spacer()
                    Button("复制原文") { viewModel.onCopyText?(raw) }
                      .buttonStyle(LineaQuietButtonStyle(compact: true))
                  }

                  HStack(alignment: .top, spacing: 12) {
                    Rectangle()
                      .fill(theme.borderStrong)
                      .frame(width: 2)
                    Text(raw)
                      .font(.system(size: 13))
                      .lineSpacing(4)
                      .foregroundColor(theme.muted)
                      .textSelection(.enabled)
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .fixedSize(horizontal: false, vertical: true)
                }
              }
            }
          }
          .lineaSoftScrollEdge()
        } else {
          Text("选择一条记录查看详情")
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

private struct HistoryMasterRow: View {
  let entry: HistoryEntry
  let isSelected: Bool
  let theme: LineaTheme
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: action) {
      VStack(alignment: .leading, spacing: 4) {
        Text(entry.text.replacingOccurrences(of: "\n", with: " "))
          .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
          .foregroundColor(theme.text)
          .lineLimit(2)
          .multilineTextAlignment(.leading)

        HStack(spacing: 6) {
          Text(HistoryFormatters.date(entry.createdAt))
            .font(.system(size: 10.5, design: .monospaced))
          if let app = entry.appName, !app.isEmpty {
            Text("· \(app)")
              .font(.system(size: 10.5))
              .lineLimit(1)
          }
          if entry.llmApplied == true {
            Text("· 润色")
              .font(.system(size: 10.5))
              .foregroundColor(theme.success)
          }
          Spacer(minLength: 4)
          Text(String(format: "%.1fs", entry.duration))
            .font(.system(size: 10.5, design: .monospaced))
        }
        .foregroundColor(theme.muted)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected ? theme.hoverSurface : (hovered ? theme.subtleSurface : Color.clear),
        in: shape
      )
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 8)
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: 0.1), value: hovered)
  }
}

// MARK: - 16-Week Monochrome Activity Calendar (Faithful to Full Linea insightsCalendar.ts)

private struct ActivityMonthMarker: Identifiable {
  let id: String
  let label: String
  let column: Int
}

private struct ActivityCalendarGridModel {
  let cells: [HistoryActivityDay?]
  let weekCount: Int
  let maximum: Int
  let monthMarkers: [ActivityMonthMarker]
  let today: Date
  let calendar: Calendar
}

private struct LineaActivityCalendar: View {
  @Environment(\.colorScheme) private var colorScheme
  let entries: [HistoryEntry]

  private let cellSize: CGFloat = 13
  private let cellGap: CGFloat = 4.5
  private let weekdayWidth: CGFloat = 24
  private let weekdayGap: CGFloat = 8
  private let weekdayLabels = ["日", "一", "二", "三", "四", "五", "六"]

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let model = buildModel()
    let colStep = cellSize + cellGap
    let gridWidth = CGFloat(model.weekCount) * cellSize + CGFloat(max(0, model.weekCount - 1)) * cellGap

    VStack(alignment: .leading, spacing: 6) {
      // Month markers aligned over week columns
      ZStack(alignment: .leading) {
        ForEach(model.monthMarkers) { marker in
          Text(marker.label)
            .font(.system(size: 11))
            .foregroundColor(theme.muted)
            .fixedSize()
            .offset(x: CGFloat(marker.column) * colStep)
        }
      }
      .frame(width: gridWidth, height: 15, alignment: .leading)
      .padding(.leading, weekdayWidth + weekdayGap)

      // Weekday labels + 7-row × N-week monochrome grid
      HStack(alignment: .top, spacing: weekdayGap) {
        VStack(alignment: .leading, spacing: cellGap) {
          ForEach(Array(weekdayLabels.enumerated()), id: \.offset) { _, label in
            Text(label)
              .font(.system(size: 10.5))
              .foregroundColor(theme.muted)
              .frame(width: weekdayWidth, height: cellSize, alignment: .leading)
          }
        }

        HStack(alignment: .top, spacing: cellGap) {
          ForEach(0..<model.weekCount, id: \.self) { week in
            VStack(spacing: cellGap) {
              ForEach(0..<7, id: \.self) { row in
                if let day = model.cells[week * 7 + row] {
                  let level = historyActivityLevel(characters: day.characters, maximum: model.maximum)
                  let isToday = model.calendar.isDate(day.date, inSameDayAs: model.today)
                  activityCell(level: level, isToday: isToday, theme: theme)
                    .help("\(day.count) 条 · \(day.characters) 字")
                } else {
                  Color.clear
                    .frame(width: cellSize, height: cellSize)
                }
              }
            }
          }
        }
      }
    }
  }

  private func buildModel() -> ActivityCalendarGridModel {
    let calendar = Calendar.current
    let today = Date()
    let days = historyActivity(entries: entries, endingAt: today, days: 16 * 7, calendar: calendar)
    let maximum = days.map(\.characters).max() ?? 0
    let leading = days.first.map { max(0, min(6, calendar.component(.weekday, from: $0.date) - 1)) } ?? 0
    var cells: [HistoryActivityDay?] = Array(repeating: nil, count: leading) + days.map { Optional($0) }
    let remainder = cells.count % 7
    if remainder != 0 {
      cells.append(contentsOf: Array(repeating: nil, count: 7 - remainder))
    }
    let weekCount = max(1, cells.count / 7)
    let monthMarkers = buildMonthMarkers(days: days, leading: leading, calendar: calendar)
    return ActivityCalendarGridModel(
      cells: cells,
      weekCount: weekCount,
      maximum: maximum,
      monthMarkers: monthMarkers,
      today: today,
      calendar: calendar
    )
  }

  @ViewBuilder
  private func activityCell(level: Int, isToday: Bool, theme: LineaTheme) -> some View {
    if isToday {
      ZStack {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
          .fill(theme.canvas)
        RoundedRectangle(cornerRadius: 1.8, style: .continuous)
          .fill(theme.heatmapColor(level: level))
          .padding(2)
        RoundedRectangle(cornerRadius: 3, style: .continuous)
          .stroke(theme.text, lineWidth: 1)
      }
      .frame(width: cellSize, height: cellSize)
    } else {
      RoundedRectangle(cornerRadius: 3, style: .continuous)
        .fill(theme.heatmapColor(level: level))
        .frame(width: cellSize, height: cellSize)
    }
  }

  private func buildMonthMarkers(
    days: [HistoryActivityDay],
    leading: Int,
    calendar: Calendar
  ) -> [ActivityMonthMarker] {
    var markers: [ActivityMonthMarker] = []
    var lastMonthKey = ""

    for (index, day) in days.enumerated() {
      let comps = calendar.dateComponents([.year, .month], from: day.date)
      let year = comps.year ?? 0
      let month = comps.month ?? 1
      let key = "\(year)-\(month)"
      guard key != lastMonthKey else { continue }
      lastMonthKey = key

      let column = (leading + index) / 7
      let marker = ActivityMonthMarker(id: key, label: "\(month)月", column: column)
      if let prev = markers.last, column - prev.column < 2 {
        markers[markers.count - 1] = marker
      } else {
        markers.append(marker)
      }
    }
    return markers
  }
}
