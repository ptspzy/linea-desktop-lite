import AppKit
import Foundation
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
  case voiceInput
  case modelEngine
  case history
  case vocabulary
  case prompts
  case settings

  var id: String { rawValue }

  var title: String {
    switch self {
    case .voiceInput: "语音输入"
    case .modelEngine: "模型引擎"
    case .history: "历史与统计"
    case .vocabulary: "词库与常用语"
    case .prompts: "系统提示词"
    case .settings: "设置"
    }
  }

  var subtitle: String {
    switch self {
    case .voiceInput: "本地听写控制台 · 快捷键、收音与实时状态"
    case .modelEngine: "本地离线 ASR 模型下载切换与可选 LLM 整理"
    case .history: "听写活跃度统计、常用应用分布与全文回溯"
    case .vocabulary: "个人术语优先热词、工作区词库与快捷常用语"
    case .prompts: "自定义润色、纠错与语音改写系统提示词"
    case .settings: "语言、内存常驻、文本排版、团队更新与诊断"
    }
  }

  var iconName: String {
    switch self {
    case .voiceInput: "mic.fill"
    case .modelEngine: "cpu"
    case .history: "clock.arrow.circlepath"
    case .vocabulary: "books.vertical"
    case .prompts: "wand.and.stars"
    case .settings: "gearshape"
    }
  }

  static var primaryTabs: [DashboardTab] {
    [.voiceInput, .modelEngine, .history, .vocabulary, .prompts]
  }
}

@MainActor
final class DashboardViewModel: ObservableObject {
  @Published var selectedTab: DashboardTab = .voiceInput
  @Published var appVersion: String = "0.4.1"
  @Published var teamName: String? = nil
  let hardwareRecommendation: HardwareASRRecommendation = recommendedASRProfile()

  // Live dictation status
  @Published var statusText: String = "就绪"
  @Published var audioRouteNotice: String? = nil
  @Published var isRecording: Bool = false
  @Published var isBusy: Bool = false
  @Published var isImportingModel: Bool = false
  @Published var latestTranscript: String? = nil
  @Published var latestRawTranscript: String? = nil
  @Published var latestAppName: String? = nil
  @Published var latestDuration: TimeInterval = 0
  @Published var latestLLMApplied: Bool = false
  @Published var lastPolishedAvailable: Bool = false
  @Published var hasFailedRecordingToRetry: Bool = false
  @Published var microphoneAuthorized: Bool = false
  @Published var accessibilityAuthorized: Bool = false
  @Published var inputMonitoringAuthorized: Bool = false

  // Shortcut & Audio
  @Published var shortcutChoice: PushToTalkShortcut = .rightOption
  @Published var customShortcut: CustomShortcut? = nil
  @Published var shortcutTitle: String = "右 Option"
  @Published var audioInputSelection: AudioInputSelection = .systemDefault
  @Published var availableInputDevices: [AudioInputDevice] = []
  @Published var audioCaptureMode: AudioCaptureMode = .defaultMode
  @Published var liveTranscriptPreview: Bool = true
  @Published var livePreviewNearCursor: Bool = true

  // ASR Model Engine
  @Published var selectedModelProfile: QwenModelProfile = .qwen0_6B
  @Published var installedModels: [QwenModelProfile: InstalledQwenModel] = [:]
  @Published var selectedArtifacts: [QwenModelProfile: QwenModelArtifact] = {
    var result: [QwenModelProfile: QwenModelArtifact] = [:]
    for profile in QwenModelProfile.allCases {
      if let artifact = profile.defaultDownloadArtifact {
        result[profile] = artifact
      }
    }
    return result
  }()
  @Published var partialDownloadSizes: [String: Int64] = [:]
  @Published var activeDownload: ModelDownloadProgress? = nil
  @Published var downloadError: String? = nil
  @Published var isReloadingASR: Bool = false
  @Published var asrServerWarm: Bool = false
  @Published var downloadSource: ModelDownloadSourceConfig = .default

  // LLM Engine
  @Published var llmConfig: LLMCorrectionConfig = .default
  @Published var llmAPIKey: String = ""
  @Published var expandLLMConfig: Bool = false
  @Published var isTestingLLM: Bool = false
  @Published var llmTestMessage: String? = nil
  @Published var llmTestSucceeded: Bool? = nil

  // History
  @Published var historyEntries: [HistoryEntry] = []
  @Published var historyRetention: HistoryRetention = .keep500
  @Published var todayCount: Int = 0
  @Published var todayCharacters: Int = 0
  @Published var weekCount: Int = 0

  // Vocabulary & Phrases
  @Published var personalVocabulary: [WorkspaceVocabularyEntry] = []
  @Published var useBuiltInTechLexicon: Bool = true
  @Published var workspaceName: String? = nil
  @Published var workspacePath: String? = nil
  @Published var workspaceTermCount: Int = 0
  @Published var quickPhrases: [QuickPhrase] = []

  // Settings & Updates
  @Published var recognitionLanguage: QwenRecognitionLanguage = .chinesePrimary
  @Published var modelIdlePolicy: QwenIdlePolicy = .minutes5
  @Published var punctuationStyle: PunctuationStyle = .smart
  @Published var removeFillerWords: Bool = false
  @Published var cjkLatinSpacing: Bool = true
  @Published var launchAtLogin: Bool = false
  @Published var checkUpdatesOnLaunch: Bool = false
  @Published var availableUpdateVersion: String? = nil
  @Published var updateManifestURL: String = ""
  @Published var draftUpdateManifestURL: String = ""
  @Published var isCheckingUpdate: Bool = false
  @Published var updateStatusText: String? = nil
  @Published var diagnosticsReport: String = ""
  @Published var toastMessage: String? = nil

  // Action closures wired by AppDelegate
  var onToggleCapture: (() -> Void)?
  var onRevertLastPolish: (() -> Void)?
  var onRetryFailedRecording: (() -> Void)?
  var onDiscardFailedRecording: (() -> Void)?
  var onFixMicrophone: (() -> Void)?
  var onFixAccessibility: (() -> Void)?
  var onFixInputMonitoring: (() -> Void)?

  var onSelectShortcutChoice: ((PushToTalkShortcut) -> Void)?
  var onRecordCustomShortcut: (() -> Void)?
  var onSelectAudioInput: ((AudioInputSelection) -> Void)?
  var onSelectCaptureMode: ((AudioCaptureMode) -> Void)?
  var onToggleLivePreview: ((Bool) -> Void)?
  var onToggleLivePreviewNearCursor: ((Bool) -> Void)?

  var onSelectModelProfile: ((QwenModelProfile) -> Void)?
  var onDownloadModel: ((QwenModelArtifact) -> Void)?
  var onCancelModelDownload: (() -> Void)?
  var onRemoveModel: ((QwenModelProfile) -> Void)?
  var onReloadASR: (() -> Void)?
  var onImportLocalModel: ((QwenModelProfile?) -> Void)?
  var onRevealModel: ((QwenModelProfile) -> Void)?
  var onUpdateDownloadSource: ((ModelDownloadSourceConfig) -> String?)?

  var onSaveLLMConfig: ((LLMCorrectionConfig, String) -> Bool)?
  var onTestLLMConnection: ((LLMCorrectionConfig, String) -> Void)?
  var onSaveCustomPrompt: ((SystemPromptKind, String?) -> Void)?

  var onCopyText: ((String) -> Void)?
  var onCorrectHistoryEntry: ((HistoryEntry) -> Void)?
  var onDeleteHistoryEntry: ((HistoryEntry) -> Void)?
  var onSetHistoryRetention: ((HistoryRetention) -> Void)?
  var onClearHistory: (() -> Void)?

  var onUpsertVocabulary: ((String, [String], String?) -> String?)?
  var onDeleteVocabulary: ((String) -> Void)?
  var onToggleBuiltInLexicon: ((Bool) -> Void)?
  var onChooseWorkspace: (() -> Void)?
  var onClearWorkspace: (() -> Void)?
  var onScanDirectoryVocabulary: (() -> Void)?
  var onOpenPersonalVocabularyFile: (() -> Void)?

  var onUpsertQuickPhrase: ((String?, String, String, Bool) -> String?)?
  var onToggleQuickPhrase: ((QuickPhrase, Bool) -> Void)?
  var onDeleteQuickPhrase: ((String) -> Void)?

  var onSelectLanguage: ((QwenRecognitionLanguage) -> Void)?
  var onSelectIdlePolicy: ((QwenIdlePolicy) -> Void)?
  var onSelectPunctuationStyle: ((PunctuationStyle) -> Void)?
  var onToggleFillerWords: ((Bool) -> Void)?
  var onToggleCJKLatinSpacing: ((Bool) -> Void)?
  var onToggleLaunchAtLogin: ((Bool) -> Void)?
  var onToggleCheckUpdatesOnLaunch: ((Bool) -> Void)?
  var onSaveUpdateManifestURL: ((String) -> String?)?
  var onCheckForUpdates: (() -> Void)?
  var onCancelUpdate: (() -> Void)?
  var onRefreshDiagnostics: (() -> Void)?
  var onExportDiagnostics: (() -> Void)?
  var onOpenFeedbackURL: (() -> Void)?
  var onOpenLicenseURL: (() -> Void)?

  var hasActiveInstalledModel: Bool {
    installedModels[selectedModelProfile] != nil
  }

  var isSetupComplete: Bool {
    hasActiveInstalledModel && microphoneAuthorized && accessibilityAuthorized
  }

  var canModifyModel: Bool {
    activeDownload == nil && !isImportingModel && !isRecording && !isBusy && !isReloadingASR
  }

  var isStrictlyLocal: Bool {
    !llmConfig.enabled || llmConfig.isLocalEndpoint
  }

  var totalRetainedCharacters: Int {
    historyEntries.reduce(0) { $0 + $1.text.count }
  }

  var estimatedMinutesSaved: Int {
    // Typical typing ~60 CJK chars/min vs speaking ~180 CJK chars/min -> ~2/3 time saved (~90 chars/min saved).
    let chars = totalRetainedCharacters
    guard chars > 0 else { return 0 }
    return max(1, Int((Double(chars) / 90.0).rounded()))
  }

  var activeStreakDays: Int {
    let days = historyActivity(entries: historyEntries, endingAt: Date(), days: 112, calendar: .current)
    var streak = 0
    for day in days.reversed() {
      if day.count > 0 {
        streak += 1
      } else if streak == 0 {
        // Allow today to be 0 if user had an active streak through yesterday.
        continue
      } else {
        break
      }
    }
    return streak
  }

  var longestStreakDays: Int {
    let days = historyActivity(entries: historyEntries, endingAt: Date(), days: 112, calendar: .current)
    var best = 0
    var current = 0
    for day in days {
      if day.count > 0 {
        current += 1
        if current > best { best = current }
      } else {
        current = 0
      }
    }
    return best
  }

  struct AppUsageSlice: Equatable, Identifiable {
    let name: String
    let count: Int
    let share: Double
    var id: String { name }
  }

  var topAppsUsage: [AppUsageSlice] {
    var counts: [String: Int] = [:]
    var total = 0
    for entry in historyEntries {
      let raw = entry.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let name = raw.isEmpty ? "其他应用" : raw
      counts[name, default: 0] += 1
      total += 1
    }
    guard total > 0 else { return [] }
    return counts
      .sorted { lhs, rhs in
        if lhs.value != rhs.value { return lhs.value > rhs.value }
        return lhs.key < rhs.key
      }
      .prefix(4)
      .map { AppUsageSlice(name: $0.key, count: $0.value, share: Double($0.value) / Double(total)) }
  }

  func showAudioRouteNotice(_ message: String) {
    audioRouteNotice = message
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if self?.audioRouteNotice == message {
        self?.audioRouteNotice = nil
      }
    }
  }

  func showToast(_ message: String) {
    toastMessage = message
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      if self?.toastMessage == message {
        self?.toastMessage = nil
      }
    }
  }

  func artifactForDownload(profile: QwenModelProfile) -> QwenModelArtifact? {
    selectedArtifacts[profile] ?? profile.defaultDownloadArtifact
  }

  func refreshPartialDownloadSizes() {
    var sizes: [String: Int64] = [:]
    for artifact in qwenModelCatalog where !artifact.isLegacy {
      let bytes = ModelDownloader.partialDownloadBytes(for: artifact)
      if bytes > 0 {
        sizes[artifact.sha256] = bytes
      }
    }
    partialDownloadSizes = sizes
  }
}
