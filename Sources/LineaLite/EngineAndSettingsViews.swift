import AppKit
import SwiftUI

// MARK: - Page 2: Model Engine (Editorial Underline Tabs + 2x2 ASR Grid + Dedicated LLM Tab)

struct ModelEnginePageView: View {
  private enum EngineTab: Hashable {
    case asr
    case llm
  }

  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  @State private var selectedTab: EngineTab = .asr
  @State private var selectedMirror: ModelDownloadMirror = .hfMirror
  @State private var customMirrorInput: String = ""
  @State private var customMirrorError: String? = nil
  @State private var llmBaseURL: String = ""
  @State private var llmModel: String = ""
  @State private var llmAPIKey: String = ""
  @State private var llmTimeout: TimeInterval = 4.0
  @State private var llmMode: LLMProcessingMode = .appAdaptive
  @State private var llmSendContext: Bool = true
  @State private var llmEnabled: Bool = false
  @State private var pendingDeleteProfile: QwenModelProfile? = nil

  private let standardTimeouts: [TimeInterval] = [2.5, 4.0, 6.0, 8.0]
  private let gridColumns = [
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
  ]

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)

    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        LineaUnderlineTabBar(
          items: [
            LineaUnderlineTabItem(
              id: EngineTab.asr,
              title: "本地语音识别 (ASR)",
              badge: viewModel.installedModels.isEmpty ? nil : "\(viewModel.installedModels.count)"
            ),
            LineaUnderlineTabItem(
              id: EngineTab.llm,
              title: "文本润色 (LLM)",
              showDot: llmEnabled
            ),
          ],
          selection: $selectedTab
        )

        if selectedTab == .asr {
          asrSection(theme: theme)
        } else {
          llmSection(theme: theme)
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
    .onAppear {
      selectedMirror = viewModel.downloadSource.mirror
      customMirrorInput = viewModel.downloadSource.customBaseURL
      syncLLMFieldsFromModel()
      if viewModel.expandLLMConfig {
        selectedTab = .llm
        viewModel.expandLLMConfig = false
      }
      viewModel.refreshPartialDownloadSizes()
    }
    .onChange(of: viewModel.expandLLMConfig) { shouldExpand in
      if shouldExpand {
        selectedTab = .llm
        viewModel.expandLLMConfig = false
      }
    }
    .onChange(of: viewModel.downloadSource) { updated in
      // Only sync from ViewModel when the user isn't mid-edit entering a new custom mirror URL.
      if !(selectedMirror == .customTeam && updated.mirror != .customTeam && !customMirrorInput.isEmpty) {
        selectedMirror = updated.mirror
      }
      if !updated.customBaseURL.isEmpty || selectedMirror != .customTeam {
        customMirrorInput = updated.customBaseURL
      }
    }
    .onChange(of: viewModel.llmConfig) { _ in syncLLMFieldsFromModel() }
    .onChange(of: viewModel.llmAPIKey) { llmAPIKey = $0 }
    .alert(
      "移除本地模型？",
      isPresented: Binding(
        get: { pendingDeleteProfile != nil },
        set: { if !$0 { pendingDeleteProfile = nil } }
      )
    ) {
      Button("取消", role: .cancel) { pendingDeleteProfile = nil }
      Button("移除", role: .destructive) {
        if let profile = pendingDeleteProfile {
          viewModel.onRemoveModel?(profile)
        }
        pendingDeleteProfile = nil
      }
    } message: {
      if let profile = pendingDeleteProfile {
        Text("将删除 \(profile.displayName) 的本地权重文件，随时可重新下载。")
      }
    }
  }

  @ViewBuilder
  private func asrSection(theme: LineaTheme) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitleBar(title: "本地语音模型", trailing: asrSummaryTrailing)

      if let error = viewModel.downloadError {
        LineaStatusNotice(tone: .danger, message: error) {
          Button("忽略") {
            viewModel.downloadError = nil
          }
          .buttonStyle(LineaQuietButtonStyle(compact: true))
        }
      }

      LazyVGrid(columns: gridColumns, spacing: 12) {
        ForEach(QwenModelProfile.allCases, id: \.self) { profile in
          ASRModelTile(
            profile: profile,
            installed: viewModel.installedModels[profile],
            isActive: viewModel.selectedModelProfile == profile
              && viewModel.installedModels[profile] != nil,
            isRecommended: viewModel.hardwareRecommendation.profile == profile,
            activeDownload: viewModel.activeDownload?.artifact.profile == profile
              ? viewModel.activeDownload
              : nil,
            anyDownloadRunning: viewModel.activeDownload != nil,
            canModify: viewModel.canModifyModel,
            selectedArtifact: Binding(
              get: { viewModel.artifactForDownload(profile: profile) ?? profile.artifacts[0] },
              set: { viewModel.selectedArtifacts[profile] = $0 }
            ),
            resumableBytes: {
              let art = viewModel.artifactForDownload(profile: profile)
              return art.flatMap { viewModel.partialDownloadSizes[$0.sha256] } ?? 0
            }(),
            onSelect: { viewModel.onSelectModelProfile?(profile) },
            onDownload: { artifact in
              if selectedMirror == .customTeam {
                let trimmed = customMirrorInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != viewModel.downloadSource.customBaseURL || viewModel.downloadSource.mirror != .customTeam {
                  var updated = viewModel.downloadSource
                  updated.mirror = .customTeam
                  updated.customBaseURL = trimmed
                  if let err = viewModel.onUpdateDownloadSource?(updated) {
                    customMirrorError = err
                    return
                  }
                  customMirrorError = nil
                }
              }
              viewModel.onDownloadModel?(artifact)
            },
            onCancelDownload: { viewModel.onCancelModelDownload?() },
            onReveal: { viewModel.onRevealModel?(profile) },
            onDelete: { pendingDeleteProfile = profile }
          )
        }
      }

      LineaGroupedSurface {
        LineaSettingsRow("下载镜像源", caption: "支持 HTTP Range 断点续传与强制 SHA-256 校验") {
          Picker("", selection: Binding(
            get: { selectedMirror },
            set: { newMirror in
              selectedMirror = newMirror
              customMirrorError = nil
              if newMirror != .customTeam {
                var updated = viewModel.downloadSource
                updated.mirror = newMirror
                _ = viewModel.onUpdateDownloadSource?(updated)
              } else {
                let trimmed = customMirrorInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                  var updated = viewModel.downloadSource
                  updated.mirror = .customTeam
                  updated.customBaseURL = trimmed
                  customMirrorError = viewModel.onUpdateDownloadSource?(updated)
                }
              }
            }
          )) {
            ForEach(ModelDownloadMirror.allCases, id: \.self) { mirror in
              Text(mirror.shortTitle).tag(mirror)
            }
          }
          .labelsHidden()
          .fixedSize()
        }

        if selectedMirror == .customTeam {
          HairlineDivider().padding(.leading, 16)
          SettingKeyValueRow("镜像地址", caption: "目录 URL 或 {repo}/{filename}") {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 8) {
                TextField(
                  "https://models.company.internal/linea-models/",
                  text: $customMirrorInput
                )
                .lineaInputField(compact: true)
                .onSubmit { saveCustomMirror() }
                Button("保存") { saveCustomMirror() }
                  .buttonStyle(LineaInkButtonStyle(compact: true))
              }
              if let customMirrorError {
                Text(customMirrorError)
                  .font(.system(size: 11.5))
                  .foregroundColor(theme.danger)
              }
            }
          }
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow(
          "文本润色 (LLM)",
          caption: llmEnabled
            ? "已启用后置润色与纠错，超时自动回退原文"
            : "可选接入本地 Ollama / LM Studio 或兼容接口"
        ) {
          Button {
            selectedTab = .llm
          } label: {
            HStack(spacing: 6) {
              if llmEnabled {
                Circle()
                  .fill(theme.success)
                  .frame(width: 6, height: 6)
              }
              Text(llmEnabled ? viewModel.llmConfig.summaryLabel : "前往配置")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(llmEnabled ? theme.success : theme.text)
                .lineLimit(1)
              Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(theme.muted)
            }
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.top, 4)
    }
  }

  @ViewBuilder
  private func llmSection(theme: LineaTheme) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitleBar(title: "文本润色与纠错", trailing: llmSummaryTrailing)

      LineaGroupedSurface {
        LineaSettingsRow(
          "启用文本润色",
          caption: "兼容本地 Ollama、LM Studio 或 HTTPS OpenAI 接口，超时自动回退原文"
        ) {
          Toggle("启用文本润色", isOn: Binding(
            get: { llmEnabled },
            set: { newValue in
              let saved = saveLLM(enabledOverride: newValue)
              llmEnabled = saved ? newValue : viewModel.llmConfig.enabled
            }
          ))
          .toggleStyle(.switch)
          .labelsHidden()
        }

        HairlineDivider().padding(.leading, 16)

        SettingKeyValueRow("快速预设") {
          HStack(spacing: 6) {
            presetButton("Ollama 3B") {
              llmBaseURL = "http://127.0.0.1:11434/v1"
              llmModel = "qwen2.5:3b"
              viewModel.llmTestMessage = nil
            }
            presetButton("Ollama 1.7B") {
              llmBaseURL = "http://127.0.0.1:11434/v1"
              llmModel = "qwen3:1.7b"
              viewModel.llmTestMessage = nil
            }
            presetButton("LM Studio") {
              llmBaseURL = "http://127.0.0.1:1234/v1"
              llmModel = "qwen2.5-3b-instruct"
              viewModel.llmTestMessage = nil
            }
            presetButton("DeepSeek") {
              llmBaseURL = "https://api.deepseek.com/v1"
              llmModel = "deepseek-chat"
              viewModel.llmTestMessage = nil
            }
          }
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("整理模式", caption: modeDescription(llmMode)) {
          Picker("", selection: $llmMode) {
            ForEach(LLMProcessingMode.allCases, id: \.self) { mode in
              Text(mode.shortTitle).tag(mode)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }

        HairlineDivider().padding(.leading, 16)

        SettingKeyValueRow("接口地址") {
          TextField("http://127.0.0.1:11434/v1", text: $llmBaseURL)
            .lineaInputField()
        }

        HairlineDivider().padding(.leading, 16)

        SettingKeyValueRow("模型名称") {
          TextField("qwen2.5:3b", text: $llmModel)
            .lineaInputField()
        }

        HairlineDivider().padding(.leading, 16)

        SettingKeyValueRow("API Key", caption: "存于 macOS 钥匙串") {
          SecureField("本地 Ollama 可留空", text: $llmAPIKey)
            .lineaInputField()
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow("超时回退") {
          Picker("", selection: $llmTimeout) {
            ForEach(availableTimeouts, id: \.self) { value in
              Text(String(format: "%.1f 秒", value)).tag(value)
            }
          }
          .labelsHidden()
          .fixedSize()
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow(
          "附带上下文",
          caption: "传递当前应用与输入框上下文以提升准确度"
        ) {
          Toggle("附带上下文", isOn: $llmSendContext)
            .toggleStyle(.switch)
            .labelsHidden()
        }

        HairlineDivider()

        HStack(spacing: 10) {
          if let message = viewModel.llmTestMessage {
            HStack(spacing: 6) {
              Circle()
                .fill(viewModel.llmTestSucceeded == true ? theme.success : theme.danger)
                .frame(width: 6, height: 6)
              Text(message)
                .font(.system(size: 12))
                .foregroundColor(
                  viewModel.llmTestSucceeded == true ? theme.success : theme.danger
                )
                .lineLimit(2)
            }
          }

          Spacer(minLength: 12)

          Button {
            viewModel.onTestLLMConnection?(
              buildCurrentLLMConfig(),
              llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
          } label: {
            if viewModel.isTestingLLM {
              HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("测试中")
              }
            } else {
              Text("测试连接")
            }
          }
          .buttonStyle(LineaQuietButtonStyle())
          .disabled(viewModel.isTestingLLM)

          Button("保存配置") {
            _ = saveLLM(enabledOverride: llmEnabled)
          }
          .buttonStyle(LineaInkButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
    }
  }

  private var asrSummaryTrailing: String {
    if let active = viewModel.installedModels[viewModel.selectedModelProfile] {
      return "\(viewModel.hardwareRecommendation.chipLabel) \(viewModel.hardwareRecommendation.memoryGB) GB · 当前：\(active.profile.shortLabel) (\(active.artifact.variantLabel))"
    }
    return viewModel.hardwareRecommendation.summaryText
  }

  private var llmSummaryTrailing: String? {
    if hasUnsavedLLMChanges {
      return "有未保存更改"
    }
    return viewModel.llmConfig.enabled ? viewModel.llmConfig.summaryLabel : "未开启"
  }

  private var hasUnsavedLLMChanges: Bool {
    llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines) != viewModel.llmConfig.baseURL
      || llmModel.trimmingCharacters(in: .whitespacesAndNewlines) != viewModel.llmConfig.model
      || abs(llmTimeout - viewModel.llmConfig.clampedTimeout) > 0.05
      || llmMode != viewModel.llmConfig.mode
      || llmSendContext != viewModel.llmConfig.sendWindowContext
      || llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) != viewModel.llmAPIKey
  }

  private func saveCustomMirror() {
    var updated = viewModel.downloadSource
    updated.mirror = .customTeam
    updated.customBaseURL = customMirrorInput.trimmingCharacters(in: .whitespacesAndNewlines)
    customMirrorError = viewModel.onUpdateDownloadSource?(updated)
  }

  private var availableTimeouts: [TimeInterval] {
    if standardTimeouts.contains(llmTimeout) {
      return standardTimeouts
    }
    return (standardTimeouts + [llmTimeout]).sorted()
  }

  private func modeDescription(_ mode: LLMProcessingMode) -> String {
    switch mode {
    case .appAdaptive: "终端单行、IDE 保护代码、聊天自然润色"
    case .oralPolish: "改口修正、去除口语冗余并智能排版"
    case .typoOnly: "仅修正同音错字与术语，不改原句式"
    }
  }

  private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .buttonStyle(LineaQuietButtonStyle(compact: true))
  }

  private func syncLLMFieldsFromModel() {
    llmEnabled = viewModel.llmConfig.enabled
    llmBaseURL = viewModel.llmConfig.baseURL
    llmModel = viewModel.llmConfig.model
    llmTimeout = viewModel.llmConfig.clampedTimeout
    llmMode = viewModel.llmConfig.mode
    llmSendContext = viewModel.llmConfig.sendWindowContext
    llmAPIKey = viewModel.llmAPIKey
  }

  private func buildCurrentLLMConfig(enabledOverride: Bool? = nil) -> LLMCorrectionConfig {
    LLMCorrectionConfig(
      enabled: enabledOverride ?? llmEnabled,
      baseURL: llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
      model: llmModel.trimmingCharacters(in: .whitespacesAndNewlines),
      timeoutSeconds: llmTimeout,
      sendWindowContext: llmSendContext,
      mode: llmMode,
      customPrompts: viewModel.llmConfig.customPrompts
    )
  }

  @discardableResult
  private func saveLLM(enabledOverride: Bool) -> Bool {
    viewModel.onSaveLLMConfig?(
      buildCurrentLLMConfig(enabledOverride: enabledOverride),
      llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    ) ?? false
  }
}

private struct ASRModelTile: View {
  @Environment(\.colorScheme) private var colorScheme
  let profile: QwenModelProfile
  let installed: InstalledQwenModel?
  let isActive: Bool
  let isRecommended: Bool
  let activeDownload: ModelDownloadProgress?
  let anyDownloadRunning: Bool
  let canModify: Bool
  @Binding var selectedArtifact: QwenModelArtifact
  let resumableBytes: Int64
  let onSelect: () -> Void
  let onDownload: (QwenModelArtifact) -> Void
  let onCancelDownload: () -> Void
  let onReveal: () -> Void
  let onDelete: () -> Void

  @State private var hovered = false

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let isClickable = installed != nil && !isActive && canModify
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(profile.displayName)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundColor(theme.text)
          .lineLimit(1)

        if isRecommended && !isActive {
          Text("推荐本机")
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(theme.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.subtleSurface, in: Capsule())
            .overlay(Capsule().stroke(theme.borderStrong, lineWidth: 1))
        }

        Spacer(minLength: 4)

        if isActive {
          HStack(spacing: 5) {
            Circle()
              .fill(theme.success)
              .frame(width: 6, height: 6)
            Text("使用中")
              .font(.system(size: 11, weight: .medium))
              .foregroundColor(theme.success)
          }
        } else if installed != nil {
          Text("已安装")
            .font(.system(size: 11))
            .foregroundColor(theme.muted)
        } else {
          Text(selectedArtifact.formattedSize)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(theme.muted)
        }
      }

      Text(specLine)
        .font(.system(size: 11.5))
        .foregroundColor(theme.muted)
        .lineLimit(1)

      Spacer(minLength: 6)

      if let dl = activeDownload {
        VStack(alignment: .leading, spacing: 6) {
          GeometryReader { geo in
            let fraction = (dl.stage == .verifying || dl.stage == .installing)
              ? 1.0
              : dl.fractionCompleted
            ZStack(alignment: .leading) {
              Capsule().fill(theme.border)
              Capsule()
                .fill(theme.action)
                .frame(width: max(4, geo.size.width * fraction))
            }
          }
          .frame(height: 3.5)

          HStack {
            Text(downloadCaption(dl))
              .font(.system(size: 11, design: .monospaced))
              .foregroundColor(theme.muted)
              .lineLimit(1)
            Spacer(minLength: 6)
            Button("取消", action: onCancelDownload)
              .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
        }
      } else if let installed {
        HStack(spacing: 8) {
          if profile.downloadableArtifacts.count > 1 {
            Menu {
              ForEach(profile.downloadableArtifacts, id: \.sha256) { artifact in
                Button {
                  selectedArtifact = artifact
                  if artifact.sha256 != installed.artifact.sha256 {
                    onDownload(artifact)
                  }
                } label: {
                  let current = artifact.sha256 == installed.artifact.sha256 ? " (当前)" : ""
                  Text("\(artifact.variantLabel) · \(artifact.formattedSize)\(current)")
                }
              }
            } label: {
              Text("\(installed.artifact.variantLabel) ▾")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(theme.muted)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!canModify)
            .help("切换量化版本")
          } else {
            Text(installed.artifact.variantLabel)
              .font(.system(size: 11, design: .monospaced))
              .foregroundColor(theme.muted)
          }

          Spacer(minLength: 4)

          if !isActive {
            Button("切换", action: onSelect)
              .buttonStyle(LineaQuietButtonStyle(compact: true))
              .disabled(!canModify)
          }

          Menu {
            Button("在 Finder 中显示", action: onReveal)
            if !isActive {
              Divider()
              Button("移除本地模型…", role: .destructive, action: onDelete)
                .disabled(!canModify)
            }
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 12, weight: .medium))
              .foregroundColor(theme.muted)
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .help("更多操作")
        }
      } else {
        HStack(spacing: 8) {
          if profile.downloadableArtifacts.count > 1 {
            Menu {
              ForEach(profile.downloadableArtifacts, id: \.sha256) { artifact in
                Button {
                  selectedArtifact = artifact
                } label: {
                  let prefix = artifact.sha256 == selectedArtifact.sha256 ? "✓ " : ""
                  Text("\(prefix)\(artifact.variantLabel) · \(artifact.formattedSize)")
                }
              }
            } label: {
              Text(
                resumableBytes > 0
                  ? "已缓存 \(formatByteSize(resumableBytes))"
                  : "\(selectedArtifact.variantLabel) ▾"
              )
              .font(.system(size: 11, design: .monospaced))
              .foregroundColor(theme.muted)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(anyDownloadRunning || !canModify)
          } else {
            Text(
              resumableBytes > 0
                ? "已缓存 \(formatByteSize(resumableBytes))"
                : selectedArtifact.variantLabel
            )
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(theme.muted)
          }

          Spacer(minLength: 4)

          Button(resumableBytes > 0 ? "继续下载" : "下载") {
            onDownload(selectedArtifact)
          }
          .buttonStyle(LineaInkButtonStyle(compact: true))
          .disabled(anyDownloadRunning || !canModify)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
    .background(
      isActive
        ? theme.subtleSurface
        : (hovered && isClickable ? theme.hoverSurface : theme.controlFill),
      in: shape
    )
    .overlay(
      shape.stroke(
        isActive ? theme.action : (hovered && isClickable ? theme.borderStrong : theme.border),
        lineWidth: isActive ? 1.5 : 1
      )
    )
    .contentShape(shape)
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: 0.12), value: hovered)
    .onTapGesture {
      if isClickable {
        onSelect()
      }
    }
  }

  private var specLine: String {
    switch profile {
    case .senseVoiceSmall: "轻量极速 · 毫秒级响应，低内存占用"
    case .whisperLargeV3Turbo: "多语通用 · GPU 加速与热词提示"
    case .qwen0_6B: "均衡推荐 · 中文研发术语与标点稳定"
    case .qwen1_7B: "旗舰精度 · 复杂长句与中英混说最佳"
    }
  }

  private func downloadCaption(_ dl: ModelDownloadProgress) -> String {
    switch dl.stage {
    case .connecting:
      return "连接镜像中…"
    case .downloading:
      let pct = Int(dl.fractionCompleted * 100)
      let speed = dl.formattedSpeed.isEmpty ? "" : " · \(dl.formattedSpeed)"
      return "\(pct)% · \(dl.formattedReceived)/\(dl.formattedTotal)\(speed)"
    case .verifying:
      return "校验 SHA-256…"
    case .installing:
      return "正在安装…"
    case .completed:
      return "完成"
    }
  }
}

// MARK: - Page 4: Vocabulary & Quick Phrases (Editorial Tabs + Clean Grouped Tables)

struct VocabularyPageView: View {
  private enum VocabularyTab: Hashable {
    case glossary
    case phrases
  }

  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  @State private var selectedTab: VocabularyTab = .glossary
  @State private var vocabSearch: String = ""
  @State private var newCanonical: String = ""
  @State private var newAliases: String = ""
  @State private var editingCanonical: String? = nil
  @State private var vocabError: String? = nil

  @State private var editingPhraseID: String? = nil
  @State private var editingPhraseEnabled: Bool = true
  @State private var phraseTrigger: String = ""
  @State private var phraseExpansion: String = ""
  @State private var phraseError: String? = nil

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)

    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        LineaUnderlineTabBar(
          items: [
            LineaUnderlineTabItem(
              id: VocabularyTab.glossary,
              title: "术语词库",
              badge: "\(viewModel.personalVocabulary.count)"
            ),
            LineaUnderlineTabItem(
              id: VocabularyTab.phrases,
              title: "快捷常用语",
              badge: "\(viewModel.quickPhrases.count)"
            ),
          ],
          selection: $selectedTab
        )

        if selectedTab == .glossary {
          glossarySection(theme: theme)
        } else {
          quickPhrasesSection(theme: theme)
        }
      }
      .frame(maxWidth: 740, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
  }

  @ViewBuilder
  private func glossarySection(theme: LineaTheme) -> some View {
    LineaGroupedSurface {
      LineaSettingsRow(
        "内置研发词库",
        caption: "包含 \(defaultTechLexicon.count) 个常见开发与 AI 术语"
      ) {
        Toggle("内置研发词库", isOn: Binding(
          get: { viewModel.useBuiltInTechLexicon },
          set: { viewModel.onToggleBuiltInLexicon?($0) }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
      }

      HairlineDivider().padding(.leading, 16)

      LineaSettingsRow("项目工作区", caption: workspaceCaption) {
        HStack(spacing: 6) {
          Button(viewModel.workspaceName == nil ? "选择…" : "更换…") {
            viewModel.onChooseWorkspace?()
          }
          .buttonStyle(LineaQuietButtonStyle(compact: true))

          Button("扫描导入…") {
            viewModel.onScanDirectoryVocabulary?()
          }
          .buttonStyle(LineaQuietButtonStyle(compact: true))

          if viewModel.workspaceName != nil {
            Button("清除") {
              viewModel.onClearWorkspace?()
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
        }
        .fixedSize()
      }
    }

    VStack(alignment: .leading, spacing: 12) {
      SectionTitleBar(title: "个人术语", trailing: "优先注入 ASR 热词")

      HStack(spacing: 8) {
        TextField("正确写法，如 Qwen3-ASR", text: $newCanonical)
          .lineaInputField()
          .onSubmit { submitVocabulary() }

        TextField("误识别别名，逗号分隔", text: $newAliases)
          .lineaInputField()
          .onSubmit { submitVocabulary() }

        Button(editingCanonical == nil ? "添加" : "保存") {
          submitVocabulary()
        }
        .buttonStyle(LineaInkButtonStyle())
        .fixedSize()
        .disabled(newCanonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        if editingCanonical != nil {
          Button("取消") {
            editingCanonical = nil
            newCanonical = ""
            newAliases = ""
            vocabError = nil
          }
          .buttonStyle(LineaQuietButtonStyle())
          .fixedSize()
        }
      }

      if let vocabError {
        Text(vocabError)
          .font(.system(size: 12))
          .foregroundColor(theme.danger)
      }

      HStack(alignment: .center) {
        Text("共 \(filteredVocab.count) 条")
          .font(.system(size: 12).monospacedDigit())
          .foregroundColor(theme.muted)

        Spacer()

        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 11.5))
            .foregroundColor(theme.muted)
          TextField("筛选词条…", text: $vocabSearch)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundColor(theme.text)
          if !vocabSearch.isEmpty {
            Button {
              vocabSearch = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundColor(theme.muted)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 9)
        .frame(width: 200, height: 28)
        .background(theme.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(theme.borderStrong, lineWidth: 1)
        )
      }
      .padding(.top, 2)

      LineaGroupedSurface {
        if filteredVocab.isEmpty {
          Text(vocabSearch.isEmpty ? "暂无个人术语" : "无匹配词条")
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
        } else {
          ForEach(Array(filteredVocab.enumerated()), id: \.element.canonical) { index, entry in
            HStack(spacing: 10) {
              Text(entry.canonical)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.text)

              if !entry.aliases.isEmpty {
                Text(entry.aliases.joined(separator: " / "))
                  .font(.system(size: 12))
                  .foregroundColor(theme.muted)
                  .lineLimit(1)
              }

              Spacer(minLength: 12)

              LineaQuietIconButton(
                systemName: "pencil",
                destructive: false,
                helpText: "编辑词条"
              ) {
                editingCanonical = entry.canonical
                newCanonical = entry.canonical
                newAliases = entry.aliases.joined(separator: ", ")
                vocabError = nil
              }

              LineaQuietIconButton(
                systemName: "trash",
                destructive: true,
                helpText: "删除词条"
              ) {
                if editingCanonical == entry.canonical {
                  editingCanonical = nil
                  newCanonical = ""
                  newAliases = ""
                }
                viewModel.onDeleteVocabulary?(entry.canonical)
              }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            if index < filteredVocab.count - 1 {
              HairlineDivider().padding(.leading, 16)
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private func quickPhrasesSection(theme: LineaTheme) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitleBar(title: "新建常用语", trailing: "完整说出触发口令时即时替换")

      TextField("触发口令（如：公司邮箱）", text: $phraseTrigger)
        .lineaInputField()
        .frame(maxWidth: 360, alignment: .leading)

      ZStack(alignment: .topLeading) {
        if phraseExpansion.isEmpty {
          Text("输入完整展开内容…")
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
        }
        TextEditor(text: $phraseExpansion)
          .font(.system(size: 12.5))
          .foregroundColor(theme.text)
          .scrollContentBackground(.hidden)
          .frame(height: 80)
          .padding(6)
      }
      .background(theme.controlFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .stroke(theme.borderStrong, lineWidth: 1)
      )

      HStack {
        if let phraseError {
          Text(phraseError)
            .font(.system(size: 12))
            .foregroundColor(theme.danger)
        }
        Spacer()
        if editingPhraseID != nil {
          Button("取消") {
            editingPhraseID = nil
            editingPhraseEnabled = true
            phraseTrigger = ""
            phraseExpansion = ""
            phraseError = nil
          }
          .buttonStyle(LineaQuietButtonStyle())
        }
        Button(editingPhraseID == nil ? "添加常用语" : "保存修改") {
          let enabled = editingPhraseID == nil ? true : editingPhraseEnabled
          if let error = viewModel.onUpsertQuickPhrase?(editingPhraseID, phraseTrigger, phraseExpansion, enabled) {
            phraseError = error
          } else {
            phraseError = nil
            editingPhraseID = nil
            editingPhraseEnabled = true
            phraseTrigger = ""
            phraseExpansion = ""
          }
        }
        .buttonStyle(LineaInkButtonStyle())
        .disabled(
          phraseTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || phraseExpansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
      }
    }

    VStack(alignment: .leading, spacing: 10) {
      SectionTitleBar(
        title: "已配置常用语",
        trailing: viewModel.quickPhrases.isEmpty ? nil : "共 \(viewModel.quickPhrases.count) 条"
      )

      LineaGroupedSurface {
        if viewModel.quickPhrases.isEmpty {
          Text("暂无常用语")
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
        } else {
          ForEach(Array(viewModel.quickPhrases.enumerated()), id: \.element.id) { index, phrase in
            HStack(alignment: .center, spacing: 10) {
              VStack(alignment: .leading, spacing: 3) {
                Text(phrase.trigger)
                  .font(.system(size: 13, weight: .medium))
                  .foregroundColor(phrase.enabled ? theme.text : theme.muted)
                Text(phrase.expansion)
                  .font(.system(size: 12))
                  .foregroundColor(theme.muted)
                  .lineLimit(2)
              }

              Spacer(minLength: 12)

              Button("复制") {
                viewModel.onCopyText?(phrase.expansion)
              }
              .buttonStyle(LineaQuietButtonStyle(compact: true))

              LineaQuietIconButton(
                systemName: "pencil",
                destructive: false,
                helpText: "编辑常用语"
              ) {
                editingPhraseID = phrase.id
                editingPhraseEnabled = phrase.enabled
                phraseTrigger = phrase.trigger
                phraseExpansion = phrase.expansion
                phraseError = nil
              }

              LineaQuietIconButton(
                systemName: "trash",
                destructive: true,
                helpText: "删除常用语"
              ) {
                if editingPhraseID == phrase.id {
                  editingPhraseID = nil
                  editingPhraseEnabled = true
                  phraseTrigger = ""
                  phraseExpansion = ""
                }
                viewModel.onDeleteQuickPhrase?(phrase.id)
              }

              Toggle("启用", isOn: Binding(
                get: { phrase.enabled },
                set: { viewModel.onToggleQuickPhrase?(phrase, $0) }
              ))
              .toggleStyle(.switch)
              .controlSize(.small)
              .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            if index < viewModel.quickPhrases.count - 1 {
              HairlineDivider().padding(.leading, 16)
            }
          }
        }
      }
    }
  }

  private var workspaceCaption: String {
    if let name = viewModel.workspaceName {
      if let path = viewModel.workspacePath, !path.isEmpty {
        return "\(name)（\(viewModel.workspaceTermCount) 词） · \(path)"
      }
      return "\(name)（\(viewModel.workspaceTermCount) 词）"
    }
    return viewModel.workspacePath ?? "自动提取目录名、依赖包名与 Git 分支"
  }

  private var filteredVocab: [WorkspaceVocabularyEntry] {
    let q = vocabSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return viewModel.personalVocabulary }
    return viewModel.personalVocabulary.filter { entry in
      entry.canonical.localizedCaseInsensitiveContains(q)
        || entry.aliases.contains { $0.localizedCaseInsensitiveContains(q) }
    }
  }

  private func submitVocabulary() {
    let trimmed = newCanonical.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let aliases = newAliases
      .split { $0 == "," || $0 == "，" || $0 == "、" }
      .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if let error = viewModel.onUpsertVocabulary?(trimmed, aliases, editingCanonical) {
      vocabError = error
    } else {
      vocabError = nil
      editingCanonical = nil
      newCanonical = ""
      newAliases = ""
    }
  }
}

// MARK: - Page 5: System Prompts (Calm Editorial Prompt Studio)

struct PromptsPageView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  @State private var selectedKind: SystemPromptKind = .polishZH
  @State private var draftText: String = ""

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)

    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        LineaUnderlineTabBar(
          items: SystemPromptKind.allCases.map { kind in
            LineaUnderlineTabItem(
              id: kind,
              title: shortTabTitle(for: kind),
              showDot: viewModel.llmConfig.customPrompts.isCustomized(for: kind)
            )
          },
          selection: $selectedKind
        )

        if !viewModel.llmConfig.enabled {
          LineaStatusNotice(
            tone: .info,
            message: "文本润色当前未开启，提示词将在开启后生效"
          ) {
            Button("前往开启") {
              viewModel.expandLLMConfig = true
              viewModel.selectedTab = .modelEngine
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
        }

        VStack(alignment: .leading, spacing: 10) {
          Text(selectedKind.description)
            .font(.system(size: 12.5))
            .foregroundColor(theme.muted)

          if selectedKind == .polishZH {
            HStack(spacing: 8) {
              Text("风格模板：")
                .font(.system(size: 12))
                .foregroundColor(theme.muted)

              ForEach(builtInPromptStylePresets) { preset in
                Button(preset.name) {
                  draftText = preset.content
                }
                .buttonStyle(LineaQuietButtonStyle(compact: true))
                .help(preset.summary)
              }

              Spacer(minLength: 0)
            }
          }
        }

        LineaGroupedSurface {
          TextEditor(text: $draftText)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundColor(theme.text)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 330)
            .padding(12)
        }

        HStack(spacing: 10) {
          Text("\(draftText.count) 字符 · 自动保持 JSON {\"result\": \"...\"} 输出格式")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundColor(theme.muted)

          Spacer(minLength: 12)

          Button("恢复默认") {
            draftText = selectedKind.builtInDefault
            viewModel.onSaveCustomPrompt?(selectedKind, nil)
          }
          .buttonStyle(LineaQuietButtonStyle())
          .disabled(
            !viewModel.llmConfig.customPrompts.isCustomized(for: selectedKind)
              && draftText == selectedKind.builtInDefault
          )

          Button("保存提示词") {
            viewModel.onSaveCustomPrompt?(selectedKind, draftText)
          }
          .buttonStyle(LineaInkButtonStyle())
        }
      }
      .frame(maxWidth: 740, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
    .onAppear { loadDraft(for: selectedKind) }
    .onChange(of: selectedKind) { loadDraft(for: $0) }
  }

  private func shortTabTitle(for kind: SystemPromptKind) -> String {
    switch kind {
    case .polishZH: "中文润色"
    case .polishEN: "英文润色"
    case .typoOnly: "仅纠错"
    case .voiceEdit: "语音编辑"
    }
  }

  private func loadDraft(for kind: SystemPromptKind) {
    draftText = viewModel.llmConfig.customPrompts.customPrompt(for: kind) ?? kind.builtInDefault
  }
}

// MARK: - Page 6: Settings (Native macOS Settings Rhythm)

struct SettingsPageView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  @State private var manifestInput: String = ""
  @State private var manifestError: String? = nil
  @State private var showDiagnostics: Bool = false

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)

    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        // Group 1: General & Recognition
        VStack(alignment: .leading, spacing: 10) {
          SectionTitleBar(title: "通用与识别")

          LineaGroupedSurface {
            LineaSettingsRow("识别语言") {
              Picker("", selection: Binding(
                get: { viewModel.recognitionLanguage },
                set: { viewModel.onSelectLanguage?($0) }
              )) {
                ForEach(QwenRecognitionLanguage.allCases, id: \.self) { lang in
                  Text(lang.title).tag(lang)
                }
              }
              .labelsHidden()
              .fixedSize()
            }

            HairlineDivider().padding(.leading, 16)

            LineaSettingsRow("模型常驻内存") {
              Picker("", selection: Binding(
                get: { viewModel.modelIdlePolicy },
                set: { viewModel.onSelectIdlePolicy?($0) }
              )) {
                ForEach(QwenIdlePolicy.allCases, id: \.self) { policy in
                  Text(policy.title).tag(policy)
                }
              }
              .labelsHidden()
              .fixedSize()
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

            LineaSettingsRow("中英文自动加空格", caption: "0 ms 盘古排版，保护代码与路径") {
              Toggle("中英文自动加空格", isOn: Binding(
                get: { viewModel.cjkLatinSpacing },
                set: { viewModel.onToggleCJKLatinSpacing?($0) }
              ))
              .toggleStyle(.switch)
              .labelsHidden()
            }

            HairlineDivider().padding(.leading, 16)

            LineaSettingsRow("轻度去口水词", caption: "过滤孤立的嗯、呃、那个") {
              Toggle("轻度去口水词", isOn: Binding(
                get: { viewModel.removeFillerWords },
                set: { viewModel.onToggleFillerWords?($0) }
              ))
              .toggleStyle(.switch)
              .labelsHidden()
            }

            HairlineDivider().padding(.leading, 16)

            LineaSettingsRow(
              "历史保存期限",
              caption: viewModel.historyRetention == .never
                ? "无痕模式：不保存听写历史与统计"
                : "超期记录将在启动与定期检查时自动清理"
            ) {
              Picker("", selection: Binding(
                get: { viewModel.historyRetention },
                set: { viewModel.onSetHistoryRetention?($0) }
              )) {
                ForEach(orderedRetentions, id: \.self) { policy in
                  Text(policy.title).tag(policy)
                }
              }
              .labelsHidden()
              .fixedSize()
            }

            HairlineDivider().padding(.leading, 16)

            LineaSettingsRow("开机自动启动", caption: "登录后静默常驻菜单栏") {
              Toggle("开机自动启动", isOn: Binding(
                get: { viewModel.launchAtLogin },
                set: { viewModel.onToggleLaunchAtLogin?($0) }
              ))
              .toggleStyle(.switch)
              .labelsHidden()
            }
          }
        }

        // Group 2: Update Feed
        VStack(alignment: .leading, spacing: 10) {
          SectionTitleBar(title: "软件更新源", trailing: viewModel.updateStatusText)

          if let availableVersion = viewModel.availableUpdateVersion {
            LineaStatusNotice(
              tone: .info,
              message: "发现已通过 Ed25519 签名核验的新版本 v\(availableVersion)"
            ) {
              Button("查看并下载") {
                viewModel.onCheckForUpdates?()
              }
              .buttonStyle(LineaQuietButtonStyle(compact: true))
              .disabled(viewModel.isCheckingUpdate)
            }
          }

          LineaGroupedSurface {
            SettingKeyValueRow("清单地址", caption: "仅在手动检查或开启下方静默检查时访问 · 清空保存即关闭更新") {
              VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                  TextField(
                    "留空保存可永久关闭更新检查",
                    text: $manifestInput
                  )
                  .lineaInputField()
                  .onSubmit {
                    manifestError = viewModel.onSaveUpdateManifestURL?(manifestInput)
                  }

                  Button("保存") {
                    manifestError = viewModel.onSaveUpdateManifestURL?(manifestInput)
                  }
                  .buttonStyle(LineaQuietButtonStyle())
                  .fixedSize()
                }

                if let manifestError {
                  Text(manifestError)
                    .font(.system(size: 12))
                    .foregroundColor(theme.danger)
                }
              }
            }

            HairlineDivider().padding(.leading, 16)

            LineaSettingsRow(
              "启动时静默检查更新",
              caption: "默认关闭；开启后仅静默核验 Ed25519 签名清单，不自动下载或弹窗打扰"
            ) {
              Toggle("启动时静默检查更新", isOn: Binding(
                get: { viewModel.checkUpdatesOnLaunch },
                set: { viewModel.onToggleCheckUpdatesOnLaunch?($0) }
              ))
              .toggleStyle(.switch)
              .labelsHidden()
            }
          }
        }

        if !viewModel.accessibilityAuthorized || !viewModel.inputMonitoringAuthorized {
          permissionGuidanceNotice
        }

        // Group 3: Local Diagnostics (Collapsed by default)
        LineaGroupedSurface {
          HStack(spacing: 10) {
            Button {
              withAnimation(.easeOut(duration: 0.16)) {
                showDiagnostics.toggle()
              }
              if showDiagnostics {
                viewModel.onRefreshDiagnostics?()
              }
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                  .font(.system(size: 10.5, weight: .semibold))
                  .foregroundColor(theme.muted)
                  .rotationEffect(.degrees(showDiagnostics ? 90 : 0))
                  .frame(width: 12)

                VStack(alignment: .leading, spacing: 2) {
                  Text("本地诊断")
                    .font(.system(size: 13))
                    .foregroundColor(theme.text)
                  if !showDiagnostics {
                    Text("运行环境、当前模型与系统权限状态")
                      .font(.system(size: 11.5))
                      .foregroundColor(theme.muted)
                  }
                }

                Spacer(minLength: 8)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("刷新") {
              viewModel.onRefreshDiagnostics?()
              if !showDiagnostics {
                withAnimation(.easeOut(duration: 0.16)) {
                  showDiagnostics = true
                }
              }
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))

            Button("复制") {
              viewModel.onCopyText?(viewModel.diagnosticsReport)
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))

            Button("导出诊断包…") {
              viewModel.onExportDiagnostics?()
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)

          if showDiagnostics {
            HairlineDivider().padding(.leading, 16)

            ScrollView {
              Text(viewModel.diagnosticsReport.isEmpty ? "暂无诊断记录" : viewModel.diagnosticsReport)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(theme.muted)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(height: 150)
          }
        }

        aboutAndSupportSection(theme: theme)
      }
      .frame(maxWidth: 740, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .lineaSoftScrollEdge()
    .onAppear {
      manifestInput = viewModel.updateManifestURL
      viewModel.draftUpdateManifestURL = viewModel.updateManifestURL
      viewModel.onRefreshDiagnostics?()
    }
    .onChange(of: manifestInput) { viewModel.draftUpdateManifestURL = $0 }
    .onChange(of: viewModel.updateManifestURL) {
      manifestInput = $0
      viewModel.draftUpdateManifestURL = $0
    }
  }

  private var orderedRetentions: [HistoryRetention] {
    [.never, .days7, .days30, .days90, .keep500]
  }

  private var permissionGuidanceMessage: String {
    if !viewModel.accessibilityAuthorized && !viewModel.inputMonitoringAuthorized {
      return "辅助功能与输入监控尚未生效：若更新/重签后列表中已勾选，请先点「−」移除再点「+」重新添加"
    }
    if !viewModel.accessibilityAuthorized {
      return "辅助功能尚未生效：若更新/重签后列表中已勾选，请先点「−」移除再点「+」重新添加"
    }
    return "「输入监控」未授权，全局快捷键或组合键防误触可能失效（如已勾选仍无效，请先点「−」移除再点「+」重新添加）"
  }

  private var permissionGuidanceNotice: some View {
    LineaStatusNotice(tone: .warning, message: permissionGuidanceMessage) {
      HStack(spacing: 8) {
        if !viewModel.accessibilityAuthorized {
          Button("辅助功能") { viewModel.onFixAccessibility?() }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
        }
        if !viewModel.inputMonitoringAuthorized {
          Button("输入监控") { viewModel.onFixInputMonitoring?() }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
        }
      }
    }
  }

  private func aboutAndSupportSection(theme: LineaTheme) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitleBar(title: "关于与支持")

      LineaGroupedSurface {
        LineaSettingsRow(
          "Linea Lite v\(viewModel.appVersion)",
          caption: "com.linea.lite · 本地离线语音输入 · Ed25519 签名更新校验"
        ) {
          Text("本地优先")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundColor(theme.muted)
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow(
          "隐私与安全承诺",
          caption: "录音与转写仅留存本机，API Key 存于系统钥匙串，不含任何埋点或遥测"
        ) {
          EmptyView()
        }

        HairlineDivider().padding(.leading, 16)

        LineaSettingsRow(
          "反馈与安全文档",
          caption: "提交问题、建议或查阅离线安全与开源许可说明"
        ) {
          HStack(spacing: 8) {
            Button("问题反馈") {
              viewModel.onOpenFeedbackURL?()
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))

            Button("安全与隐私") {
              viewModel.onOpenLicenseURL?()
            }
            .buttonStyle(LineaQuietButtonStyle(compact: true))
          }
        }
      }
    }
  }
}

// MARK: - Quiet Tactile Icon Button (26×26 Hit Target)

private struct LineaQuietIconButton: View {
  @Environment(\.colorScheme) private var colorScheme
  let systemName: String
  var destructive: Bool = false
  var helpText: String? = nil
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundColor(hovered && destructive ? theme.danger : theme.muted)
        .frame(width: 26, height: 26)
        .background(hovered ? theme.hoverSurface : Color.clear, in: shape)
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: 0.12), value: hovered)
    .help(helpText ?? "")
  }
}
