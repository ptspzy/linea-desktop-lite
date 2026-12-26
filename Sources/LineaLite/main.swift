import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import CoreAudio
import ServiceManagement
import UniformTypeIdentifiers

#if LINEA_UI_TEST
func testArgument(_ name: String) -> String? {
  guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else { return nil }
  return CommandLine.arguments[index + 1]
}
let uiTestDirectory = URL(fileURLWithPath: testArgument("--ui-test-directory")!)
private let appDefaults = UserDefaults(suiteName: "io.github.linea.ui-tests")!
private let personalVocabularyURL = uiTestDirectory.appendingPathComponent("personal-vocabulary.json")
private let quickPhrasesURL = uiTestDirectory.appendingPathComponent("quick-phrases.json")
#else
private let appDefaults = UserDefaults.standard
private let personalVocabularyURL = defaultPersonalVocabularyURL
private let quickPhrasesURL = defaultQuickPhrasesURL
#endif

private let defaultOfficialUpdateManifestURL = "https://github.com/ptspzy/linea-desktop-lite/releases/latest/download/update-manifest.json"

@MainActor
private func resolvedUpdateManifestURL(defaults: UserDefaults = appDefaults) -> String {
  if let stored = defaults.object(forKey: "updateManifestURL") as? String {
    return stored.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  return defaultOfficialUpdateManifestURL
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let engine = DictationEngine()
  #if LINEA_UI_TEST
  private let history = HistoryStore(url: uiTestDirectory.appendingPathComponent("history.json"))
  private var testWindow: NSWindow?
  private let testStatus = NSTextField(labelWithString: "")
  #else
  private let history = HistoryStore()
  #endif
  private let historyView = HistoryMenuView()
  private lazy var hud = CaptureHUD()
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var hotKey: PushToTalkKey?
  private var accessibilityTimer: Timer?
  private var levelTimer: Timer?
  private var targetAppName: String?
  private var targetAppPID: pid_t?
  private var targetAppBundleID: String?
  private var pasteBlockReason: String?
  private var lastPolishedDelivery: (rawText: String, finalText: String, appName: String?)?
  private var captureID = UUID()
  private var captureRequestedAt: TimeInterval = 0
  private var captureReadyDelay: TimeInterval = 0
  private var recoveryTimer: Timer?
  private var personalVocabulary: [WorkspaceVocabularyEntry] = [] {
    didSet { cachedActiveVocabularyEntries = nil }
  }
  private var personalVocabularyModifiedAt: Date?
  private let recentVocabulary = RecentVocabularyTracker()
  private var captureContextSnapshot = CapturedContextSnapshot.empty
  private var captureHotwords: [String] = []
  private var contextFetchTask: Task<(context: CapturedContextSnapshot, anchorRect: NSRect?), Never>?
  private var useBuiltInTechLexicon: Bool = appDefaults.object(forKey: "useBuiltInTechLexicon") == nil
    ? true : appDefaults.bool(forKey: "useBuiltInTechLexicon") {
    didSet { cachedActiveVocabularyEntries = nil }
  }
  private var llmCorrectionConfig: LLMCorrectionConfig = {
    guard let data = appDefaults.data(forKey: "llmCorrectionConfig"),
          let decoded = try? JSONDecoder().decode(LLMCorrectionConfig.self, from: data) else {
      return .default
    }
    return decoded
  }()
  private var isStarting = false
  private var isFinishing = false
  private var finishDrainWorkItem: DispatchWorkItem?
  private var isDelivering = false
  private var deliveryTask: Task<Void, Never>?
  private var isImportingModel = false
  private var hasPromptedForModel = false
  private var workspaceURL: URL?
  private var workspaceVocabulary: [WorkspaceVocabularyEntry] = [] {
    didSet { cachedActiveVocabularyEntries = nil }
  }
  private var workspaceManifestVocabulary: [WorkspaceVocabularyEntry] = [] {
    didSet { cachedActiveVocabularyEntries = nil }
  }
  private var workspaceScrapedVocabulary: [WorkspaceVocabularyEntry] = [] {
    didSet { cachedActiveVocabularyEntries = nil }
  }
  private var cachedActiveVocabularyEntries: [WorkspaceVocabularyEntry]?
  private var lastWorkspaceRefreshAt: TimeInterval = 0
  private var branchHotwords: [String] = []
  private let dictationPasteboard = DictationPasteboard()
  private var pasteboardRestoreWorkItem: DispatchWorkItem?
  private var shortcut = DictationShortcutState()
  private var isMenuOpen = false
  private var cachedInstalledModels: [QwenModelProfile: InstalledQwenModel] = [:]
  private var cachedInputDevices: [AudioInputDevice] = []
  private var wakeObserver: NSObjectProtocol?
  private var willSleepObserver: NSObjectProtocol?
  private var sessionResignObserver: NSObjectProtocol?
  private var reopenObserver: NSObjectProtocol?
  private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
  private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
  private var signalSources: [DispatchSourceSignal] = []
  private var startingHUDWorkItem: DispatchWorkItem?
  private var capturePreviewAnchorRect: NSRect?
  private var modelWarmupTask: Task<Void, Never>?
  private var activeModelDownloadID: UUID?
  private var activeUpdateID: UUID?
  private var pendingActivatedProfile: QwenModelProfile?

  private var isDictationActive: Bool {
    engine.isBusy || isStarting || isFinishing || isDelivering
  }

  private var canMutateModel: Bool {
    !isImportingModel && modelDownloadTask == nil && !dashboardViewModel.isReloadingASR && !isDictationActive
  }
  private var audioInputSelection = AudioInputSelection(
    storedValue: appDefaults.string(forKey: "audioInputDeviceUID")
  )
  private var audioCaptureMode = AudioCaptureMode(
    rawValue: appDefaults.string(forKey: "audioCaptureMode") ?? ""
  ) ?? .defaultMode
  private var selectedModelProfile: QwenModelProfile = resolvedQwenModelProfile(
    preferred: QwenModelProfile(rawValue: appDefaults.string(forKey: "selectedModelProfile") ?? "")
      ?? recommendedASRProfile().profile
  )
  private var recognitionLanguage = QwenRecognitionLanguage(
    rawValue: appDefaults.string(forKey: "recognitionLanguage") ?? ""
  ) ?? .chinesePrimary
  private var modelIdlePolicy: QwenIdlePolicy = {
    guard appDefaults.object(forKey: "modelIdlePolicy") != nil,
          let value = QwenIdlePolicy(rawValue: appDefaults.integer(forKey: "modelIdlePolicy")) else {
      return .minutes5
    }
    return value
  }()
  private var punctuationStyle = PunctuationStyle(
    rawValue: appDefaults.string(forKey: "punctuationStyle") ?? ""
  ) ?? .smart
  private var removeFillerWords: Bool = appDefaults.object(forKey: "removeFillerWords") == nil
    ? true : appDefaults.bool(forKey: "removeFillerWords")
  private var cjkLatinSpacing: Bool = appDefaults.object(forKey: "cjkLatinSpacing") == nil
    ? true : appDefaults.bool(forKey: "cjkLatinSpacing")
  private var liveTranscriptPreview: Bool = appDefaults.object(forKey: "liveTranscriptPreview") == nil
    ? true : appDefaults.bool(forKey: "liveTranscriptPreview")
  private var livePreviewNearCursor: Bool = appDefaults.object(forKey: "livePreviewNearCursor") == nil
    ? true : appDefaults.bool(forKey: "livePreviewNearCursor")
  private var shortcutChoice = PushToTalkShortcut(
    rawValue: appDefaults.string(forKey: "pushToTalkShortcut") ?? ""
  ) ?? .rightOption
  private var customShortcut: CustomShortcut? = {
    guard let data = appDefaults.data(forKey: "customShortcut"),
          let value = try? JSONDecoder().decode(CustomShortcut.self, from: data), value.isValid else { return nil }
    return value
  }()
  private var shortcutTitle: String { customShortcut?.title ?? shortcutChoice.title }
  private var diagnosticSummaries = appDefaults.stringArray(forKey: "diagnosticsV2") ?? []
  private var status = "就绪"
  private var checkUpdatesOnLaunch: Bool = appDefaults.bool(forKey: "checkUpdatesOnLaunch")
  private var silentUpdateCheckTask: Task<Void, Never>?
  private var downloadTask: Task<Void, Never>?
  private var lastDownloadPercent: Int?
  private var modelDownloadTask: Task<Void, Never>?
  private var teamConfig: TeamDistributionConfig?
  private var quickPhrases: [QuickPhrase] = []
  private var modelDownloadSource: ModelDownloadSourceConfig = {
    guard let data = appDefaults.data(forKey: "modelDownloadSource"),
          let decoded = try? JSONDecoder().decode(ModelDownloadSourceConfig.self, from: data) else {
      return .default
    }
    return decoded
  }()
  private let dashboardViewModel = DashboardViewModel()
  private var mainWindowController: MainWindowController?
  private var isDashboardVisible = false
  private let openDashboardMenuItem = NSMenuItem(
    title: "打开 Linea Lite 主控台…",
    action: #selector(openDashboard(_:)),
    keyEquivalent: ","
  )
  private let openModelsMenuItem = NSMenuItem(
    title: "下载 / 管理本地模型…",
    action: #selector(openModelEngine(_:)),
    keyEquivalent: ""
  )
  private let captureMenuItem = NSMenuItem(title: "开始录音", action: #selector(toggleCapture(_:)), keyEquivalent: "")
  private let revertLastPolishMenuItem = NSMenuItem(title: "复制上次润色前原文", action: #selector(revertLastPolish(_:)), keyEquivalent: "")
  private let retryMenuItem = NSMenuItem(title: "重试上次录音", action: #selector(retryDictation(_:)), keyEquivalent: "")
  private let discardRecordingMenuItem = NSMenuItem(title: "删除暂存录音", action: #selector(discardFailedRecording(_:)), keyEquivalent: "")
  private let retentionMenuItem = NSMenuItem(title: "历史保存期限", action: nil, keyEquivalent: "")
  private let updateMenuItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
  private let cancelUpdateMenuItem = NSMenuItem(title: "取消更新下载", action: #selector(cancelUpdate(_:)), keyEquivalent: "")

  private let statusMenuItem = NSMenuItem()
  private let shortcutMenuItem = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
  private let modelMenuItem = NSMenuItem(title: "语音模型", action: nil, keyEquivalent: "")
  private var modelProfileMenuItems: [QwenModelProfile: NSMenuItem] = [:]
  private let idlePolicyMenuItem = NSMenuItem(title: "模型常驻时长", action: nil, keyEquivalent: "")
  private let importModelMenuItem = NSMenuItem(
    title: "导入 / 更换模型文件…",
    action: #selector(chooseModel(_:)),
    keyEquivalent: ""
  )
  private let removeUnusedModelMenuItem = NSMenuItem(
    title: "移除未使用的模型…",
    action: #selector(removeUnusedModel(_:)),
    keyEquivalent: ""
  )
  private let revealModelMenuItem = NSMenuItem(
    title: "在 Finder 中显示当前模型",
    action: #selector(revealModel(_:)),
    keyEquivalent: ""
  )
  private let languageMenuItem = NSMenuItem(title: "识别语言", action: nil, keyEquivalent: "")
  private let audioInputMenuItem = NSMenuItem(title: "麦克风输入", action: nil, keyEquivalent: "")
  private let captureModeMenuItem = NSMenuItem(title: "收音模式", action: nil, keyEquivalent: "")
  private var captureModeMenuItems: [AudioCaptureMode: NSMenuItem] = [:]
  private let punctuationStyleMenuItem = NSMenuItem(title: "标点风格", action: nil, keyEquivalent: "")
  private var punctuationStyleMenuItems: [PunctuationStyle: NSMenuItem] = [:]
  private let fillerWordsMenuItem = NSMenuItem(
    title: "去口水词（嗯 / 呃 / 那个就是说）",
    action: #selector(toggleFillerWords(_:)),
    keyEquivalent: ""
  )
  private let cjkLatinSpacingMenuItem = NSMenuItem(
    title: "中英文自动加空格（盘古排版）",
    action: #selector(toggleCJKLatinSpacing(_:)),
    keyEquivalent: ""
  )
  private let livePreviewMenuItem = NSMenuItem(
    title: "实时悬浮预览",
    action: #selector(toggleLiveTranscriptPreview(_:)),
    keyEquivalent: ""
  )
  private let livePreviewNearCursorMenuItem = NSMenuItem(
    title: "预览跟随输入框",
    action: #selector(toggleLivePreviewNearCursor(_:)),
    keyEquivalent: ""
  )
  private let editPersonalVocabularyMenuItem = NSMenuItem(
    title: "编辑个人词库…",
    action: #selector(openPersonalVocabulary(_:)),
    keyEquivalent: ""
  )
  private let builtInTechLexiconMenuItem = NSMenuItem(
    title: "内置通用研发词库（\(defaultTechLexicon.count) 词）",
    action: #selector(toggleBuiltInTechLexicon(_:)),
    keyEquivalent: ""
  )
  private let scanVocabularyDirectoryMenuItem = NSMenuItem(
    title: "扫描目录补充词库…",
    action: #selector(scanDirectoryIntoPersonalVocabulary(_:)),
    keyEquivalent: ""
  )
  private let llmCorrectionMenuItem = NSMenuItem(title: "LLM 润色与纠错", action: nil, keyEquivalent: "")
  private let llmCorrectionToggleMenuItem = NSMenuItem(
    title: "启用 LLM 智能整理",
    action: #selector(toggleLLMCorrection(_:)),
    keyEquivalent: ""
  )
  private var llmModeMenuItems: [LLMProcessingMode: NSMenuItem] = [:]
  private let llmSendContextMenuItem = NSMenuItem(
    title: "附带当前窗口与输入框上下文",
    action: #selector(toggleLLMSendContext(_:)),
    keyEquivalent: ""
  )
  private let llmConfigureMenuItem = NSMenuItem(
    title: "配置 LLM 接口与模型…",
    action: #selector(configureLLMCorrection(_:)),
    keyEquivalent: ""
  )
  private let launchAtLoginMenuItem = NSMenuItem(
    title: "开机自动启动",
    action: #selector(toggleLaunchAtLogin(_:)),
    keyEquivalent: ""
  )
  private let microphoneMenuItem = NSMenuItem(
    title: "Microphone",
    action: #selector(fixMicrophonePermission(_:)),
    keyEquivalent: ""
  )
  private let accessibilityMenuItem = NSMenuItem(
    title: "Accessibility",
    action: #selector(fixAccessibilityPermission(_:)),
    keyEquivalent: ""
  )
  private let inputMonitoringMenuItem = NSMenuItem(
    title: "Input Monitoring",
    action: #selector(fixInputMonitoringPermission(_:)),
    keyEquivalent: ""
  )
  private let workspaceStatusMenuItem = NSMenuItem()
  private let chooseWorkspaceMenuItem = NSMenuItem(
    title: "Choose Workspace...",
    action: #selector(chooseWorkspace(_:)),
    keyEquivalent: ""
  )
  private let clearWorkspaceMenuItem = NSMenuItem(
    title: "Clear Workspace",
    action: #selector(clearWorkspace(_:)),
    keyEquivalent: ""
  )
  private let clearHistoryMenuItem = NSMenuItem(
    title: "Clear History...",
    action: #selector(clearHistory(_:)),
    keyEquivalent: ""
  )
  private let diagnosticsMenuItem = NSMenuItem(
    title: "Diagnostics...",
    action: #selector(showDiagnostics(_:)),
    keyEquivalent: ""
  )

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    installMainMenu()
    installTerminationSignalHandlers()
    applyTeamDistributionDefaultsIfNeeded()
    Task.detached(priority: .utility) {
      reapOrphanedQwenServer()
      removeStaleCaptureFiles()
    }
    setQwenIdlePolicy(modelIdlePolicy)
    reloadInstalledModelsCache()
    registerAudioRouteAndWakeObservers()
    reopenObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.linea.lite.reopen"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.showDashboard(tab: self.cachedInstalledModels[self.selectedModelProfile] == nil ? .modelEngine : .voiceInput)
      }
    }
    loadSavedWorkspace()
    reloadPersonalVocabularyIfNeeded(force: true)
    quickPhrases = (try? loadQuickPhrases(from: quickPhrasesURL)) ?? []
    cachedInputDevices = availableAudioInputDevices()
    engine.audioInputSelection = audioInputSelection
    engine.audioCaptureMode = audioCaptureMode
    engine.livePreviewEnabled = liveTranscriptPreview
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      engine.prepareRecorder()
    }
    engine.onAudioCaptureInterrupted = { [weak self] recovered in
      guard let self, self.engine.isRecording else { return }
      if recovered {
        self.status = "音频设备已切换 · 继续录音"
        self.hud.showNotice("音频设备已切换 · 继续录音", color: .systemTeal, duration: 1.8)
        self.dashboardViewModel.showAudioRouteNotice("录音过程中检测到麦克风切换，已自动重建链路并保留已录语音。")
        self.refreshMenu()
      } else {
        self.status = "麦克风已断开 · 正在转写已录内容"
        self.hud.showNotice("麦克风已断开 · 正在转写", color: .systemOrange, duration: 2.2)
        self.dashboardViewModel.showAudioRouteNotice("录音过程中麦克风断开，已自动转写断开前录下的全部内容。")
        self.finishDictation()
      }
    }
    engine.onLiveTranscriptUpdate = { [weak self] confirmed, draft in
      guard let self, self.engine.isRecording, self.liveTranscriptPreview else { return }
      if confirmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
         draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        self.hud.hideLivePreview()
        return
      }
      let entries = self.activeVocabularyEntries
      let style = self.punctuationStyle
      let cjkSpacing = self.cjkLatinSpacing
      let formatPart: (String) -> String = { raw in
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cleaned = cleanedQwenOutput(applyWorkspaceVocabulary(to: trimmed, entries: entries))
        return applyPunctuationStyle(cleaned, style: style, cjkLatinSpacing: cjkSpacing)
      }
      let compacted = compactLiveCaption(confirmed: formatPart(confirmed), draft: formatPart(draft))
      let anchor = self.livePreviewNearCursor ? self.capturePreviewAnchorRect : nil
      self.hud.updateLiveTranscript(confirmed: compacted.confirmed, draft: compacted.draft, anchorRect: anchor)
    }
    configureDashboardActions()
    buildMenu()
    #if LINEA_UI_TEST
    showTestControls()
    #endif

    hotKey = PushToTalkKey(
      shortcut: shortcutChoice,
      customShortcut: customShortcut,
      onPress: { [weak self] in self?.handleShortcutPress() },
      onRelease: { [weak self] in self?.handleShortcutRelease() },
      onCancel: { [weak self] in self?.cancelDictation() },
      onChordCancel: { [weak self] in self?.cancelHoldForChord() ?? false }
    )
    recoveryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.engine.isBusy else { return }
        _ = self.engine.recovery.available()
        if self.history.retention != .keep500 { _ = self.history.applyRetention() }
        self.refreshMenu()
      }
    }
    syncSelectedModelProfile()
    syncDashboard()
    if cachedInstalledModels[selectedModelProfile] != nil {
      preparePermissions()
      #if !LINEA_UI_TEST
      let launchedAtLogin = NSAppleEventManager.shared()
        .currentAppleEvent?
        .paramDescriptor(forKeyword: keyAEPropData)?
        .enumCodeValue == keyAELaunchedAsLogInItem
      if !launchedAtLogin {
        DispatchQueue.main.async { [weak self] in
          self?.showDashboard(tab: .voiceInput)
        }
      }
      #endif
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.promptForModelIfNeeded()
      }
    }
    #if !LINEA_UI_TEST
    scheduleOptionalLaunchUpdateCheck()
    #endif
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      showDashboard(tab: cachedInstalledModels[selectedModelProfile] == nil ? .modelEngine : .voiceInput)
    }
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    for source in signalSources { source.cancel() }
    signalSources.removeAll()
    silentUpdateCheckTask?.cancel()
    silentUpdateCheckTask = nil
    unregisterAudioRouteAndWakeObservers()
    if let reopenObserver {
      DistributedNotificationCenter.default().removeObserver(reopenObserver)
      self.reopenObserver = nil
    }
    hotKey?.unregister()
    cancelStartingHUD()
    finishDrainWorkItem?.cancel()
    finishDrainWorkItem = nil
    isFinishing = false
    pasteboardRestoreWorkItem?.cancel()
    pasteboardRestoreWorkItem = nil
    contextFetchTask?.cancel()
    contextFetchTask = nil
    deliveryTask?.cancel()
    deliveryTask = nil
    downloadTask?.cancel()
    modelDownloadTask?.cancel()
    modelWarmupTask?.cancel()
    modelWarmupTask = nil
    accessibilityTimer?.invalidate()
    accessibilityTimer = nil
    stopLevelUpdates()
    recoveryTimer?.invalidate()
    recoveryTimer = nil
    hud.hide()
    engine.shutdown()
    beginQwenShutdown()
  }

  private func installMainMenu() {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu(title: "Linea Lite")
    appMenu.addItem(withTitle: "关于 Linea Lite", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsFromMainMenu(_:)), keyEquivalent: ",")
    settingsItem.target = self
    appMenu.addItem(settingsItem)
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "隐藏 Linea Lite", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let hideOthers = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(hideOthers)
    appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "退出 Linea Lite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(redoItem)
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "删除", action: #selector(NSText.delete(_:)), keyEquivalent: "")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    let windowMenuItem = NSMenuItem()
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenu.addItem(.separator())
    windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowMenuItem.submenu = windowMenu
    mainMenu.addItem(windowMenuItem)

    NSApp.mainMenu = mainMenu
    NSApp.windowsMenu = windowMenu
  }

  @objc private func openSettingsFromMainMenu(_ sender: Any?) {
    showDashboard(tab: .settings)
  }

  private func scheduleModelProfileWarmup(_ profile: QwenModelProfile) {
    modelWarmupTask?.cancel()
    modelWarmupTask = Task.detached(priority: .utility) {
      stopQwen()
      guard !Task.isCancelled else { return }
      prepareQwen(profile: profile)
    }
  }

  private func applyPendingActivatedProfileIfReady() {
    guard let pending = pendingActivatedProfile,
          !isDictationActive, !isImportingModel, modelDownloadTask == nil, !dashboardViewModel.isReloadingASR else {
      return
    }
    pendingActivatedProfile = nil
    reloadInstalledModelsCache()
    guard cachedInstalledModels[pending] != nil else { return }
    selectedModelProfile = pending
    appDefaults.set(pending.rawValue, forKey: "selectedModelProfile")
    dashboardViewModel.showToast("\(pending.displayName) 已自动切换就绪")
    preparePermissions()
    scheduleModelProfileWarmup(pending)
    refreshMenu()
  }

  private func installTerminationSignalHandlers() {
    for sig in [SIGTERM, SIGINT] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler {
        NSApp.terminate(nil)
      }
      source.resume()
      signalSources.append(source)
    }
  }

  private func registerAudioRouteAndWakeObservers() {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.handleAudioEnvironmentChanged(fromWake: true) }
    }
    willSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willSleepNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.handleSystemWillSleepOrLock() }
    }
    sessionResignObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.sessionDidResignActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.handleSystemWillSleepOrLock() }
    }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.handleAudioEnvironmentChanged() }
    }
    if AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block
    ) == noErr {
      defaultInputListenerBlock = block
    }
    var devicesAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.handleAudioEnvironmentChanged() }
    }
    if AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &devicesAddress, DispatchQueue.main, devicesBlock
    ) == noErr {
      devicesListenerBlock = devicesBlock
    }
  }

  private func unregisterAudioRouteAndWakeObservers() {
    if let wakeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
      self.wakeObserver = nil
    }
    if let willSleepObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(willSleepObserver)
      self.willSleepObserver = nil
    }
    if let sessionResignObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(sessionResignObserver)
      self.sessionResignObserver = nil
    }
    if let block = defaultInputListenerBlock {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block
      )
      defaultInputListenerBlock = nil
    }
    if let block = devicesListenerBlock {
      var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &devicesAddress, DispatchQueue.main, block
      )
      devicesListenerBlock = nil
    }
  }

  private func handleSystemWillSleepOrLock() {
    hotKey?.resetState()
    if engine.isRecording {
      finishDictation()
    } else if isStarting {
      cancelDictation()
    }
    engine.invalidatePreparedRecorder()
  }

  private func handleAudioEnvironmentChanged(fromWake: Bool = false) {
    if fromWake {
      hotKey?.resetState()
      invalidateLocalLLMWarmupCache()
      scheduleLocalLLMWarmupIfEnabled()
    }
    cachedInputDevices = availableAudioInputDevices()
    engine.invalidatePreparedRecorder()
    if !engine.isBusy, !isStarting, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      // Debounce rapid CoreAudio device/default-route bursts (e.g. Bluetooth HFP/A2DP flaps)
      // so we only build one clean AVAudioEngine once the audio route settles.
      engine.scheduleDebouncedReprepare()
    }
    if isMenuOpen {
      refreshMenu(forceFullMenu: true)
    } else if isDashboardVisible {
      syncDashboard()
    }
  }

  #if LINEA_UI_TEST
  private func showTestControls() {
    let window = NSWindow(contentRect: NSRect(x: 180, y: 160, width: 440, height: 140),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Linea UI Test"
    window.isReleasedWhenClosed = false
    testStatus.frame = NSRect(x: 20, y: 84, width: 400, height: 36)
    testStatus.maximumNumberOfLines = 2
    testStatus.stringValue = status
    window.contentView?.addSubview(testStatus)
    let button = NSButton(title: "打开菜单", target: self, action: #selector(showTestMenu(_:)))
    button.frame = NSRect(x: 20, y: 24, width: 110, height: 32)
    window.contentView?.addSubview(button)
    testWindow = window
    window.makeKeyAndOrderFront(nil)
  }

  @objc private func showTestMenu(_ sender: Any?) { statusItem.button?.performClick(sender) }

  #endif

  private func buildMenu() {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let historyMenuItem = NSMenuItem()
    historyView.frame.size = historyView.intrinsicContentSize
    historyMenuItem.view = historyView
    menu.addItem(historyMenuItem)
    if let backupURL = history.recoveredCorruptFileURL {
      let recoveryItem = NSMenuItem(
        title: "Recovered history: \(backupURL.lastPathComponent)",
        action: nil,
        keyEquivalent: ""
      )
      recoveryItem.isEnabled = false
      menu.addItem(recoveryItem)
    }
    historyView.onDelete = { [weak self] entry in self?.deleteHistoryEntry(entry) }
    historyView.onCorrect = { [weak self] entry in self?.correctHistoryEntry(entry) }
    menu.addItem(NSMenuItem.separator())
    statusMenuItem.isEnabled = false
    menu.addItem(statusMenuItem)
    openDashboardMenuItem.target = self
    menu.addItem(openDashboardMenuItem)
    openModelsMenuItem.target = self
    menu.addItem(openModelsMenuItem)
    menu.addItem(NSMenuItem.separator())
    captureMenuItem.target = self
    menu.addItem(captureMenuItem)
    revertLastPolishMenuItem.target = self
    revertLastPolishMenuItem.isHidden = true
    menu.addItem(revertLastPolishMenuItem)
    retryMenuItem.target = self
    menu.addItem(retryMenuItem)
    discardRecordingMenuItem.target = self
    menu.addItem(discardRecordingMenuItem)
    let settingsItem = NSMenuItem(title: "设置", action: nil, keyEquivalent: "")
    let settings = NSMenu()
    settings.autoenablesItems = false
    settingsItem.submenu = settings
    menu.addItem(settingsItem)
    let shortcutMenu = NSMenu()
    shortcutMenu.autoenablesItems = false
    for choice in PushToTalkShortcut.allCases {
      let item = NSMenuItem(
        title: choice.title,
        action: #selector(selectShortcut(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = choice.rawValue
      shortcutMenu.addItem(item)
    }
    shortcutMenu.addItem(.separator())
    let customItem = NSMenuItem(title: "自定义组合键…", action: #selector(recordCustomShortcut(_:)), keyEquivalent: "")
    customItem.target = self
    customItem.tag = 1
    shortcutMenu.addItem(customItem)
    shortcutMenuItem.submenu = shortcutMenu
    settings.addItem(shortcutMenuItem)
    settings.addItem(NSMenuItem.separator())
    let modelSubmenu = NSMenu()
    modelSubmenu.autoenablesItems = false
    modelProfileMenuItems.removeAll()
    for profile in QwenModelProfile.allCases {
      let item = NSMenuItem(
        title: profile.displayName,
        action: #selector(selectModelProfile(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = profile.rawValue
      modelSubmenu.addItem(item)
      modelProfileMenuItems[profile] = item
    }
    modelSubmenu.addItem(.separator())
    let idleSubmenu = NSMenu()
    idleSubmenu.autoenablesItems = false
    for policy in QwenIdlePolicy.allCases {
      let item = NSMenuItem(title: policy.title, action: #selector(selectIdlePolicy(_:)), keyEquivalent: "")
      item.target = self
      item.tag = policy.rawValue
      idleSubmenu.addItem(item)
    }
    idlePolicyMenuItem.submenu = idleSubmenu
    modelSubmenu.addItem(idlePolicyMenuItem)
    importModelMenuItem.target = self
    modelSubmenu.addItem(importModelMenuItem)
    removeUnusedModelMenuItem.target = self
    modelSubmenu.addItem(removeUnusedModelMenuItem)
    revealModelMenuItem.target = self
    modelSubmenu.addItem(revealModelMenuItem)
    modelMenuItem.submenu = modelSubmenu
    settings.addItem(modelMenuItem)
    let languageSubmenu = NSMenu()
    languageSubmenu.autoenablesItems = false
    for language in QwenRecognitionLanguage.allCases {
      let item = NSMenuItem(title: language.title, action: #selector(selectRecognitionLanguage(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = language.rawValue
      languageSubmenu.addItem(item)
    }
    languageMenuItem.submenu = languageSubmenu
    settings.addItem(languageMenuItem)
    let audioInputSubmenu = NSMenu()
    audioInputSubmenu.autoenablesItems = false
    audioInputMenuItem.submenu = audioInputSubmenu
    settings.addItem(audioInputMenuItem)
    let captureModeSubmenu = NSMenu()
    captureModeSubmenu.autoenablesItems = false
    captureModeMenuItems.removeAll()
    for mode in AudioCaptureMode.allCases {
      let item = NSMenuItem(
        title: mode.title,
        action: #selector(selectAudioCaptureMode(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = mode.rawValue
      captureModeSubmenu.addItem(item)
      captureModeMenuItems[mode] = item
    }
    captureModeMenuItem.submenu = captureModeSubmenu
    settings.addItem(captureModeMenuItem)
    let punctuationSubmenu = NSMenu()
    punctuationSubmenu.autoenablesItems = false
    punctuationStyleMenuItems.removeAll()
    for style in PunctuationStyle.allCases {
      let item = NSMenuItem(
        title: style.title,
        action: #selector(selectPunctuationStyle(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = style.rawValue
      punctuationSubmenu.addItem(item)
      punctuationStyleMenuItems[style] = item
    }
    punctuationStyleMenuItem.submenu = punctuationSubmenu
    settings.addItem(punctuationStyleMenuItem)
    fillerWordsMenuItem.target = self
    settings.addItem(fillerWordsMenuItem)
    cjkLatinSpacingMenuItem.target = self
    settings.addItem(cjkLatinSpacingMenuItem)
    livePreviewMenuItem.target = self
    settings.addItem(livePreviewMenuItem)
    livePreviewNearCursorMenuItem.target = self
    settings.addItem(livePreviewNearCursorMenuItem)
    let llmSubmenu = NSMenu()
    llmSubmenu.autoenablesItems = false
    llmCorrectionToggleMenuItem.target = self
    llmSubmenu.addItem(llmCorrectionToggleMenuItem)
    llmSubmenu.addItem(.separator())
    llmModeMenuItems.removeAll()
    for mode in LLMProcessingMode.allCases {
      let item = NSMenuItem(
        title: mode.title,
        action: #selector(selectLLMProcessingMode(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.representedObject = mode.rawValue
      llmSubmenu.addItem(item)
      llmModeMenuItems[mode] = item
    }
    llmSubmenu.addItem(.separator())
    llmSendContextMenuItem.target = self
    llmSubmenu.addItem(llmSendContextMenuItem)
    llmConfigureMenuItem.target = self
    llmSubmenu.addItem(llmConfigureMenuItem)
    llmCorrectionMenuItem.submenu = llmSubmenu
    settings.addItem(llmCorrectionMenuItem)
    launchAtLoginMenuItem.target = self
    settings.addItem(launchAtLoginMenuItem)
    settings.addItem(NSMenuItem.separator())
    microphoneMenuItem.target = self
    settings.addItem(microphoneMenuItem)
    accessibilityMenuItem.target = self
    settings.addItem(accessibilityMenuItem)
    inputMonitoringMenuItem.target = self
    settings.addItem(inputMonitoringMenuItem)
    settings.addItem(NSMenuItem.separator())
    workspaceStatusMenuItem.isEnabled = false
    settings.addItem(workspaceStatusMenuItem)
    chooseWorkspaceMenuItem.target = self
    chooseWorkspaceMenuItem.title = "选择工作区…"
    settings.addItem(chooseWorkspaceMenuItem)
    clearWorkspaceMenuItem.target = self
    clearWorkspaceMenuItem.title = "取消工作区关联"
    settings.addItem(clearWorkspaceMenuItem)
    builtInTechLexiconMenuItem.target = self
    settings.addItem(builtInTechLexiconMenuItem)
    scanVocabularyDirectoryMenuItem.target = self
    settings.addItem(scanVocabularyDirectoryMenuItem)
    editPersonalVocabularyMenuItem.target = self
    settings.addItem(editPersonalVocabularyMenuItem)
    settings.addItem(NSMenuItem.separator())
    let retention = NSMenu()
    retention.autoenablesItems = false
    for (days, title) in [
      (HistoryRetention.never.rawValue, "不保存历史（无痕模式）"),
      (HistoryRetention.keep500.rawValue, "最近 500 条（默认）"),
      (HistoryRetention.days7.rawValue, "7 天"),
      (HistoryRetention.days30.rawValue, "30 天"),
      (HistoryRetention.days90.rawValue, "90 天"),
    ] {
      let item = NSMenuItem(title: title, action: #selector(setHistoryRetention(_:)), keyEquivalent: "")
      item.target = self
      item.tag = days
      retention.addItem(item)
    }
    retentionMenuItem.submenu = retention
    settings.addItem(retentionMenuItem)
    clearHistoryMenuItem.target = self
    clearHistoryMenuItem.title = "清空本地历史…"
    settings.addItem(clearHistoryMenuItem)
    settings.addItem(.separator())
    updateMenuItem.target = self
    settings.addItem(updateMenuItem)
    cancelUpdateMenuItem.target = self
    settings.addItem(cancelUpdateMenuItem)
    let feedItem = NSMenuItem(title: "设置更新地址…", action: #selector(configureUpdateSource(_:)), keyEquivalent: "")
    feedItem.target = self
    settings.addItem(feedItem)
    diagnosticsMenuItem.target = self
    diagnosticsMenuItem.title = "本地诊断…"
    settings.addItem(diagnosticsMenuItem)
    menu.addItem(NSMenuItem(title: "退出 Linea Lite", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
    menu.delegate = self
    statusItem.menu = menu
    refreshMenu(forceFullMenu: true)
  }

  func menuWillOpen(_ menu: NSMenu) {
    isMenuOpen = true
    reloadInstalledModelsCache()
    cachedInputDevices = availableAudioInputDevices()
    reloadPersonalVocabularyIfNeeded()
    refreshMenu(forceFullMenu: true)
  }

  private func reloadPersonalVocabularyIfNeeded(force: Bool = false) {
    let modified = (try? FileManager.default.attributesOfItem(atPath: personalVocabularyURL.path))?[.modificationDate] as? Date
    guard force || modified != personalVocabularyModifiedAt else { return }
    personalVocabularyModifiedAt = modified
    if let loaded = try? loadPersonalVocabulary(from: personalVocabularyURL) {
      personalVocabulary = loaded
    }
  }

  func menuDidClose(_ menu: NSMenu) {
    isMenuOpen = false
  }

  private func reloadInstalledModelsCache() {
    cachedInstalledModels = Dictionary(
      uniqueKeysWithValues: installedQwenModels().map { ($0.profile, $0) }
    )
  }

  private func syncSelectedModelProfile() {
    let resolved: QwenModelProfile
    if cachedInstalledModels[selectedModelProfile] != nil {
      resolved = selectedModelProfile
    } else if let firstInstalled = QwenModelProfile.allCases.first(where: { cachedInstalledModels[$0] != nil }) {
      resolved = firstInstalled
    } else {
      resolved = selectedModelProfile
    }
    if resolved != selectedModelProfile {
      selectedModelProfile = resolved
      appDefaults.set(resolved.rawValue, forKey: "selectedModelProfile")
    }
  }

  private var idleStatus: String {
    guard cachedInstalledModels[selectedModelProfile] != nil else {
      return "请先导入语音模型"
    }
    guard capturePermissionAction(
      for: AVCaptureDevice.authorizationStatus(for: .audio)
    ) == .start else {
      return "请先允许麦克风权限"
    }
    guard AXIsProcessTrusted() else {
      return "请先允许辅助功能权限"
    }
    return "就绪 · \(selectedModelProfile.shortLabel) · \(shortcutTitle)"
  }

  @objc private func selectShortcut(_ sender: NSMenuItem) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering,
          let rawValue = sender.representedObject as? String,
          let choice = PushToTalkShortcut(rawValue: rawValue) else { return }
    shortcut.reset()
    shortcutChoice = choice
    customShortcut = nil
    appDefaults.removeObject(forKey: "customShortcut")
    hotKey?.updateShortcut(choice)
    appDefaults.set(choice.rawValue, forKey: "pushToTalkShortcut")
    status = idleStatus
    refreshMenu()
  }

  private func handleShortcutPress() {
    guard hotKey?.isSuspended != true else { return }
    switch shortcut.press(at: ProcessInfo.processInfo.systemUptime) {
    case .start:
      startDictation()
    case .stop:
      finishDictation()
    case .continueRecording:
      break
    }
  }

  private func handleShortcutRelease() {
    switch shortcut.release(at: ProcessInfo.processInfo.systemUptime) {
    case .continueRecording:
      if engine.isRecording {
        status = "持续录音中 · 再按一次结束"
        hud.showRecording(latched: true)
        refreshMenu()
      }
    case .stop:
      finishDictation()
    case .start, nil:
      break
    }
  }

  private func startDictation() {
    guard !isDictationActive, !isImportingModel, !dashboardViewModel.isReloadingASR else {
      shortcut.reset()
      status = dashboardViewModel.isReloadingASR ? "正在重载语音引擎，请稍候" : "正在处理上一条录音"
      refreshMenu()
      return
    }
    if cachedInstalledModels[selectedModelProfile] == nil {
      reloadInstalledModelsCache()
    }
    syncSelectedModelProfile()
    guard cachedInstalledModels[selectedModelProfile] != nil else {
      shortcut.reset()
      promptForModelIfNeeded(force: true)
      return
    }
    isStarting = true
    reloadPersonalVocabularyIfNeeded()
    let nowUptime = ProcessInfo.processInfo.systemUptime
    let shouldRefreshWorkspace = workspaceURL != nil && nowUptime - lastWorkspaceRefreshAt >= 30
    let id = UUID()
    captureID = id
    captureRequestedAt = nowUptime
    let frontmostApp = NSWorkspace.shared.frontmostApplication
    targetAppName = frontmostApp?.localizedName
    targetAppPID = frontmostApp?.processIdentifier
    targetAppBundleID = frontmostApp?.bundleIdentifier
    captureContextSnapshot = CapturedContextSnapshot(
      appName: targetAppName,
      bundleIdentifier: targetAppBundleID,
      windowTitle: nil,
      surroundingText: nil
    )
    capturePreviewAnchorRect = nil
    contextFetchTask?.cancel()
    contextFetchTask = nil

    let frontmostPID = targetAppPID
    let appName = targetAppName
    let bundleID = targetAppBundleID
    let isTrusted = AXIsProcessTrusted()
    let isSecure = IsSecureEventInputEnabled()
    let wantAnchor = livePreviewNearCursor
    let primaryHeight = NSScreen.screens.first?.frame.height

    switch capturePermissionAction(for: AVCaptureDevice.authorizationStatus(for: .audio)) {
    case .start:
      scheduleStartingHUDIfSlow(for: id)
      status = "正在启动麦克风"
      beginRecording(
        frontmostPID: frontmostPID,
        appName: appName,
        bundleIdentifier: bundleID,
        isTrusted: isTrusted,
        isSecure: isSecure,
        wantAnchor: wantAnchor,
        primaryScreenHeight: primaryHeight
      )
      if shouldRefreshWorkspace, let workspaceURL {
        setWorkspace(workspaceURL, persist: false)
      }
      refreshMenu()
    case .request:
      cancelStartingHUD()
      hud.showStarting()
      status = "等待麦克风授权"
      refreshMenu()
      engine.requestAccess { [weak self] allowed in
        guard let self, self.captureID == id, self.isStarting else { return }
        if allowed {
          self.beginRecording(
            frontmostPID: frontmostPID,
            appName: appName,
            bundleIdentifier: bundleID,
            isTrusted: isTrusted,
            isSecure: isSecure,
            wantAnchor: wantAnchor,
            primaryScreenHeight: primaryHeight
          )
        } else {
          self.finishMicrophoneDenied()
        }
      }
    case .deny:
      finishMicrophoneDenied()
    }
  }

  private var ollamaKeepAliveValue: String {
    switch modelIdlePolicy {
    case .minutes5: "10m"
    case .minutes30: "30m"
    case .alwaysWarm: "120m"
    }
  }

  private func scheduleLocalLLMWarmupIfEnabled() {
    let config = llmCorrectionConfig
    guard config.isReadyToRun, config.isOllamaEndpoint else { return }
    let keepAlive = ollamaKeepAliveValue
    Task.detached(priority: .utility) {
      await warmupLocalLLMEndpoint(config: config, keepAlive: keepAlive)
    }
  }

  private func scheduleStartingHUDIfSlow(for id: UUID) {
    cancelStartingHUD()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self, self.isStarting, self.captureID == id else { return }
      self.hud.showStarting()
    }
    startingHUDWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
  }

  private func cancelStartingHUD() {
    startingHUDWorkItem?.cancel()
    startingHUDWorkItem = nil
  }

  private func beginRecording(
    frontmostPID: pid_t?,
    appName: String?,
    bundleIdentifier: String?,
    isTrusted: Bool,
    isSecure: Bool,
    wantAnchor: Bool,
    primaryScreenHeight: CGFloat?
  ) {
    guard shortcut.wantsRecording else {
      cancelStartingHUD()
      isStarting = false
      targetAppName = nil
      targetAppPID = nil
      targetAppBundleID = nil
      status = idleStatus
      hud.hide()
      refreshMenu()
      return
    }

    // Speculatively warm local Ollama model into RAM concurrently while the user speaks.
    scheduleLocalLLMWarmupIfEnabled()

    let profile = selectedModelProfile
    let language = recognitionLanguage
    let hotwords = recognitionHotwords
    captureHotwords = hotwords
    let id = captureID
    engine.start(profile: profile, language: language, hotwords: hotwords) { [weak self] result in
      guard let self, self.captureID == id else { return }
      self.cancelStartingHUD()
      self.isStarting = false
      switch result {
      case .success:
        guard self.shortcut.wantsRecording else {
          self.contextFetchTask?.cancel()
          self.contextFetchTask = nil
          self.engine.cancelRecording()
          self.targetAppName = nil
          self.targetAppPID = nil
          self.targetAppBundleID = nil
          self.captureContextSnapshot = .empty
          self.capturePreviewAnchorRect = nil
          self.status = self.idleStatus
          self.hud.hide()
          self.refreshMenu()
          return
        }
        self.captureReadyDelay = max(0, ProcessInfo.processInfo.systemUptime - self.captureRequestedAt - self.engine.recordingDuration)
        self.hud.showRecording(latched: self.shortcut.isLatched)
        self.status = self.shortcut.isLatched ? "持续录音中 · 再按一次结束" : "录音中"
        self.startLevelUpdates()
      case .failure(let error):
        self.contextFetchTask?.cancel()
        self.contextFetchTask = nil
        guard self.shortcut.wantsRecording else {
          self.targetAppName = nil
          self.targetAppPID = nil
          self.targetAppBundleID = nil
          self.captureContextSnapshot = .empty
          self.capturePreviewAnchorRect = nil
          self.status = self.idleStatus
          self.hud.hide()
          self.refreshMenu()
          return
        }
        self.shortcut.reset()
        self.targetAppName = nil
        self.targetAppPID = nil
        self.targetAppBundleID = nil
        self.captureContextSnapshot = .empty
        self.capturePreviewAnchorRect = nil
        self.status = error.localizedDescription
        self.hud.showError()
      }
      self.refreshMenu()
    }

    // Fetch active window/caret/selected-text/document context and preview anchor in one batched AX pass
    // concurrently with AVAudioEngine startup so Accessibility IPC never delays microphone capture start.
    if isTrusted, let pid = frontmostPID {
      let allowSelectedText = llmCorrectionConfig.isReadyToRun && llmCorrectionConfig.sendWindowContext
      let allowSurroundingText = !llmCorrectionConfig.enabled || llmCorrectionConfig.sendWindowContext
      contextFetchTask = Task.detached(priority: .userInitiated) { [weak self] in
        let fetched = fetchFocusedContextAndAnchor(
          processID: pid,
          appName: appName,
          bundleIdentifier: bundleIdentifier,
          isSecure: isSecure,
          wantAnchor: wantAnchor,
          primaryScreenHeight: primaryScreenHeight,
          includeSelectedText: allowSelectedText,
          includeSurroundingText: allowSurroundingText
        )
        guard !Task.isCancelled else { return fetched }
        await MainActor.run { [weak self] in
          guard let self, self.captureID == id, self.isStarting || self.engine.isRecording else { return }
          self.captureContextSnapshot = fetched.context
          self.capturePreviewAnchorRect = fetched.anchorRect
          let updatedHotwords = self.recognitionHotwords
          if self.engine.updateLiveHotwords(updatedHotwords) {
            self.captureHotwords = updatedHotwords
          }
        }
        return fetched
      }
    }
  }

  private func finishMicrophoneDenied() {
    cancelStartingHUD()
    contextFetchTask?.cancel()
    contextFetchTask = nil
    isStarting = false
    shortcut.reset()
    targetAppName = nil
    targetAppPID = nil
    targetAppBundleID = nil
    captureContextSnapshot = .empty
    capturePreviewAnchorRect = nil
    status = "麦克风未授权"
    hud.showError()
    refreshMenu()
  }

  private var activeVocabularyEntries: [WorkspaceVocabularyEntry] {
    if let cached = cachedActiveVocabularyEntries {
      return cached
    }
    // CompiledVocabularyIndex visits entries in reverse order so later entries win ties.
    // Order: scraped deps (lowest) < developer defaults < built-in tech lexicon < .linea-vocabulary.json < personal[0] (highest).
    let combined = workspaceScrapedVocabulary
      + defaultDeveloperVocabulary
      + (useBuiltInTechLexicon ? defaultTechLexicon : [])
      + workspaceManifestVocabulary
      + Array(personalVocabulary.reversed())
    cachedActiveVocabularyEntries = combined
    return combined
  }

  private var recognitionHotwords: [String] {
    let isDevApp = isCodeEditorApp(
      appName: captureContextSnapshot.appName,
      bundleIdentifier: captureContextSnapshot.bundleIdentifier
    ) || !paragraphFormattingAllowed(
      appName: captureContextSnapshot.appName,
      bundleIdentifier: captureContextSnapshot.bundleIdentifier
    )
    return selectDynamicRecognitionHotwords(
      context: captureContextSnapshot,
      recentTerms: recentVocabulary.activeTerms(),
      branchHotwords: isDevApp ? branchHotwords : [],
      personalEntries: personalVocabulary,
      workspaceEntries: isDevApp ? workspaceManifestVocabulary : [],
      techLexiconEntries: useBuiltInTechLexicon ? defaultTechLexicon : [],
      maxCount: isDevApp ? 14 : 8,
      unconditionalPersonalLimit: isDevApp ? 6 : 4,
      includeWorkspaceInTier4: isDevApp
    )
  }

  private func activeInputUsesBluetooth() -> Bool {
    switch audioInputSelection {
    case .builtInPreferred:
      return false
    case .deviceUID(let uid):
      return cachedInputDevices.first(where: { $0.uid == uid })?.isBluetooth ?? false
    case .systemDefault:
      return cachedInputDevices.first(where: { $0.isDefault })?.isBluetooth ?? false
    }
  }

  private func finishDictation() {
    guard !isFinishing else { return }
    cancelStartingHUD()
    shortcut.reset()
    guard engine.isRecording else {
      contextFetchTask?.cancel()
      contextFetchTask = nil
      if isStarting || engine.isBusy {
        isStarting = false
        captureID = UUID()
        engine.cancelRecording()
      }
      targetAppName = nil
      targetAppPID = nil
      targetAppBundleID = nil
      captureContextSnapshot = .empty
      capturePreviewAnchorRect = nil
      hud.hide()
      status = idleStatus
      refreshMenu()
      return
    }
    isFinishing = true
    engine.beginFinalDrain()
    stopLevelUpdates()
    hud.showProcessing()
    status = "正在本地识别"

    let id = captureID
    let hotwords = captureHotwords.isEmpty ? recognitionHotwords : captureHotwords
    let appName = targetAppName
    let bundleID = targetAppBundleID
    // Adaptive tail drain: 20 ms (1 CoreAudio tap frame) on built-in/wired mics vs 60 ms on Bluetooth HFP.
    let tailDrainDelay: TimeInterval = activeInputUsesBluetooth() ? 0.06 : 0.02
    finishDrainWorkItem?.cancel()
    let drainWorkItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.finishDrainWorkItem = nil
      self.isFinishing = false
      guard self.captureID == id, self.engine.isRecording else { return }
      let freshHotwords = self.captureHotwords.isEmpty ? hotwords : self.captureHotwords
      self.engine.stopAndTranscribe(
        profile: self.selectedModelProfile,
        language: self.recognitionLanguage,
        hotwords: freshHotwords,
        appName: appName,
        bundleIdentifier: bundleID
      ) { [weak self] result in
        self?.completeDictation(result, allowInsertion: true, id: id)
      }
    }
    finishDrainWorkItem = drainWorkItem
    DispatchQueue.main.asyncAfter(deadline: .now() + tailDrainDelay, execute: drainWorkItem)
    refreshMenu()
  }

  private func completeDictation(_ result: Result<DictationResult, Error>, allowInsertion: Bool, id: UUID) {
    guard captureID == id else {
      if !engine.isBusy && !isStarting && !isFinishing && !isDelivering && status == "已取消，等待本地识别结束" {
        status = "已取消"
      }
      refreshMenu()
      return
    }

    if case .failure(let error) = result {
      contextFetchTask?.cancel()
      contextFetchTask = nil
      targetAppName = nil
      targetAppPID = nil
      targetAppBundleID = nil
      captureContextSnapshot = .empty
      capturePreviewAnchorRect = nil
      if let error = error as? DictationError, case .cancelled = error {
        status = "已取消"
        hud.hide()
      } else {
        status = engine.recovery.available() == nil
          ? "识别失败，请重试" : "识别失败 · 录音暂存 10 分钟，可重试"
        appendDiagnostic("Recognition failed (details omitted for privacy).")
        hud.showError()
      }
      refreshMenu()
      applyPendingActivatedProfileIfReady()
      return
    }

    guard case .success(let dictationResult) = result else { return }

    deliveryTask?.cancel()
    isDelivering = true
    let appName = targetAppName
    let targetPID = targetAppPID
    let bundleID = targetAppBundleID
    let pendingContextTask = contextFetchTask
    let initialContext = captureContextSnapshot
    targetAppName = nil
    targetAppPID = nil
    targetAppBundleID = nil
    captureContextSnapshot = .empty
    capturePreviewAnchorRect = nil
    contextFetchTask = nil

    deliveryTask = Task { @MainActor in
      defer {
        if self.captureID == id {
          self.isDelivering = false
          self.deliveryTask = nil
        }
        self.refreshMenu()
        self.applyPendingActivatedProfileIfReady()
      }
      // Wait briefly if the AX context pass is still wrapping up so LLM/Voice-to-Edit see full context.
      let fetchedContext = await pendingContextTask?.value.context
      guard self.captureID == id, !Task.isCancelled else { return }
      let contextSnapshot: CapturedContextSnapshot
      if let fetchedContext,
         fetchedContext.windowTitle != nil || fetchedContext.surroundingText != nil
           || fetchedContext.selectedText != nil || fetchedContext.documentPath != nil {
        contextSnapshot = fetchedContext
      } else {
        contextSnapshot = initialContext
      }
      let postProcessingStartedAt = ProcessInfo.processInfo.systemUptime
      let entries = self.activeVocabularyEntries
      let allowParagraphs = paragraphFormattingAllowed(appName: appName, bundleIdentifier: bundleID)
      let removeFillers = self.removeFillerWords
      let cjkSpacing = self.cjkLatinSpacing
      let activePunctuationStyle = self.punctuationStyle
      let rawTranscript = dictationResult.transcript

      // Run vocabulary matching & Layer-1 text cleanup off MainActor so the UI stays 60fps responsive.
      let rawFormatted = await Task.detached(priority: .userInitiated) {
        formattedTranscript(
          applyWorkspaceVocabulary(to: rawTranscript, entries: entries),
          paragraphBreaks: allowParagraphs,
          removeFillerWords: removeFillers,
          cjkLatinSpacing: cjkSpacing,
          punctuationStyle: activePunctuationStyle
        )
      }.value
      guard self.captureID == id, !Task.isCancelled else { return }

      guard !rawFormatted.isEmpty else {
        self.status = "未检测到语音"
        self.hud.showError()
        self.saveDiagnostics(
          audioDuration: dictationResult.audioDuration,
          recognitionDuration: dictationResult.recognitionDuration,
          postProcessingDuration: ProcessInfo.processInfo.systemUptime - postProcessingStartedAt,
          outcome: "No speech"
        )
        return
      }

      var text = rawFormatted
      var revertRawText = rawFormatted
      var llmApplied = false
      var llmDiagnosticNote = ""
      var quickPhraseExpanded = false
      if let expanded = applyQuickPhrase(to: rawFormatted, phrases: self.quickPhrases) {
        text = expanded
        quickPhraseExpanded = true
      }
      if !quickPhraseExpanded && self.llmCorrectionConfig.isReadyToRun {
        let apiKey = self.llmCorrectionConfig.isLocalEndpoint ? "" : LLMKeychainStore.loadAPIKey()
        let keepAlive = self.ollamaKeepAliveValue
        if self.llmCorrectionConfig.sendWindowContext,
           let selected = contextSnapshot.selectedText,
           isVoiceEditIntent(instruction: rawFormatted, selectedText: selected) {
          self.status = "正在语音改写选中内容"
          self.hud.showProcessing("语音改写中")
          let editOutcome = await editSelectedTextWithLLM(
            selectedText: selected,
            instruction: rawFormatted,
            context: contextSnapshot,
            config: self.llmCorrectionConfig,
            apiKey: apiKey,
            keepAlive: keepAlive
          )
          guard self.captureID == id, !Task.isCancelled else { return }
          llmDiagnosticNote = String(format: "; %@ %.2fs", editOutcome.note, editOutcome.elapsedSeconds)
          guard editOutcome.applied else {
            // Never paste a spoken editing instruction on top of the user's highlighted selection!
            self.status = "语音改写未生效 · 选中内容未改动"
            self.saveDiagnostics(
              audioDuration: dictationResult.audioDuration,
              recognitionDuration: dictationResult.recognitionDuration,
              postProcessingDuration: ProcessInfo.processInfo.systemUptime - postProcessingStartedAt,
              outcome: "VoiceEdit skipped; " + dictationResult.runtimeSummary + llmDiagnosticNote
            )
            self.hud.showNotice("语音改写失败 · 选中内容未改动", color: .systemYellow, duration: 2.8)
            return
          }
          text = cjkSpacing ? formattedCJKSpacing(editOutcome.text) : editOutcome.text
          revertRawText = selected
          llmApplied = true
        } else {
          let llmStatusLabel = self.llmCorrectionConfig.mode == .typoOnly ? "上下文纠错中" : "口语润色排版中"
          self.status = "正在\(llmStatusLabel)"
          self.hud.showProcessing(llmStatusLabel)
          // Respect the privacy toggle strictly: never leak window/document/input identifiers via Glossary when disabled.
          let glossaryContext = self.llmCorrectionConfig.sendWindowContext
            ? contextSnapshot
            : CapturedContextSnapshot(appName: appName, bundleIdentifier: bundleID, windowTitle: nil, surroundingText: nil)
          let glossarySelection = selectLLMGlossaryDetailed(
            transcript: rawFormatted,
            context: glossaryContext,
            recentTerms: self.recentVocabulary.activeTerms(),
            branchHotwords: self.branchHotwords,
            personalEntries: self.personalVocabulary,
            workspaceEntries: self.workspaceManifestVocabulary,
            techLexiconEntries: self.useBuiltInTechLexicon ? defaultTechLexicon : [],
            maxCount: 14
          )
          let outcome = await correctTranscriptWithLLM(
            transcript: rawFormatted,
            context: contextSnapshot,
            glossary: glossarySelection.terms,
            config: self.llmCorrectionConfig,
            apiKey: apiKey,
            hasTranscriptGlossaryMatch: glossarySelection.hasTranscriptMatch,
            keepAlive: keepAlive,
            punctuationStyle: activePunctuationStyle
          )
          guard self.captureID == id, !Task.isCancelled else { return }
          llmApplied = outcome.applied
          var polished = applyPunctuationStyle(
            outcome.text,
            style: activePunctuationStyle,
            cjkLatinSpacing: cjkSpacing
          )
          if llmApplied && activePunctuationStyle == .smart && isChatApp(appName: appName, bundleIdentifier: bundleID) {
            polished = normalizedChatSingleSentencePunctuation(polished)
          }
          text = polished
          llmDiagnosticNote = String(
            format: "; %@ (glossary=%d) %.2fs",
            outcome.note, glossarySelection.terms.count, outcome.elapsedSeconds
          )
        }
      }

      // Track recent terms from pre-LLM local transcript so any LLM quirk cannot self-reinforce for 15 minutes.
      self.recentVocabulary.recordMatches(in: rawFormatted, entries: entries)
      if llmApplied && text != revertRawText {
        self.lastPolishedDelivery = (rawText: revertRawText, finalText: text, appName: appName)
      } else {
        self.lastPolishedDelivery = nil
      }

      let targetIsOwnNonEditableWindow = targetPID == getpid() && !(NSApp.keyWindow?.firstResponder is NSTextView)
      let delivery = await self.insertAtCursor(
        text,
        allowInsertion: allowInsertion && !targetIsOwnNonEditableWindow,
        targetPID: targetPID,
        bundleIdentifier: bundleID,
        id: id
      )
      guard self.captureID == id, !Task.isCancelled else { return }
      let inserted = delivery.inserted
      let saved = self.history.append(HistoryEntry(
        text: text,
        duration: dictationResult.audioDuration,
        appName: appName,
        rawText: llmApplied && text != revertRawText ? revertRawText : nil,
        llmApplied: llmApplied ? true : nil
      ))
      if inserted == nil {
        self.status = self.history.retention == .never
          ? "复制失败（无痕模式未保存历史）"
          : (saved ? "复制失败，请从历史重新复制" : "复制和历史保存均失败，请重试")
      } else if !saved {
        self.status = inserted == true ? "已发送粘贴，但历史保存失败" : "已复制，但历史保存失败"
      } else {
        self.status = inserted == true
          ? (delivery.method == "AX" ? "已写入（AX）· \(text.count) 字" : "已发送粘贴 · \(text.count) 字")
          : (self.pasteBlockReason == "target-app-changed" ? "已切换窗口 · 内容已复制" : "未自动写入 · 内容已复制")
      }
      let modifierWaitNote = delivery.modifierWait >= 0.05
        ? String(format: "; modifier wait %.2fs", delivery.modifierWait) : ""
      let dispatchDuration = max(
        0,
        (ProcessInfo.processInfo.systemUptime - postProcessingStartedAt) - delivery.modifierWait
      )
      self.saveDiagnostics(
        audioDuration: dictationResult.audioDuration,
        recognitionDuration: dictationResult.recognitionDuration,
        postProcessingDuration: dispatchDuration,
        outcome: (inserted == nil ? "Delivery failed" : inserted == true ? "Inserted [\(delivery.method)]"
          : "Copied only [\(self.pasteBlockReason ?? "unknown")]") + "; " + dictationResult.runtimeSummary + llmDiagnosticNote + modifierWaitNote
      )
      if inserted == nil { self.hud.showError() }
      else if inserted == true { self.hud.showComplete() }
      else if targetIsOwnNonEditableWindow {
        self.hud.showCopied()
        self.dashboardViewModel.showToast("识别完成，结果已复制")
      }
      else if self.pasteBlockReason == "target-app-changed" {
        self.hud.showNotice("已切换窗口 · 已复制", color: .systemYellow, duration: 2.8)
      } else { self.hud.showCopied() }
    }
  }

  private static func liveModifierFlags() -> NSEvent.ModifierFlags {
    let cg = CGEventSource.flagsState(.combinedSessionState)
    var flags: NSEvent.ModifierFlags = []
    if cg.contains(.maskCommand) { flags.insert(.command) }
    if cg.contains(.maskControl) { flags.insert(.control) }
    if cg.contains(.maskAlternate) { flags.insert(.option) }
    if cg.contains(.maskShift) { flags.insert(.shift) }
    return flags
  }

  private func insertAtCursor(
    _ text: String,
    allowInsertion: Bool,
    targetPID: pid_t?,
    bundleIdentifier: String?,
    id: UUID
  ) async -> (inserted: Bool?, modifierWait: TimeInterval, method: String) {
    pasteBlockReason = nil
    let waitStarted = ProcessInfo.processInfo.systemUptime
    if allowInsertion {
      var waitIterations = 0
      while waitIterations < 200,
            !Task.isCancelled,
            id == captureID,
            !Self.liveModifierFlags().isEmpty {
        try? await Task.sleep(for: .milliseconds(5))
        waitIterations += 1
      }
    }
    let modifierWait = allowInsertion ? (ProcessInfo.processInfo.systemUptime - waitStarted) : 0
    guard !Task.isCancelled, id == captureID else { return (false, modifierWait, "cancelled") }

    let trusted = AXIsProcessTrusted()
    let modifiers = Self.liveModifierFlags()
    let secureInput = IsSecureEventInputEnabled()
    let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let preBlock = automaticPasteBlockReason(
      allowInsertion: allowInsertion,
      accessibilityTrusted: trusted,
      modifiers: modifiers,
      secureInput: secureInput,
      focusedSubrole: nil,
      targetPID: targetPID,
      frontmostPID: frontmostPID
    )
    let focusedSubrole = preBlock == nil ? focusedFieldSubrole() : nil
    pasteBlockReason = preBlock ?? automaticPasteBlockReason(
      allowInsertion: allowInsertion,
      accessibilityTrusted: trusted,
      modifiers: modifiers,
      secureInput: secureInput,
      focusedSubrole: focusedSubrole,
      targetPID: targetPID,
      frontmostPID: frontmostPID
    )

    let pasteboard = NSPasteboard.general
    guard pasteBlockReason == nil else {
      // Explicit copy-only fallback should stay visible in clipboard history (transient: false).
      guard setPasteboardText(text, on: pasteboard, transient: false) != nil else { return (nil, modifierWait, "copy-failed") }
      dictationPasteboard.keepCopiedText()
      return (false, modifierWait, "copy-only")
    }

    // Prefer direct Accessibility insertion on verified native Apple apps (zero clipboard mutation).
    if tryInsertTextViaAccessibility(text, expectedPID: targetPID, bundleIdentifier: bundleIdentifier) {
      return (true, modifierWait, "AX")
    }

    guard let dictationChangeCount = dictationPasteboard.write(text, to: pasteboard, transient: true) else {
      return (nil, modifierWait, "pasteboard-failed")
    }

    let source = CGEventSource(stateID: .hidSystemState)
    let keyCode = resolvePasteKeyCode()
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
      pasteBlockReason = "event-creation-failed"
      dictationPasteboard.keepCopiedText()
      return (false, modifierWait, "event-failed")
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    try? await Task.sleep(for: .milliseconds(10))
    up.post(tap: .cghidEventTap)
    pasteboardRestoreWorkItem?.cancel()
    let restoreWorkItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pasteboardRestoreWorkItem = nil
      self.dictationPasteboard.restore(pasteboard, after: dictationChangeCount)
    }
    pasteboardRestoreWorkItem = restoreWorkItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: restoreWorkItem)
    return (true, modifierWait, "Cmd+V")
  }

  @objc private func revertLastPolish(_ sender: Any?) {
    guard let last = lastPolishedDelivery else { return }
    pasteboardRestoreWorkItem?.cancel()
    pasteboardRestoreWorkItem = nil
    let pasteboard = NSPasteboard.general
    if setPasteboardText(last.rawText, on: pasteboard, transient: false) != nil {
      dictationPasteboard.keepCopiedText()
      status = "已复制上次润色前原文（⌘V 粘贴替换）"
      hud.showNotice("已复制原文 · ⌘V 替换", color: .systemYellow, duration: 2.6)
      dashboardViewModel.showToast("已复制润色前原文（⌘V 粘贴替换）")
    }
    refreshMenu()
  }

  @objc private func toggleCapture(_ sender: Any?) {
    guard !isFinishing else { return }
    if engine.isRecording || isStarting {
      finishDictation()
    } else if !engine.isBusy && !isDelivering {
      _ = shortcut.press(at: ProcessInfo.processInfo.systemUptime)
      _ = shortcut.release(at: ProcessInfo.processInfo.systemUptime)
      startDictation()
    }
  }

  private func cancelHoldForChord() -> Bool {
    guard !isFinishing && !isDelivering else { return false }
    let canCancelStarting = isStarting
    let canCancelBriefHold = engine.isRecording && !shortcut.isLatched && engine.recordingDuration < 1.0
    guard canCancelStarting || canCancelBriefHold else { return false }
    cancelStartingHUD()
    contextFetchTask?.cancel()
    contextFetchTask = nil
    captureID = UUID()
    isStarting = false
    shortcut.reset()
    engine.cancelRecording()
    targetAppName = nil
    targetAppPID = nil
    targetAppBundleID = nil
    captureContextSnapshot = .empty
    capturePreviewAnchorRect = nil
    stopLevelUpdates()
    hud.hide()
    status = idleStatus
    refreshMenu()
    applyPendingActivatedProfileIfReady()
    return true
  }

  private func cancelDictation() {
    guard isStarting || isFinishing || engine.isBusy || isDelivering else { return }
    cancelStartingHUD()
    finishDrainWorkItem?.cancel()
    finishDrainWorkItem = nil
    isFinishing = false
    contextFetchTask?.cancel()
    contextFetchTask = nil
    captureID = UUID()
    deliveryTask?.cancel()
    deliveryTask = nil
    isStarting = false
    isDelivering = false
    shortcut.reset()
    engine.cancelRecording()
    targetAppName = nil
    targetAppPID = nil
    targetAppBundleID = nil
    captureContextSnapshot = .empty
    capturePreviewAnchorRect = nil
    stopLevelUpdates()
    hud.hide()
    status = engine.isBusy ? "已取消，等待本地识别结束" : "已取消"
    refreshMenu()
    applyPendingActivatedProfileIfReady()
  }

  @objc private func retryDictation(_ sender: Any?) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering, engine.recovery.available() != nil else { return }
    let id = UUID()
    captureID = id
    let recovered = engine.recovery.available()
    targetAppName = recovered?.appName
    targetAppPID = nil
    targetAppBundleID = recovered?.bundleIdentifier
    captureContextSnapshot = CapturedContextSnapshot(
      appName: recovered?.appName,
      bundleIdentifier: recovered?.bundleIdentifier,
      windowTitle: nil,
      surroundingText: nil
    )
    capturePreviewAnchorRect = nil
    captureReadyDelay = 0
    status = "正在重试上次录音"
    hud.showProcessing()
    let hotwords = recognitionHotwords
    captureHotwords = hotwords
    engine.retry(
      profile: selectedModelProfile,
      language: recognitionLanguage,
      hotwords: hotwords
    ) { [weak self] result in self?.completeDictation(result, allowInsertion: false, id: id) }
    refreshMenu()
  }

  @objc private func discardFailedRecording(_ sender: Any?) {
    guard !engine.isBusy else { return }
    engine.recovery.discard()
    status = "已删除暂存录音"
    refreshMenu()
  }

  @objc private func recordCustomShortcut(_ sender: Any?) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering else { return }
    let alert = NSAlert()
    alert.messageText = "自定义快捷键"
    alert.informativeText = "按下包含 Control、Option 或 Command 的组合键。常用编辑快捷键不可用。"
    let label = NSTextField(labelWithString: "等待按键")
    label.frame = NSRect(x: 0, y: 0, width: 320, height: 32)
    label.alignment = .center
    label.font = .systemFont(ofSize: 16, weight: .medium)
    alert.accessoryView = label
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    alert.buttons[0].isEnabled = false
    var candidate: CustomShortcut?
    hotKey?.isSuspended = true
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode != 53 else { return event }
      let names: [UInt16: String] = [36: "Return", 48: "Tab", 49: "Space", 51: "Delete",
                                   123: "Left", 124: "Right", 125: "Down", 126: "Up"]
      let value = CustomShortcut(
        keyCode: event.keyCode,
        modifiers: event.modifierFlags.intersection([.control, .option, .command, .shift]).rawValue,
        keyLabel: names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
      )
      candidate = value.isValid ? value : nil
      label.stringValue = candidate?.title ?? "该组合键不可用，请换一个"
      alert.buttons[0].isEnabled = candidate != nil
      return nil
    }
    defer {
      if let monitor { NSEvent.removeMonitor(monitor) }
      hotKey?.isSuspended = false
    }
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn, let candidate,
          let data = try? JSONEncoder().encode(candidate) else { return }
    guard hotKey?.updateShortcut(shortcutChoice, custom: candidate) == true else {
      showMessage("快捷键不可用", detail: "该组合键已被系统或其他应用占用，请换一个。原快捷键保持不变。")
      return
    }
    customShortcut = candidate
    appDefaults.set(data, forKey: "customShortcut")
    shortcut.reset()
    status = idleStatus
    refreshMenu()
  }

  @objc private func clearHistory(_ sender: Any?) {
    let alert = NSAlert()
    alert.messageText = "清空本地历史？"
    alert.informativeText = "将永久删除语音文字、对应统计以及损坏历史的恢复备份。个人词库不受影响。"
    alert.addButton(withTitle: "清空")
    alert.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    lastPolishedDelivery = nil
    status = history.clearAll() ? "历史已清空" : "清理未全部完成，请检查本地文件权限"
    refreshMenu()
  }

  private func deleteHistoryEntry(_ entry: HistoryEntry) {
    statusItem.menu?.cancelTracking()
    let alert = NSAlert()
    alert.messageText = "删除这条记录？"
    alert.informativeText = String(entry.text.prefix(120))
    alert.addButton(withTitle: "删除")
    alert.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    status = history.delete(id: entry.id) ? "记录已删除" : "删除失败，原记录已保留"
    refreshMenu()
  }

  @objc private func setHistoryRetention(_ sender: NSMenuItem) {
    guard let retention = HistoryRetention(rawValue: sender.tag), retention != history.retention else { return }
    let alert = NSAlert()
    if retention == .never {
      alert.messageText = "开启无痕模式？"
      alert.informativeText = "将永久清空现有本地听写历史与统计，且后续听写不再保存任何历史记录。个人词库不受影响。"
      alert.addButton(withTitle: "开启无痕模式")
      alert.addButton(withTitle: "取消")
    } else {
      alert.messageText = "更改历史保存期限？"
      alert.informativeText = "\(retention.title)。超出期限的现有记录将永久删除，对应统计也会更新。"
      alert.addButton(withTitle: "确认更改")
      alert.addButton(withTitle: "取消")
    }
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    if retention == .never {
      lastPolishedDelivery = nil
    }
    let updated = history.setRetention(retention)
    status = updated
      ? (retention == .never ? "已开启无痕模式（不保存历史）" : "历史保存期限已更新")
      : "修改失败，原设置已保留"
    if updated {
      dashboardViewModel.showToast(
        retention == .never ? "已开启无痕模式，现有历史已清空" : "历史保存期限已更新"
      )
    }
    refreshMenu()
  }

  private func correctHistoryEntry(_ entry: HistoryEntry) {
    statusItem.menu?.cancelTracking()
    let alert = NSAlert()
    alert.messageText = "修正记录"
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 194))
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 80, width: 360, height: 114))
    scroll.borderType = .bezelBorder
    scroll.hasVerticalScroller = true
    let editor = NSTextView(frame: scroll.bounds)
    editor.isRichText = false
    editor.font = .systemFont(ofSize: 13)
    editor.string = entry.text
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    scroll.documentView = editor
    content.addSubview(scroll)
    let vocabularyScope = NSPopUpButton(frame: NSRect(x: 0, y: 48, width: 360, height: 26))
    vocabularyScope.addItem(withTitle: "仅修正这条记录")
    vocabularyScope.item(at: 0)?.tag = 0
    vocabularyScope.addItem(withTitle: "同时加入个人词库")
    vocabularyScope.item(at: 1)?.tag = 1
    if let workspaceURL {
      vocabularyScope.addItem(withTitle: "同时加入项目词库 · \(workspaceURL.lastPathComponent)")
      vocabularyScope.item(at: 2)?.tag = 2
    }
    content.addSubview(vocabularyScope)
    let wrong = NSTextField(frame: NSRect(x: 0, y: 8, width: 170, height: 26))
    wrong.placeholderString = "识别错词"
    wrong.setAccessibilityLabel("识别错词")
    let correct = NSTextField(frame: NSRect(x: 190, y: 8, width: 170, height: 26))
    correct.placeholderString = "正确词语"
    correct.setAccessibilityLabel("正确词语")
    content.addSubview(wrong)
    content.addSubview(correct)
    alert.accessoryView = content
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    hotKey?.isSuspended = true
    defer { hotKey?.isSuspended = false }
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    guard !editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      showMessage("未保存", detail: "记录不能为空。")
      return
    }
    do {
      let scope = vocabularyScope.selectedItem?.tag ?? 0
      if scope != 0 {
        var aliasText = wrong.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var canonicalText = correct.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Auto-extract the edited word pair from the transcript diff if the user edited text directly.
        if aliasText.isEmpty && canonicalText.isEmpty,
           let inferred = autoDiffCorrectionPair(original: entry.text, edited: editor.string) {
          aliasText = inferred.wrong
          canonicalText = inferred.correct
        }
        guard entry.text.localizedCaseInsensitiveContains(aliasText),
              !aliasText.isEmpty else {
          showMessage("未保存", detail: "错词必须出现在原记录中（也可直接在上方改字留空自动提取）。")
          return
        }
        if scope == 1 {
          personalVocabulary = try savePersonalVocabularyCorrection(
            alias: aliasText, canonical: canonicalText, to: personalVocabularyURL
          )
          personalVocabularyModifiedAt = (try? FileManager.default.attributesOfItem(atPath: personalVocabularyURL.path))?[.modificationDate] as? Date
          recentVocabulary.recordBoost(canonicalText)
        } else if scope == 2, let workspaceURL {
          let updated = try saveWorkspaceVocabularyCorrection(
            alias: aliasText, canonical: canonicalText, in: workspaceURL
          )
          workspaceVocabulary = updated
          if let split = try? loadWorkspaceVocabularySplit(from: workspaceURL) {
            workspaceManifestVocabulary = split.manifestEntries
            workspaceScrapedVocabulary = split.scrapedEntries
          }
          recentVocabulary.recordBoost(canonicalText)
        }
      }
      let corrected = scope == 0 ? editor.string : applyWorkspaceVocabulary(
        to: editor.string,
        entries: activeVocabularyEntries
      )
      let updatedOK = history.update(id: entry.id, text: corrected)
      status = updatedOK
        ? "记录已修正" : (scope != 0 ? "词库已保存，但记录修改失败" : "修改失败，原记录已保留")
      if updatedOK {
        dashboardViewModel.showToast(scope != 0 ? "记录已修正并同步入词库" : "记录已修正")
      }
    } catch {
      showMessage("词库未保存", detail: error.localizedDescription)
    }
    refreshMenu()
  }

  private func showMessage(_ title: String, detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "好")
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }

  @objc private func configureUpdateSource(_ sender: Any?) {
    guard downloadTask == nil else { return }
    let alert = NSAlert()
    alert.messageText = "更新地址"
    alert.informativeText = "仅在手动点击「检查更新」时请求该 HTTPS 版本清单地址。清空并保存可永久关闭网络更新；语音识别始终在本地完成。"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
    field.stringValue = resolvedUpdateManifestURL()
    field.placeholderString = defaultOfficialUpdateManifestURL
    alert.accessoryView = field
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if value.isEmpty {
        appDefaults.set("", forKey: "updateManifestURL")
      } else {
        _ = try AppUpdate.validatedHTTPSURL(value)
        appDefaults.set(value, forKey: "updateManifestURL")
      }
      status = value.isEmpty ? "网络更新已关闭" : "更新地址已保存"
    } catch { showMessage("更新地址无效", detail: error.localizedDescription) }
    refreshMenu()
  }

  private func scheduleOptionalLaunchUpdateCheck(delaySeconds: UInt64 = 4) {
    silentUpdateCheckTask?.cancel()
    silentUpdateCheckTask = nil
    guard checkUpdatesOnLaunch, downloadTask == nil else { return }
    let value = resolvedUpdateManifestURL()
    guard !value.isEmpty,
          let endpoint = try? AppUpdate.validatedHTTPSURL(value) else {
      return
    }
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    silentUpdateCheckTask = Task { @MainActor [weak self] in
      if delaySeconds > 0 {
        try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
      }
      guard !Task.isCancelled, let self, self.checkUpdatesOnLaunch, self.downloadTask == nil else { return }
      do {
        if let manifest = try await AppUpdate.fetchNewer(from: endpoint, currentVersion: version) {
          guard !Task.isCancelled else { return }
          self.dashboardViewModel.availableUpdateVersion = manifest.version
          self.dashboardViewModel.updateStatusText = "发现新版本 v\(manifest.version)"
        } else {
          guard !Task.isCancelled else { return }
          self.dashboardViewModel.availableUpdateVersion = nil
        }
      } catch {
        // Stay completely silent on opt-in launch check errors; users can inspect manually in Settings.
      }
    }
  }

  @objc private func checkForUpdates(_ sender: Any?) {
    guard downloadTask == nil else { return }
    let value = resolvedUpdateManifestURL()
    guard !value.isEmpty,
          let endpoint = try? AppUpdate.validatedHTTPSURL(value) else {
      configureUpdateSource(nil)
      return
    }
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    let updateID = UUID()
    activeUpdateID = updateID
    status = "正在检查更新"
    dashboardViewModel.updateStatusText = "正在检查更新…"
    downloadTask = Task { @MainActor in
      defer {
        if self.activeUpdateID == updateID {
          self.activeUpdateID = nil
        }
        self.downloadTask = nil
        self.refreshMenu()
      }
      do {
        guard let manifest = try await AppUpdate.fetchNewer(from: endpoint, currentVersion: version) else {
          self.status = "已是最新版本"
          self.dashboardViewModel.availableUpdateVersion = nil
          self.dashboardViewModel.updateStatusText = "当前已是最新版本（v\(version)）"
          self.showMessage("已是最新版本", detail: "Linea Lite \(version)")
          return
        }
        self.dashboardViewModel.availableUpdateVersion = manifest.version
        self.dashboardViewModel.updateStatusText = "发现新版本 v\(manifest.version)"
        let alert = NSAlert()
        alert.messageText = "发现新版本 \(manifest.version)"
        if let notes = manifest.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
          alert.informativeText = "\(notes)\n\n下载并通过签名与校验后，由你确认安装。现有语音模型和本地历史不会被替换。"
        } else {
          alert.informativeText = "下载并通过签名与校验后，由你确认安装。现有语音模型和本地历史不会被替换。"
        }
        alert.addButton(withTitle: "下载")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        self.hotKey?.isSuspended = true
        let alertResponse = alert.runModal()
        guard alertResponse == .alertFirstButtonReturn else {
          self.hotKey?.isSuspended = false
          return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Linea-Lite-\(manifest.version)-macos-universal.dmg"
        panel.allowedContentTypes = [.diskImage]
        let panelResponse = panel.runModal()
        self.hotKey?.isSuspended = false
        guard panelResponse == .OK, let destination = panel.url else { return }
        self.status = "正在下载安装包"
        self.dashboardViewModel.updateStatusText = "正在下载安装包…"
        self.lastDownloadPercent = nil
        self.refreshMenu()
        let downloaded = try await AppUpdate.downloadVerified(
          manifest,
          to: destination,
          allowOverwrite: true
        ) { progress in
          Task { @MainActor [weak self] in
            guard let self, self.activeUpdateID == updateID else { return }
            let percent = progress.fractionCompleted.map { Int($0 * 100) }
            guard percent != self.lastDownloadPercent else { return }
            self.lastDownloadPercent = percent
            self.status = percent.map { "正在下载更新 · \($0)%" } ?? "正在下载更新"
            self.dashboardViewModel.updateStatusText = self.status
            self.statusMenuItem.title = self.status
            #if LINEA_UI_TEST
            self.testStatus.stringValue = self.status
            #endif
          }
        }
        self.status = "安装包已下载并通过签名与校验"
        self.dashboardViewModel.availableUpdateVersion = nil
        self.dashboardViewModel.updateStatusText = "v\(manifest.version) 安装包已下载并通过校验"
        let readyAlert = NSAlert()
        readyAlert.messageText = "v\(manifest.version) 安装包已就绪"
        readyAlert.informativeText = "已通过 Ed25519 签名、Apple 开发者签名与 SHA-256 校验。\n\n你可以立即打开安装包将 Linea Lite 拖入「应用程序」文件夹，现有本地模型与听写历史会完整保留。"
        readyAlert.addButton(withTitle: "立即打开安装包")
        readyAlert.addButton(withTitle: "在 Finder 中显示")
        readyAlert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        self.hotKey?.isSuspended = true
        let readyResponse = readyAlert.runModal()
        self.hotKey?.isSuspended = false
        switch readyResponse {
        case .alertFirstButtonReturn:
          NSWorkspace.shared.open(downloaded)
        case .alertSecondButtonReturn:
          NSWorkspace.shared.activateFileViewerSelecting([downloaded])
        default:
          break
        }
      } catch is CancellationError {
        self.status = "更新下载已取消"
        self.dashboardViewModel.updateStatusText = "已取消检查"
      } catch {
        self.status = "更新未完成"
        self.dashboardViewModel.updateStatusText = "检查失败"
        self.showMessage("更新未完成", detail: error.localizedDescription)
      }
    }
    refreshMenu()
  }

  @objc private func cancelUpdate(_ sender: Any?) {
    downloadTask?.cancel()
  }

  private func promptForModelIfNeeded(force: Bool = false) {
    reloadInstalledModelsCache()
    syncSelectedModelProfile()
    guard cachedInstalledModels[selectedModelProfile] == nil, force || !hasPromptedForModel else { return }
    hasPromptedForModel = true
    #if LINEA_UI_TEST
    let alert = NSAlert()
    alert.messageText = "导入本地语音模型"
    alert.informativeText = "选择本地语音识别模型，校验成功后移入应用目录。"
    alert.addButton(withTitle: "选择模型")
    alert.addButton(withTitle: "稍后")
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn {
      chooseModelFile(expectedProfile: nil)
    } else {
      preparePermissions()
    }
    #else
    showDashboard(tab: .voiceInput)
    #endif
  }

  @objc private func selectModelProfile(_ sender: NSMenuItem) {
    guard canMutateModel,
          let rawValue = sender.representedObject as? String,
          let profile = QwenModelProfile(rawValue: rawValue) else { return }
    reloadInstalledModelsCache()
    guard cachedInstalledModels[profile] != nil else {
      showDashboard(tab: .modelEngine)
      dashboardViewModel.showToast("请先下载或导入 \(profile.displayName)")
      return
    }
    if selectedModelProfile != profile {
      selectedModelProfile = profile
      appDefaults.set(profile.rawValue, forKey: "selectedModelProfile")
      scheduleModelProfileWarmup(profile)
      status = "已切换为 \(profile.displayName)"
    } else {
      status = idleStatus
    }
    refreshMenu()
  }

  @objc private func selectIdlePolicy(_ sender: NSMenuItem) {
    guard let policy = QwenIdlePolicy(rawValue: sender.tag) else { return }
    modelIdlePolicy = policy
    appDefaults.set(policy.rawValue, forKey: "modelIdlePolicy")
    Task.detached(priority: .utility) { setQwenIdlePolicy(policy) }
    invalidateLocalLLMWarmupCache()
    status = "模型常驻：\(policy.shortTitle)"
    refreshMenu()
  }

  @objc private func selectRecognitionLanguage(_ sender: NSMenuItem) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering,
          let rawValue = sender.representedObject as? String,
          let language = QwenRecognitionLanguage(rawValue: rawValue) else { return }
    recognitionLanguage = language
    appDefaults.set(language.rawValue, forKey: "recognitionLanguage")
    status = "识别语言：\(language.shortTitle)"
    refreshMenu()
  }

  @objc private func selectPunctuationStyle(_ sender: NSMenuItem) {
    guard let rawValue = sender.representedObject as? String,
          let style = PunctuationStyle(rawValue: rawValue) else { return }
    punctuationStyle = style
    appDefaults.set(style.rawValue, forKey: "punctuationStyle")
    status = "标点风格：\(style.shortTitle)"
    refreshMenu()
  }

  @objc private func toggleFillerWords(_ sender: Any?) {
    removeFillerWords.toggle()
    appDefaults.set(removeFillerWords, forKey: "removeFillerWords")
    status = removeFillerWords ? "已开启轻度去口水词" : "已关闭轻度去口水词"
    refreshMenu()
  }

  @objc private func toggleLiveTranscriptPreview(_ sender: Any?) {
    liveTranscriptPreview.toggle()
    appDefaults.set(liveTranscriptPreview, forKey: "liveTranscriptPreview")
    engine.livePreviewEnabled = liveTranscriptPreview
    if !liveTranscriptPreview {
      hud.hideLivePreview()
    }
    status = liveTranscriptPreview ? "已开启实时悬浮预览" : "已关闭实时悬浮预览"
    refreshMenu()
  }

  @objc private func toggleLivePreviewNearCursor(_ sender: Any?) {
    livePreviewNearCursor.toggle()
    appDefaults.set(livePreviewNearCursor, forKey: "livePreviewNearCursor")
    status = livePreviewNearCursor ? "实时预览已设为跟随输入框" : "实时预览已固定在底部波形上方"
    refreshMenu()
  }

  @objc private func toggleBuiltInTechLexicon(_ sender: Any?) {
    useBuiltInTechLexicon.toggle()
    appDefaults.set(useBuiltInTechLexicon, forKey: "useBuiltInTechLexicon")
    status = useBuiltInTechLexicon
      ? "已开启内置通用研发词库（\(defaultTechLexicon.count) 词）"
      : "已关闭内置通用研发词库"
    refreshMenu()
  }

  @objc private func scanDirectoryIntoPersonalVocabulary(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.title = "选择要扫描的项目或工作区目录"
    panel.message = "仅读取目录名、.linea-vocabulary.json 及包清单名称，合并到个人词库中。"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let folderURL = panel.url else { return }
    do {
      let result = try importDiscoveredPersonalVocabulary(from: folderURL, to: personalVocabularyURL)
      personalVocabulary = result.entries
      personalVocabularyModifiedAt = (try? FileManager.default.attributesOfItem(atPath: personalVocabularyURL.path))?[.modificationDate] as? Date
      status = result.addedCount > 0
        ? "已补充 \(result.addedCount) 个新词（个人词库共 \(result.entries.count) 词）"
        : "未发现新词条（个人词库共 \(result.entries.count) 词）"
      showMessage(
        "目录扫描完成",
        detail: result.addedCount > 0
          ? "从 \(folderURL.lastPathComponent) 新增 \(result.addedCount) 个项目/依赖词条，当前个人词库共 \(result.entries.count) 个词。"
          : "目录 \(folderURL.lastPathComponent) 中的项目名均已在个人词库中（当前共 \(result.entries.count) 个词）。"
      )
    } catch {
      showMessage("扫描导入失败", detail: error.localizedDescription)
    }
    refreshMenu()
  }

  @objc private func toggleCJKLatinSpacing(_ sender: Any?) {
    cjkLatinSpacing.toggle()
    appDefaults.set(cjkLatinSpacing, forKey: "cjkLatinSpacing")
    status = cjkLatinSpacing ? "已开启中英文自动加空格" : "已关闭中英文自动加空格"
    refreshMenu()
  }

  private func persistLLMCorrectionConfig() {
    if let data = try? JSONEncoder().encode(llmCorrectionConfig) {
      appDefaults.set(data, forKey: "llmCorrectionConfig")
    }
  }

  @objc private func selectLLMProcessingMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
          let mode = LLMProcessingMode(rawValue: raw) else { return }
    llmCorrectionConfig.mode = mode
    persistLLMCorrectionConfig()
    invalidateLocalLLMWarmupCache()
    if llmCorrectionConfig.enabled {
      scheduleLocalLLMWarmupIfEnabled()
    }
    status = "LLM 模式：\(mode.shortTitle)"
    refreshMenu()
  }

  @objc private func toggleLLMCorrection(_ sender: Any?) {
    if !llmCorrectionConfig.enabled {
      if resolvedLLMChatCompletionsURL(from: llmCorrectionConfig.baseURL) == nil
          || llmCorrectionConfig.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        configureLLMCorrection(nil)
        return
      }
      llmCorrectionConfig.enabled = true
      persistLLMCorrectionConfig()
      scheduleLocalLLMWarmupIfEnabled()
      status = "已开启 LLM 智能整理（\(llmCorrectionConfig.summaryLabel)）"
    } else {
      llmCorrectionConfig.enabled = false
      persistLLMCorrectionConfig()
      status = "已关闭 LLM 智能整理"
    }
    refreshMenu()
  }

  @objc private func toggleLLMSendContext(_ sender: Any?) {
    llmCorrectionConfig.sendWindowContext.toggle()
    persistLLMCorrectionConfig()
    status = llmCorrectionConfig.sendWindowContext
      ? "LLM 整理将附带窗口与输入框上下文"
      : "LLM 整理仅发送识别文本与术语表"
    refreshMenu()
  }

  @objc private func configureLLMCorrection(_ sender: Any?) {
    dashboardViewModel.expandLLMConfig = true
    showDashboard(tab: .modelEngine)
  }

  @objc private func selectAudioInput(_ sender: NSMenuItem) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering else { return }
    let next: AudioInputSelection
    switch sender.tag {
    case 0:
      next = .systemDefault
    case 1:
      next = .builtInPreferred
    default:
      guard let uid = sender.representedObject as? String, !uid.isEmpty else { return }
      next = .deviceUID(uid)
    }
    audioInputSelection = next
    if let stored = next.storageValue {
      appDefaults.set(stored, forKey: "audioInputDeviceUID")
    } else {
      appDefaults.removeObject(forKey: "audioInputDeviceUID")
    }
    engine.audioInputSelection = next
    cachedInputDevices = availableAudioInputDevices()
    engine.invalidatePreparedRecorder()
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      engine.prepareRecorder()
    }
    status = "麦克风：\(audioInputSelectionSummary(selection: next, available: cachedInputDevices))"
    refreshMenu()
  }

  @objc private func selectAudioCaptureMode(_ sender: NSMenuItem) {
    guard !engine.isBusy, !isStarting, !isFinishing, !isDelivering,
          let rawValue = sender.representedObject as? String,
          let mode = AudioCaptureMode(rawValue: rawValue) else { return }
    audioCaptureMode = mode
    appDefaults.set(mode.rawValue, forKey: "audioCaptureMode")
    engine.audioCaptureMode = mode
    engine.invalidatePreparedRecorder()
    if !mode.usesVoiceProcessing, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      engine.prepareRecorder()
    }
    status = "收音模式：\(mode.shortTitle)"
    refreshMenu()
  }

  @objc private func toggleLaunchAtLogin(_ sender: Any?) {
    let service = SMAppService.mainApp
    do {
      if service.status == .enabled {
        try service.unregister()
        status = "已关闭开机自动启动"
        dashboardViewModel.showToast("已关闭开机自动启动")
      } else {
        try service.register()
        if service.status == .requiresApproval {
          status = "请在系统设置 → 登录项中允许 Linea Lite"
          dashboardViewModel.showToast("请在系统设置 → 登录项中允许 Linea Lite")
        } else {
          status = "已开启开机自动启动"
          dashboardViewModel.showToast("已开启开机自动启动")
        }
      }
    } catch {
      showMessage("无法更改开机启动", detail: error.localizedDescription)
    }
    refreshMenu()
  }

  @objc private func openPersonalVocabulary(_ sender: Any?) {
    do {
      if !FileManager.default.fileExists(atPath: personalVocabularyURL.path) {
        try FileManager.default.createDirectory(
          at: personalVocabularyURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        let seed = Data("{\n  \"terms\": []\n}\n".utf8)
        try seed.write(to: personalVocabularyURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: personalVocabularyURL.path)
      }
      if !NSWorkspace.shared.open(personalVocabularyURL) {
        NSWorkspace.shared.activateFileViewerSelecting([personalVocabularyURL])
      }
    } catch {
      showMessage("无法打开个人词库", detail: error.localizedDescription)
    }
  }

  @objc private func removeUnusedModel(_ sender: Any?) {
    guard canMutateModel else { return }
    reloadInstalledModelsCache()
    syncSelectedModelProfile()
    let unused = QwenModelProfile.allCases.filter { $0 != selectedModelProfile && cachedInstalledModels[$0] != nil }
    guard let target = unused.first, let installed = cachedInstalledModels[target] else { return }
    let alert = NSAlert()
    alert.messageText = "移除未使用的 \(target.displayName)？"
    alert.informativeText = "将删除 \(installed.artifact.filename)（\(target.approximateSizeLabel)）以释放磁盘空间。当前激活的 \(selectedModelProfile.displayName) 与本地历史不受影响。"
    alert.addButton(withTitle: "移除")
    alert.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    hotKey?.isSuspended = true
    let response = alert.runModal()
    hotKey?.isSuspended = false
    guard response == .alertFirstButtonReturn, canMutateModel else { return }
    do {
      _ = try removeInstalledQwenModel(for: target)
      reloadInstalledModelsCache()
      status = "已移除 \(target.displayName)"
    } catch {
      showMessage("移除模型失败", detail: error.localizedDescription)
    }
    refreshMenu()
  }

  @objc private func chooseModel(_ sender: Any?) {
    chooseModelFile(expectedProfile: nil)
  }

  private func chooseModelFile(expectedProfile: QwenModelProfile?) {
    guard canMutateModel else { return }
    let panel = NSOpenPanel()
    panel.title = expectedProfile.map { "导入 \($0.displayName) 模型" } ?? "导入本地 ASR 模型文件"
    switch expectedProfile {
    case .senseVoiceSmall:
      panel.message = "选择 sensevoice-small-q4_k.gguf 或 q8_0.gguf，校验成功后将复制并安装到 Linea Lite（原文件保留）。"
    case .whisperLargeV3Turbo:
      panel.message = "选择 ggml-large-v3-turbo-q5_0.bin 或 q8_0.bin，校验成功后将复制并安装到 Linea Lite（原文件保留）。"
    case .qwen0_6B:
      panel.message = "选择 qwen3-asr-0.6b-q4_k.gguf（约 638 MiB，支持旧版 / imatrix / Q8_0），校验成功后将复制并安装到 Linea Lite（原文件保留）。"
    case .qwen1_7B:
      panel.message = "选择 qwen3-asr-1.7b-q4_k.gguf（约 1.50 GiB，支持 imatrix / Q5_K / Q8_0），校验成功后将复制并安装到 Linea Lite（原文件保留）。"
    case nil:
      panel.message = "选择已校验的 SenseVoice / Whisper-Large-v3-Turbo / Qwen3-ASR 模型文件（.gguf / .bin），复制安装后原文件保持不变，支持多模型并存切换。"
    }
    panel.prompt = "导入"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    let types = ["gguf", "bin"].compactMap { UTType(filenameExtension: $0) }
    if !types.isEmpty {
      panel.allowedContentTypes = types
    }
    NSApp.activate(ignoringOtherApps: true)
    hotKey?.isSuspended = true
    let response = panel.runModal()
    hotKey?.isSuspended = false
    guard response == .OK, let sourceURL = panel.url else {
      preparePermissions()
      return
    }
    guard canMutateModel else {
      showMessage("当前无法导入", detail: "请等待录音、下载或引擎重载结束后再导入模型。")
      return
    }
    beginModelImport(from: sourceURL, expectedProfile: expectedProfile)
  }

  @objc private func revealModel(_ sender: Any?) {
    reloadInstalledModelsCache()
    syncSelectedModelProfile()
    guard let modelURL = cachedInstalledModels[selectedModelProfile]?.modelURL else { return }
    NSWorkspace.shared.activateFileViewerSelecting([modelURL])
  }

  @objc private func fixMicrophonePermission(_ sender: Any?) {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      engine.requestAccess { [weak self] allowed in
        self?.status = allowed ? "麦克风已授权" : "麦克风未授权"
        self?.refreshMenu()
      }
      return
    }
    openPrivacySettings("Privacy_Microphone")
  }

  @objc private func fixAccessibilityPermission(_ sender: Any?) {
    guard !AXIsProcessTrusted() else {
      enableHotKey()
      return
    }
    if accessibilityTimer == nil {
      prepareAccessibility()
    } else {
      requestAccessibility()
    }
    openPrivacySettings("Privacy_Accessibility")
  }

  @objc private func fixInputMonitoringPermission(_ sender: Any?) {
    guard !CGPreflightListenEventAccess() else {
      refreshMenu()
      return
    }
    _ = CGRequestListenEventAccess()
    openPrivacySettings("Privacy_ListenEvent")
  }

  private func openPrivacySettings(_ pane: String) {
    guard let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
    ) else { return }
    NSWorkspace.shared.open(url)
  }

  private func beginModelImport(from sourceURL: URL, expectedProfile: QwenModelProfile?) {
    isImportingModel = true
    status = "正在校验本地模型"
    hud.showProcessing("导入模型")
    refreshMenu()
    Task { [weak self] in
      let outcome = await Task.detached(priority: .utility) { [weak self] () -> Result<InstalledQwenModel, Error> in
        do {
          stopQwen()
          let installed = try installQwenModel(
            from: sourceURL,
            expectedProfile: expectedProfile,
            removeSource: false
          ) { progress in
            Task { @MainActor [weak self] in
              guard let self else { return }
              switch progress {
              case .copying: self.status = "正在暂存模型"
              case .verifying: self.status = "正在校验模型 SHA-256"
              case .installing: self.status = "正在安装模型"
              case .complete: self.status = "模型已就绪"
              }
              self.refreshMenu()
            }
          }
          return .success(installed)
        } catch {
          return .failure(error)
        }
      }.value
      self?.finishModelImport(outcome)
    }
  }

  private func finishModelImport(_ result: Result<InstalledQwenModel, Error>) {
    isImportingModel = false
    switch result {
    case .failure(let error):
      status = "语音模型导入失败"
      hud.showError()
      let alert = NSAlert()
      alert.messageText = "无法使用这个模型"
      alert.informativeText = error.localizedDescription
      alert.addButton(withTitle: "好")
      refreshMenu()
      NSApp.activate(ignoringOtherApps: true)
      alert.runModal()
    case .success(let installed):
      reloadInstalledModelsCache()
      selectedModelProfile = installed.profile
      appDefaults.set(installed.profile.rawValue, forKey: "selectedModelProfile")
      status = "\(installed.profile.displayName)（\(installed.artifact.variantLabel)）已就绪"
      hud.showComplete()
      refreshMenu()
      preparePermissions()
    }
  }

  private func preparePermissions() {
    switch capturePermissionAction(for: AVCaptureDevice.authorizationStatus(for: .audio)) {
    case .request:
      status = "等待麦克风授权"
      refreshMenu()
      engine.requestAccess { [weak self] _ in
        self?.prepareAccessibility()
      }
    case .start, .deny:
      prepareAccessibility()
    }
  }

  @objc private func chooseWorkspace(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.message = "选择包含项目术语或 .linea-vocabulary.json 的工作区。"
    panel.prompt = "选择"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    setWorkspace(url)
  }

  @objc private func clearWorkspace(_ sender: Any?) {
    workspaceURL = nil
    workspaceVocabulary = []
    workspaceManifestVocabulary = []
    workspaceScrapedVocabulary = []
    branchHotwords = []
    appDefaults.removeObject(forKey: "workspacePath")
    status = "已取消工作区词库关联"
    refreshMenu()
  }

  private func buildDiagnosticsReport() -> String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "development"
    #if arch(arm64)
      let architecture = "arm64"
    #elseif arch(x86_64)
      let architecture = "x86_64"
    #else
      let architecture = "unknown"
    #endif
    reloadInstalledModelsCache()
    syncSelectedModelProfile()
    let installed = QwenModelProfile.allCases.compactMap { cachedInstalledModels[$0] }
    let activeModel = cachedInstalledModels[selectedModelProfile]
    let modelStatus = activeModel.map {
      "\($0.profile.displayName) (\($0.artifact.filename), \($0.artifact.variantLabel), backend=\($0.profile.crispBackendName)) · Ready"
    } ?? "\(selectedModelProfile.displayName) · Missing"
    let installedSummary = installed.isEmpty
      ? "None"
      : installed.map { "\($0.profile.shortLabel) (\($0.artifact.variantLabel))" }.joined(separator: ", ")
    let microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
      ? "Allowed"
      : "Needs attention"
    let accessibilityTrusted = AXIsProcessTrusted()
    let inputMonitoringTrusted = CGPreflightListenEventAccess()
    let accessibilityStatus = accessibilityTrusted
      ? "Allowed"
      : "Needs attention (若升级/重签后已勾选仍未生效，请先点「−」移除再点「+」重新添加)"
    let inputMonitoringStatus = inputMonitoringTrusted
      ? "Allowed"
      : "Needs attention (全局快捷键与组合键防误触需允许输入监控)"
    return """
    Linea Lite \(version)
    Architecture: \(architecture)
    ASR model: \(modelStatus)
    Installed models: \(installedSummary)
    Model mirror: \(modelDownloadSource.mirror.rawValue)
    Language: \(recognitionLanguage.rawValue)
    Idle unload: \(modelIdlePolicy.shortTitle)
    Punctuation style: \(punctuationStyle.rawValue)
    Filler cleanup: \(removeFillerWords ? "On" : "Off")
    Live preview: \(liveTranscriptPreview ? (livePreviewNearCursor ? "On (Near input)" : "On (Bottom HUD)") : "Off")
    Audio input: \(audioInputSelectionSummary(selection: audioInputSelection, available: availableAudioInputDevices()))
    Capture mode: \(audioCaptureMode.shortTitle) (\(audioCaptureMode.rawValue))
    Last capture: \(engine.lastCaptureDiagnostics?.summaryLine ?? "None")
    Personal vocabulary: \(personalVocabulary.count) terms (Built-in tech lexicon: \(useBuiltInTechLexicon ? "\(defaultTechLexicon.count) terms" : "Off"), Quick phrases: \(quickPhrases.count))
    LLM correction: \(llmCorrectionConfig.summaryLabel) (Context: \(llmCorrectionConfig.sendWindowContext ? "On" : "Off"), Custom prompts: \(llmCorrectionConfig.customPrompts.customizedCount))
    Microphone: \(microphoneStatus)
    Accessibility: \(accessibilityStatus)
    Input Monitoring: \(inputMonitoringStatus)
    macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
    Shortcut: \(shortcutTitle)
    Auto update check: \(checkUpdatesOnLaunch ? "On (Ed25519 manifest)" : "Off (Manual only)")

    \(diagnosticSummaries.isEmpty ? "No diagnostics yet." : diagnosticSummaries.joined(separator: "\n"))

    No transcript or audio is included.
    """
  }

  private func exportDiagnosticsBundle() {
    let report = buildDiagnosticsReport()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: Date())

    let panel = NSSavePanel()
    panel.title = "导出 Linea Lite 诊断包"
    panel.message = "仅包含运行环境、权限与最近延迟指标，不含任何语音、转写正文或密钥。"
    panel.nameFieldStringValue = "linea-lite-diagnostics-\(stamp).txt"
    panel.allowedContentTypes = [.plainText]
    NSApp.activate(ignoringOtherApps: true)
    hotKey?.isSuspended = true
    let response = panel.runModal()
    hotKey?.isSuspended = false
    guard response == .OK, let destination = panel.url else { return }

    do {
      try Data(report.utf8).write(to: destination, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
      status = "诊断包已导出"
      dashboardViewModel.showToast("诊断包已导出（不含语音与转写内容）")
      NSWorkspace.shared.activateFileViewerSelecting([destination])
    } catch {
      showMessage("导出诊断包失败", detail: error.localizedDescription)
    }
  }

  @objc private func showDiagnostics(_ sender: Any?) {
    let report = buildDiagnosticsReport()
    let alert = NSAlert()
    alert.messageText = "本地诊断"
    alert.informativeText = report
    alert.addButton(withTitle: "复制")
    alert.addButton(withTitle: "导出诊断包…")
    alert.addButton(withTitle: "关闭")
    NSApp.activate(ignoringOtherApps: true)
    hotKey?.isSuspended = true
    let response = alert.runModal()
    hotKey?.isSuspended = false
    switch response {
    case .alertFirstButtonReturn:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(report, forType: .string)
    case .alertSecondButtonReturn:
      exportDiagnosticsBundle()
    default:
      break
    }
  }

  private func saveDiagnostics(
    audioDuration: TimeInterval,
    recognitionDuration: TimeInterval,
    postProcessingDuration: TimeInterval,
    outcome: String
  ) {
    appendDiagnostic(String(
      format: "Audio %.1fs; capture ready %.2fs; ASR %.2fs; format/paste dispatch %.2fs; %@.",
      audioDuration,
      captureReadyDelay,
      recognitionDuration,
      postProcessingDuration,
      outcome
    ))
  }

  private func appendDiagnostic(_ summary: String) {
    diagnosticSummaries.insert(summary, at: 0)
    diagnosticSummaries = Array(diagnosticSummaries.prefix(30))
    appDefaults.set(diagnosticSummaries, forKey: "diagnosticsV2")
  }

  private func loadSavedWorkspace() {
    guard let path = appDefaults.string(forKey: "workspacePath") else { return }
    setWorkspace(URL(fileURLWithPath: path), persist: false)
  }

  private func setWorkspace(_ url: URL, persist: Bool = true) {
    workspaceURL = url
    lastWorkspaceRefreshAt = ProcessInfo.processInfo.systemUptime
    if persist { appDefaults.set(url.path, forKey: "workspacePath") }
    Task { @MainActor in
      let loaded = await Task.detached(priority: .utility) {
        (try? loadWorkspaceVocabularySplit(from: url), workspaceBranchHotwords(from: url))
      }.value
      guard self.workspaceURL == url else { return }
      self.workspaceManifestVocabulary = loaded.0?.manifestEntries ?? []
      self.workspaceScrapedVocabulary = loaded.0?.scrapedEntries ?? []
      self.workspaceVocabulary = loaded.0?.combined ?? []
      self.branchHotwords = loaded.1
      let canUpdateStatus = (persist || self.status == "就绪" || self.status.hasPrefix("就绪 ·"))
        && !self.engine.isBusy && !self.isStarting && !self.isFinishing && !self.isDelivering
      if canUpdateStatus {
        self.status = loaded.0 == nil ? "工作区词库读取失败" : "已加载 \(self.workspaceVocabulary.count + self.branchHotwords.count) 个工作区词条"
      }
      self.refreshMenu()
    }
  }

  private func requestAccessibility() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    AXIsProcessTrustedWithOptions(options)
  }

  private func prepareAccessibility() {
    guard !AXIsProcessTrusted() else {
      enableHotKey()
      return
    }

    status = "请允许辅助功能权限"
    refreshMenu()
    requestAccessibility()
    accessibilityTimer?.invalidate()
    accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
      guard AXIsProcessTrusted() else { return }
      timer.invalidate()
      MainActor.assumeIsolated {
        self?.enableHotKey()
      }
    }
  }

  private func enableHotKey() {
    accessibilityTimer = nil
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      engine.prepareRecorder()
    }
    #if !LINEA_UI_TEST
    if cachedInstalledModels[selectedModelProfile] != nil {
      engine.prepareRecognition(profile: selectedModelProfile)
    }
    scheduleLocalLLMWarmupIfEnabled()
    #endif
    status = hotKey?.register() == true ? idleStatus : "快捷键注册失败，请在设置中更换"
    refreshMenu()
  }

  private func startLevelUpdates() {
    stopLevelUpdates()
    let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        if captureShouldAutomaticallyStop(duration: self.engine.recordingDuration) {
          self.finishDictation()
          return
        }
        self.hud.setLevel(self.engine.audioLevel)
      }
    }
    levelTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func stopLevelUpdates() {
    levelTimer?.invalidate()
    levelTimer = nil
  }

  private func refreshMenu(forceFullMenu: Bool = false) {
    if shortcut.wantsRecording || (engine.isRecording && !isFinishing) {
      statusItem.button?.title = "● Linea"
    } else if engine.isBusy || isStarting || isFinishing || isDelivering || isImportingModel || modelDownloadTask != nil {
      statusItem.button?.title = "… Linea"
    } else {
      let todayCount = history.todayCount()
      if history.retention == .never {
        statusItem.button?.title = "Linea"
        statusItem.button?.toolTip = "Linea Lite · 无痕模式（不保存历史）"
      } else {
        statusItem.button?.title = "Linea \(todayCount)"
        statusItem.button?.toolTip = "Linea Lite · 今日 \(todayCount) 条"
      }
    }
    statusMenuItem.title = status
    if isDashboardVisible || forceFullMenu {
      syncDashboard()
    }
    #if LINEA_UI_TEST
    testStatus.stringValue = status
    #else
    guard isMenuOpen || forceFullMenu else { return }
    #endif
    statusMenuItem.toolTip = status
    captureMenuItem.title = (engine.isRecording && !isFinishing) || isStarting ? "结束录音" : "开始录音"
    captureMenuItem.isEnabled = (!engine.isBusy || engine.isRecording) && !isFinishing && !isImportingModel && !isDelivering && !dashboardViewModel.isReloadingASR
    revertLastPolishMenuItem.isHidden = lastPolishedDelivery == nil
    revertLastPolishMenuItem.isEnabled = lastPolishedDelivery != nil && !engine.isBusy && !isFinishing && !isDelivering
    let canRetry = !engine.isBusy && !isStarting && !isFinishing && !isDelivering && engine.recovery.available() != nil
    retryMenuItem.isHidden = !canRetry
    discardRecordingMenuItem.isHidden = !canRetry
    shortcutMenuItem.title = "快捷键：\(shortcutTitle)"
    shortcutMenuItem.isEnabled = !engine.isBusy && !isStarting && !isFinishing && !isDelivering
    for item in shortcutMenuItem.submenu?.items ?? [] {
      item.state = (item.tag == 1 ? customShortcut != nil
        : customShortcut == nil && item.representedObject as? String == shortcutChoice.rawValue) ? .on : .off
      item.isEnabled = shortcutMenuItem.isEnabled
    }
    syncSelectedModelProfile()
    let canModifyModel = canMutateModel
    let installedByProfile = cachedInstalledModels
    let activeInstalled = installedByProfile[selectedModelProfile]
    if isImportingModel {
      modelMenuItem.title = "语音模型：正在校验导入…"
    } else if let activeInstalled {
      modelMenuItem.title = "语音模型：\(activeInstalled.profile.displayName)"
    } else {
      modelMenuItem.title = "语音模型：未导入"
    }
    modelMenuItem.isEnabled = canModifyModel
    for profile in QwenModelProfile.allCases {
      guard let item = modelProfileMenuItems[profile] else { continue }
      if let installed = installedByProfile[profile] {
        item.title = "\(profile.displayName)（\(profile.roleTag) · \(installed.artifact.variantLabel)）"
        item.state = selectedModelProfile == profile ? .on : .off
      } else {
        item.title = "\(profile.displayName)（\(profile.roleTag) · 未安装，点击下载…）"
        item.state = .off
      }
      item.isEnabled = canModifyModel
    }
    idlePolicyMenuItem.title = "模型常驻时长：\(modelIdlePolicy.shortTitle)"
    for item in idlePolicyMenuItem.submenu?.items ?? [] {
      item.state = item.tag == modelIdlePolicy.rawValue ? .on : .off
      item.isEnabled = !isImportingModel
    }
    importModelMenuItem.title = activeInstalled == nil ? "导入模型文件…" : "导入 / 更换模型文件…"
    importModelMenuItem.isEnabled = canModifyModel
    let hasUnusedModel = QwenModelProfile.allCases.contains {
      $0 != selectedModelProfile && installedByProfile[$0] != nil
    }
    removeUnusedModelMenuItem.isHidden = !hasUnusedModel
    removeUnusedModelMenuItem.isEnabled = canModifyModel && hasUnusedModel
    revealModelMenuItem.title = "在 Finder 中显示当前模型"
    revealModelMenuItem.isEnabled = activeInstalled != nil && !isImportingModel
    languageMenuItem.title = "识别语言：\(recognitionLanguage.shortTitle)"
    languageMenuItem.isEnabled = canModifyModel
    for item in languageMenuItem.submenu?.items ?? [] {
      item.state = item.representedObject as? String == recognitionLanguage.rawValue ? .on : .off
      item.isEnabled = canModifyModel
    }
    refreshAudioInputMenu(enabled: canModifyModel)
    captureModeMenuItem.title = "收音模式：\(audioCaptureMode.shortTitle)"
    captureModeMenuItem.isEnabled = canModifyModel
    for mode in AudioCaptureMode.allCases {
      if let item = captureModeMenuItems[mode] {
        item.state = audioCaptureMode == mode ? .on : .off
        item.isEnabled = canModifyModel
      }
    }
    punctuationStyleMenuItem.title = "标点风格：\(punctuationStyle.shortTitle)"
    punctuationStyleMenuItem.isEnabled = true
    for style in PunctuationStyle.allCases {
      if let item = punctuationStyleMenuItems[style] {
        item.state = punctuationStyle == style ? .on : .off
        item.isEnabled = true
      }
    }
    fillerWordsMenuItem.state = removeFillerWords ? .on : .off
    fillerWordsMenuItem.isEnabled = true
    cjkLatinSpacingMenuItem.state = cjkLatinSpacing ? .on : .off
    cjkLatinSpacingMenuItem.isEnabled = true
    livePreviewMenuItem.state = liveTranscriptPreview ? .on : .off
    livePreviewMenuItem.isEnabled = true
    livePreviewNearCursorMenuItem.state = livePreviewNearCursor ? .on : .off
    livePreviewNearCursorMenuItem.isEnabled = liveTranscriptPreview
    llmCorrectionMenuItem.title = "LLM 润色与纠错：\(llmCorrectionConfig.summaryLabel)"
    llmCorrectionMenuItem.isEnabled = true
    llmCorrectionToggleMenuItem.state = llmCorrectionConfig.enabled ? .on : .off
    llmCorrectionToggleMenuItem.isEnabled = true
    for mode in LLMProcessingMode.allCases {
      if let item = llmModeMenuItems[mode] {
        item.state = llmCorrectionConfig.mode == mode ? .on : .off
        item.isEnabled = true
      }
    }
    llmSendContextMenuItem.state = llmCorrectionConfig.sendWindowContext ? .on : .off
    llmSendContextMenuItem.isEnabled = true
    llmConfigureMenuItem.isEnabled = true
    builtInTechLexiconMenuItem.state = useBuiltInTechLexicon ? .on : .off
    builtInTechLexiconMenuItem.isEnabled = true
    scanVocabularyDirectoryMenuItem.isEnabled = !engine.isBusy && !isStarting && !isFinishing && !isDelivering
    launchAtLoginMenuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    launchAtLoginMenuItem.isEnabled = true
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      microphoneMenuItem.title = "麦克风：已授权"
      microphoneMenuItem.isEnabled = false
    case .notDetermined:
      microphoneMenuItem.title = "允许麦克风权限…"
      microphoneMenuItem.isEnabled = true
    case .denied, .restricted:
      microphoneMenuItem.title = "麦克风：打开系统设置…"
      microphoneMenuItem.isEnabled = true
    @unknown default:
      microphoneMenuItem.title = "麦克风：打开系统设置…"
      microphoneMenuItem.isEnabled = true
    }
    let accessibilityTrusted = AXIsProcessTrusted()
    let inputMonitoringTrusted = CGPreflightListenEventAccess()
    accessibilityMenuItem.title = accessibilityTrusted
      ? "辅助功能：已授权"
      : "辅助功能：打开系统设置…"
    accessibilityMenuItem.toolTip = accessibilityTrusted
      ? nil
      : "若更新或重签后已勾选仍未生效，请先点「−」移除再点「+」重新添加"
    accessibilityMenuItem.isEnabled = !accessibilityTrusted
    inputMonitoringMenuItem.title = inputMonitoringTrusted
      ? "输入监控：已授权"
      : "输入监控：打开系统设置…"
    inputMonitoringMenuItem.toolTip = inputMonitoringTrusted
      ? nil
      : "用于全局快捷键与组合键防误触；若已勾选仍未生效，请先点「−」移除再点「+」重新添加"
    inputMonitoringMenuItem.isEnabled = !inputMonitoringTrusted
    workspaceStatusMenuItem.title = workspaceURL.map { "工作区：\($0.lastPathComponent)" }
      ?? "工作区：未选择"
    clearWorkspaceMenuItem.isEnabled = workspaceURL != nil
    clearHistoryMenuItem.isEnabled = !history.entries.isEmpty
    retentionMenuItem.title = history.retention == .never ? "历史保存期限：无痕模式" : "历史保存期限"
    for item in retentionMenuItem.submenu?.items ?? [] {
      item.state = item.tag == history.retention.rawValue ? .on : .off
    }
    updateMenuItem.isEnabled = downloadTask == nil
    cancelUpdateMenuItem.isHidden = downloadTask == nil
    if isMenuOpen {
      historyView.update(entries: history.entries)
    }
  }

  private func refreshAudioInputMenu(enabled: Bool) {
    let devices = cachedInputDevices
    audioInputMenuItem.title = "麦克风输入：\(audioInputSelectionSummary(selection: audioInputSelection, available: devices))"
    audioInputMenuItem.isEnabled = enabled
    guard let submenu = audioInputMenuItem.submenu else { return }
    submenu.removeAllItems()

    let defaultItem = NSMenuItem(
      title: "跟随系统默认",
      action: #selector(selectAudioInput(_:)),
      keyEquivalent: ""
    )
    defaultItem.target = self
    defaultItem.tag = 0
    defaultItem.state = audioInputSelection == .systemDefault ? .on : .off
    defaultItem.isEnabled = enabled
    submenu.addItem(defaultItem)

    let builtInItem = NSMenuItem(
      title: "优先内置麦克风（避免蓝牙耳机延迟）",
      action: #selector(selectAudioInput(_:)),
      keyEquivalent: ""
    )
    builtInItem.target = self
    builtInItem.tag = 1
    builtInItem.state = audioInputSelection == .builtInPreferred ? .on : .off
    builtInItem.isEnabled = enabled
    submenu.addItem(builtInItem)

    if !devices.isEmpty {
      submenu.addItem(.separator())
      for device in devices {
        var tags: [String] = []
        if device.isBuiltIn { tags.append("内置") }
        if device.isBluetooth { tags.append("蓝牙") }
        if device.isDefault { tags.append("系统默认") }
        let suffix = tags.isEmpty ? "" : "（\(tags.joined(separator: " · "))）"
        let item = NSMenuItem(
          title: "\(device.name)\(suffix)",
          action: #selector(selectAudioInput(_:)),
          keyEquivalent: ""
        )
        item.target = self
        item.tag = 2
        item.representedObject = device.uid
        item.state = audioInputSelection == .deviceUID(device.uid) ? .on : .off
        item.isEnabled = enabled
        submenu.addItem(item)
      }
    }
  }

  // MARK: - Dashboard Window & Model Downloads

  private func applyTeamDistributionDefaultsIfNeeded() {
    guard let config = TeamDistributionConfig.loadDefault() else { return }
    teamConfig = config
    if appDefaults.data(forKey: "modelDownloadSource") == nil {
      if let mirror = config.defaultMirror {
        modelDownloadSource.mirror = mirror
      }
      if let customURL = config.customMirrorBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
         !customURL.isEmpty,
         (try? ModelDownloader.validatedDownloadURL(customURL, allowPrivateHTTP: true)) != nil {
        modelDownloadSource.customBaseURL = customURL
        if config.defaultMirror == nil {
          modelDownloadSource.mirror = .customTeam
        }
      }
    }
    if appDefaults.string(forKey: "selectedModelProfile") == nil,
       let rawProfile = config.defaultModelProfile,
       let profile = QwenModelProfile(rawValue: rawProfile) {
      selectedModelProfile = profile
    }
    if appDefaults.object(forKey: "updateManifestURL") == nil,
       let manifest = config.updateManifestURL?.trimmingCharacters(in: .whitespacesAndNewlines),
       (try? AppUpdate.validatedHTTPSURL(manifest)) != nil {
      appDefaults.set(manifest, forKey: "updateManifestURL")
    }
    if appDefaults.data(forKey: "llmCorrectionConfig") == nil {
      if let llmURL = config.defaultLLMBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
         !llmURL.isEmpty,
         resolvedLLMChatCompletionsURL(from: llmURL) != nil {
        llmCorrectionConfig.baseURL = llmURL
      }
      if let llmModel = config.defaultLLMModel?.trimmingCharacters(in: .whitespacesAndNewlines), !llmModel.isEmpty {
        llmCorrectionConfig.model = llmModel
      }
    }
  }

  @objc private func openDashboard(_ sender: Any?) {
    showDashboard(tab: nil)
  }

  @objc private func openModelEngine(_ sender: Any?) {
    showDashboard(tab: .modelEngine)
  }

  private func showDashboard(tab: DashboardTab?) {
    let controller: MainWindowController
    if let existing = mainWindowController {
      controller = existing
    } else {
      let created = MainWindowController(viewModel: dashboardViewModel)
      created.onVisibilityChanged = { [weak self] visible in
        self?.isDashboardVisible = visible
        if visible {
          self?.reloadInstalledModelsCache()
          self?.cachedInputDevices = availableAudioInputDevices()
          self?.reloadPersonalVocabularyIfNeeded()
          self?.dashboardViewModel.refreshPartialDownloadSizes()
          self?.syncDashboard()
        }
      }
      created.onBecameKey = { [weak self] in
        guard let self else { return }
        self.reloadInstalledModelsCache()
        self.cachedInputDevices = availableAudioInputDevices()
        self.reloadPersonalVocabularyIfNeeded()
        self.dashboardViewModel.refreshPartialDownloadSizes()
        self.syncDashboard()
      }
      mainWindowController = created
      controller = created
    }
    reloadInstalledModelsCache()
    cachedInputDevices = availableAudioInputDevices()
    reloadPersonalVocabularyIfNeeded()
    dashboardViewModel.refreshPartialDownloadSizes()
    syncDashboard()
    controller.open(tab: tab)
  }

  private func persistModelDownloadSource() {
    if let data = try? JSONEncoder().encode(modelDownloadSource) {
      appDefaults.set(data, forKey: "modelDownloadSource")
    }
  }

  private func configureDashboardActions() {
    let vm = dashboardViewModel
    vm.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
    vm.teamName = teamConfig?.teamName
    vm.llmAPIKey = LLMKeychainStore.loadAPIKey()

    vm.onToggleCapture = { [weak self] in self?.toggleCapture(nil) }
    vm.onRevertLastPolish = { [weak self] in self?.revertLastPolish(nil) }
    vm.onRetryFailedRecording = { [weak self] in self?.retryDictation(nil) }
    vm.onDiscardFailedRecording = { [weak self] in self?.discardFailedRecording(nil) }
    vm.onFixMicrophone = { [weak self] in self?.fixMicrophonePermission(nil) }
    vm.onFixAccessibility = { [weak self] in self?.fixAccessibilityPermission(nil) }
    vm.onFixInputMonitoring = { [weak self] in self?.fixInputMonitoringPermission(nil) }

    vm.onSelectShortcutChoice = { [weak self] choice in
      guard let self, !self.engine.isBusy, !self.isStarting, !self.isFinishing, !self.isDelivering else { return }
      self.shortcut.reset()
      self.shortcutChoice = choice
      self.customShortcut = nil
      appDefaults.removeObject(forKey: "customShortcut")
      self.hotKey?.updateShortcut(choice)
      appDefaults.set(choice.rawValue, forKey: "pushToTalkShortcut")
      self.status = self.idleStatus
      self.dashboardViewModel.showToast("快捷键已切换为 \(choice.title)")
      self.refreshMenu()
    }
    vm.onRecordCustomShortcut = { [weak self] in self?.recordCustomShortcut(nil) }

    vm.onSelectAudioInput = { [weak self] selection in
      guard let self, !self.engine.isBusy, !self.isStarting, !self.isFinishing, !self.isDelivering else { return }
      self.audioInputSelection = selection
      if let stored = selection.storageValue {
        appDefaults.set(stored, forKey: "audioInputDeviceUID")
      } else {
        appDefaults.removeObject(forKey: "audioInputDeviceUID")
      }
      self.engine.audioInputSelection = selection
      self.cachedInputDevices = availableAudioInputDevices()
      self.engine.invalidatePreparedRecorder()
      if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
        self.engine.prepareRecorder()
      }
      self.status = "麦克风：\(audioInputSelectionSummary(selection: selection, available: self.cachedInputDevices))"
      self.refreshMenu()
    }

    vm.onSelectCaptureMode = { [weak self] mode in
      guard let self, !self.engine.isBusy, !self.isStarting, !self.isFinishing, !self.isDelivering else { return }
      self.audioCaptureMode = mode
      appDefaults.set(mode.rawValue, forKey: "audioCaptureMode")
      self.engine.audioCaptureMode = mode
      self.engine.invalidatePreparedRecorder()
      if !mode.usesVoiceProcessing, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
        self.engine.prepareRecorder()
      }
      self.status = "收音模式：\(mode.shortTitle)"
      self.refreshMenu()
    }

    vm.onToggleLivePreview = { [weak self] enabled in
      guard let self else { return }
      self.liveTranscriptPreview = enabled
      appDefaults.set(enabled, forKey: "liveTranscriptPreview")
      self.engine.livePreviewEnabled = enabled
      if !enabled { self.hud.hideLivePreview() }
      self.refreshMenu()
    }

    vm.onToggleLivePreviewNearCursor = { [weak self] enabled in
      guard let self else { return }
      self.livePreviewNearCursor = enabled
      appDefaults.set(enabled, forKey: "livePreviewNearCursor")
      self.refreshMenu()
    }

    vm.onSelectModelProfile = { [weak self] profile in
      self?.switchToModelProfile(profile)
    }

    vm.onDownloadModel = { [weak self] artifact in
      self?.startModelDownload(artifact: artifact)
    }

    vm.onCancelModelDownload = { [weak self] in
      self?.cancelModelDownload()
    }

    vm.onRemoveModel = { [weak self] profile in
      self?.removeModelProfile(profile)
    }

    vm.onReloadASR = { [weak self] in
      self?.reloadActiveASRModel()
    }

    vm.onImportLocalModel = { [weak self] expected in
      self?.chooseModelFile(expectedProfile: expected)
    }

    vm.onRevealModel = { [weak self] profile in
      guard let self else { return }
      self.reloadInstalledModelsCache()
      if let url = self.cachedInstalledModels[profile]?.modelURL {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }

    vm.onUpdateDownloadSource = { [weak self] source in
      guard let self else { return nil }
      if source.mirror == .customTeam {
        let sampleArtifact = self.selectedModelProfile.defaultDownloadArtifact
          ?? QwenModelProfile.qwen0_6B.defaultDownloadArtifact!
        do {
          _ = try ModelDownloader.downloadURL(for: sampleArtifact, source: source)
        } catch {
          return error.localizedDescription
        }
      }
      self.modelDownloadSource = source
      self.persistModelDownloadSource()
      self.dashboardViewModel.downloadError = nil
      self.dashboardViewModel.showToast("镜像源已更新：\(source.mirror.shortTitle)")
      self.syncDashboard()
      return nil
    }

    vm.onSaveLLMConfig = { [weak self] updatedConfig, apiKey in
      guard let self else { return false }
      if updatedConfig.enabled {
        guard resolvedLLMChatCompletionsURL(from: updatedConfig.baseURL) != nil else {
          self.dashboardViewModel.llmTestSucceeded = false
          self.dashboardViewModel.llmTestMessage = "接口地址无效（远程需 https://，本机可用 http://127.0.0.1:...）"
          self.syncDashboard()
          return false
        }
        guard !updatedConfig.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          self.dashboardViewModel.llmTestSucceeded = false
          self.dashboardViewModel.llmTestMessage = "请填写模型名称（例如 qwen2.5:3b）"
          self.syncDashboard()
          return false
        }
      }
      let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
      let keychainSaved = LLMKeychainStore.saveAPIKey(apiKey)
      if !keychainSaved && !trimmedKey.isEmpty {
        self.dashboardViewModel.llmTestSucceeded = false
        self.dashboardViewModel.llmTestMessage = "无法将 API Key 写入系统钥匙串，请检查钥匙串权限后重试。"
        self.syncDashboard()
        return false
      }
      self.llmCorrectionConfig = updatedConfig
      self.persistLLMCorrectionConfig()
      self.dashboardViewModel.llmAPIKey = trimmedKey
      if self.dashboardViewModel.llmTestSucceeded == false {
        self.dashboardViewModel.llmTestMessage = nil
        self.dashboardViewModel.llmTestSucceeded = nil
      }
      invalidateLocalLLMWarmupCache()
      if updatedConfig.enabled {
        self.scheduleLocalLLMWarmupIfEnabled()
      }
      self.status = updatedConfig.enabled
        ? "LLM 智能整理已启用（\(updatedConfig.summaryLabel)）"
        : "LLM 配置已保存（未启用）"
      self.dashboardViewModel.showToast(updatedConfig.enabled ? "LLM 整理配置已保存并启用" : "LLM 配置已保存")
      self.refreshMenu()
      return true
    }

    vm.onTestLLMConnection = { [weak self] config, apiKey in
      guard let self else { return }
      self.dashboardViewModel.isTestingLLM = true
      self.dashboardViewModel.llmTestMessage = nil
      self.dashboardViewModel.llmTestSucceeded = nil
      Task { @MainActor [weak self] in
        let result = await testLLMCorrectionEndpoint(config: config, apiKey: apiKey)
        guard let self else { return }
        self.dashboardViewModel.isTestingLLM = false
        switch result {
        case .success(let summary):
          self.dashboardViewModel.llmTestSucceeded = true
          self.dashboardViewModel.llmTestMessage = summary
        case .failure(let error):
          self.dashboardViewModel.llmTestSucceeded = false
          self.dashboardViewModel.llmTestMessage = "测试失败：\(error.localizedDescription)"
        }
      }
    }

    vm.onSaveCustomPrompt = { [weak self] kind, text in
      guard let self else { return }
      self.llmCorrectionConfig.customPrompts.setCustomPrompt(text, for: kind)
      self.persistLLMCorrectionConfig()
      invalidateLocalLLMWarmupCache()
      if self.llmCorrectionConfig.enabled {
        self.scheduleLocalLLMWarmupIfEnabled()
      }
      let isReset = text == nil || !self.llmCorrectionConfig.customPrompts.isCustomized(for: kind)
      self.dashboardViewModel.showToast(isReset ? "已恢复「\(kind.title)」默认提示词" : "已保存「\(kind.title)」自定义提示词")
      self.syncDashboard()
    }

    vm.onCopyText = { [weak self] text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      self?.dashboardViewModel.showToast("已复制到剪贴板")
    }

    vm.onCorrectHistoryEntry = { [weak self] entry in
      self?.correctHistoryEntry(entry)
    }

    vm.onDeleteHistoryEntry = { [weak self] entry in
      self?.deleteHistoryEntry(entry)
    }

    vm.onSetHistoryRetention = { [weak self] retention in
      guard let self, retention != self.history.retention else { return }
      let fakeItem = NSMenuItem()
      fakeItem.tag = retention.rawValue
      self.setHistoryRetention(fakeItem)
    }

    vm.onClearHistory = { [weak self] in
      self?.clearHistory(nil)
    }

    vm.onUpsertVocabulary = { [weak self] canonical, aliases, previousCanonical in
      guard let self else { return nil }
      do {
        self.personalVocabulary = try upsertPersonalVocabularyEntry(
          canonical: canonical,
          aliases: aliases,
          replacingPreviousCanonical: previousCanonical,
          to: personalVocabularyURL
        )
        self.personalVocabularyModifiedAt = (try? FileManager.default.attributesOfItem(atPath: personalVocabularyURL.path))?[.modificationDate] as? Date
        self.recentVocabulary.recordBoost(canonical.trimmingCharacters(in: .whitespacesAndNewlines))
        self.dashboardViewModel.showToast("已保存术语「\(canonical.trimmingCharacters(in: .whitespacesAndNewlines))」")
        self.refreshMenu()
        return nil
      } catch {
        return error.localizedDescription
      }
    }

    vm.onDeleteVocabulary = { [weak self] canonical in
      guard let self else { return }
      do {
        self.personalVocabulary = try deletePersonalVocabularyEntry(canonical: canonical, from: personalVocabularyURL)
        self.personalVocabularyModifiedAt = (try? FileManager.default.attributesOfItem(atPath: personalVocabularyURL.path))?[.modificationDate] as? Date
        self.dashboardViewModel.showToast("已移除术语「\(canonical)」")
        self.refreshMenu()
      } catch {
        self.showMessage("删除词条失败", detail: error.localizedDescription)
      }
    }

    vm.onToggleBuiltInLexicon = { [weak self] enabled in
      guard let self else { return }
      self.useBuiltInTechLexicon = enabled
      appDefaults.set(enabled, forKey: "useBuiltInTechLexicon")
      self.refreshMenu()
    }

    vm.onChooseWorkspace = { [weak self] in self?.chooseWorkspace(nil) }
    vm.onClearWorkspace = { [weak self] in self?.clearWorkspace(nil) }
    vm.onScanDirectoryVocabulary = { [weak self] in self?.scanDirectoryIntoPersonalVocabulary(nil) }
    vm.onOpenPersonalVocabularyFile = { [weak self] in self?.openPersonalVocabulary(nil) }

    vm.onUpsertQuickPhrase = { [weak self] id, trigger, expansion, enabled in
      guard let self else { return nil }
      do {
        self.quickPhrases = try upsertQuickPhrase(
          id: id,
          trigger: trigger,
          expansion: expansion,
          enabled: enabled,
          to: quickPhrasesURL
        )
        self.dashboardViewModel.showToast("已保存常用语「\(trigger.trimmingCharacters(in: .whitespacesAndNewlines))」")
        self.syncDashboard()
        return nil
      } catch {
        return error.localizedDescription
      }
    }

    vm.onToggleQuickPhrase = { [weak self] phrase, enabled in
      guard let self else { return }
      if let updated = try? upsertQuickPhrase(
        id: phrase.id,
        trigger: phrase.trigger,
        expansion: phrase.expansion,
        enabled: enabled,
        to: quickPhrasesURL
      ) {
        self.quickPhrases = updated
        self.syncDashboard()
      }
    }

    vm.onDeleteQuickPhrase = { [weak self] id in
      guard let self else { return }
      if let updated = try? deleteQuickPhrase(id: id, from: quickPhrasesURL) {
        self.quickPhrases = updated
        self.dashboardViewModel.showToast("已删除常用语")
        self.syncDashboard()
      }
    }

    vm.onSelectLanguage = { [weak self] lang in
      guard let self, !self.engine.isBusy, !self.isStarting, !self.isFinishing, !self.isDelivering else { return }
      self.recognitionLanguage = lang
      appDefaults.set(lang.rawValue, forKey: "recognitionLanguage")
      self.status = "识别语言：\(lang.shortTitle)"
      self.refreshMenu()
    }

    vm.onSelectIdlePolicy = { [weak self] policy in
      guard let self else { return }
      self.modelIdlePolicy = policy
      appDefaults.set(policy.rawValue, forKey: "modelIdlePolicy")
      Task.detached(priority: .utility) { setQwenIdlePolicy(policy) }
      invalidateLocalLLMWarmupCache()
      self.status = "模型常驻：\(policy.shortTitle)"
      self.refreshMenu()
    }

    vm.onSelectPunctuationStyle = { [weak self] style in
      guard let self else { return }
      self.punctuationStyle = style
      appDefaults.set(style.rawValue, forKey: "punctuationStyle")
      self.status = "标点风格：\(style.shortTitle)"
      self.dashboardViewModel.showToast("标点风格已切换为「\(style.shortTitle)」")
      self.refreshMenu()
    }

    vm.onToggleFillerWords = { [weak self] enabled in
      guard let self else { return }
      self.removeFillerWords = enabled
      appDefaults.set(enabled, forKey: "removeFillerWords")
      self.refreshMenu()
    }

    vm.onToggleCJKLatinSpacing = { [weak self] enabled in
      guard let self else { return }
      self.cjkLatinSpacing = enabled
      appDefaults.set(enabled, forKey: "cjkLatinSpacing")
      self.refreshMenu()
    }

    vm.onToggleLaunchAtLogin = { [weak self] _ in
      self?.toggleLaunchAtLogin(nil)
    }

    vm.onToggleCheckUpdatesOnLaunch = { [weak self] enabled in
      guard let self else { return }
      self.checkUpdatesOnLaunch = enabled
      appDefaults.set(enabled, forKey: "checkUpdatesOnLaunch")
      self.dashboardViewModel.checkUpdatesOnLaunch = enabled
      if enabled {
        self.dashboardViewModel.showToast("已开启启动时静默检查更新")
        #if !LINEA_UI_TEST
        self.scheduleOptionalLaunchUpdateCheck(delaySeconds: 0)
        #endif
      } else {
        self.silentUpdateCheckTask?.cancel()
        self.silentUpdateCheckTask = nil
        self.dashboardViewModel.showToast("已恢复仅手动检查更新")
      }
      self.refreshMenu()
    }

    vm.onSaveUpdateManifestURL = { [weak self] raw in
      guard let self else { return nil }
      let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      do {
        if value.isEmpty {
          appDefaults.set("", forKey: "updateManifestURL")
          self.dashboardViewModel.updateManifestURL = ""
          self.dashboardViewModel.availableUpdateVersion = nil
          self.dashboardViewModel.updateStatusText = "网络更新已关闭"
        } else {
          _ = try AppUpdate.validatedHTTPSURL(value)
          appDefaults.set(value, forKey: "updateManifestURL")
          self.dashboardViewModel.updateManifestURL = value
          self.dashboardViewModel.updateStatusText = "更新清单地址已保存"
        }
        self.refreshMenu()
        return nil
      } catch {
        return error.localizedDescription
      }
    }

    vm.onCheckForUpdates = { [weak self] in
      guard let self else { return }
      let draft = self.dashboardViewModel.draftUpdateManifestURL.trimmingCharacters(in: .whitespacesAndNewlines)
      let saved = resolvedUpdateManifestURL()
      if !draft.isEmpty && draft != saved {
        if let err = self.dashboardViewModel.onSaveUpdateManifestURL?(draft) {
          self.dashboardViewModel.updateStatusText = "地址无效"
          self.dashboardViewModel.showToast(err)
          return
        }
      }
      self.checkForUpdates(nil)
    }
    vm.onCancelUpdate = { [weak self] in self?.cancelUpdate(nil) }
    vm.onRefreshDiagnostics = { [weak self] in
      guard let self else { return }
      self.dashboardViewModel.diagnosticsReport = self.buildDiagnosticsReport()
    }
    vm.onExportDiagnostics = { [weak self] in
      self?.exportDiagnosticsBundle()
    }
    vm.onOpenFeedbackURL = {
      if let url = URL(string: "https://github.com/ptspzy/linea-desktop-lite/issues") {
        NSWorkspace.shared.open(url)
      }
    }
    vm.onOpenLicenseURL = {
      if let url = URL(string: "https://github.com/ptspzy/linea-desktop-lite/blob/main/SECURITY.md") {
        NSWorkspace.shared.open(url)
      }
    }
  }

  private func syncDashboard() {
    let vm = dashboardViewModel
    vm.statusText = status
    vm.isRecording = (engine.isRecording && !isFinishing) || isStarting
    vm.isBusy = engine.isBusy || isStarting || isFinishing || isDelivering
    vm.isImportingModel = isImportingModel
    vm.latestTranscript = history.entries.first?.text
    vm.latestRawTranscript = history.entries.first?.rawText
    vm.latestAppName = history.entries.first?.appName
    vm.latestDuration = history.entries.first?.duration ?? 0
    vm.latestLLMApplied = history.entries.first?.llmApplied == true
    vm.lastPolishedAvailable = lastPolishedDelivery != nil
    vm.hasFailedRecordingToRetry = !engine.isBusy && !isStarting && !isFinishing && !isDelivering && engine.recovery.available() != nil
    vm.microphoneAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    vm.accessibilityAuthorized = AXIsProcessTrusted()
    vm.inputMonitoringAuthorized = CGPreflightListenEventAccess()

    vm.shortcutChoice = shortcutChoice
    vm.customShortcut = customShortcut
    vm.shortcutTitle = shortcutTitle
    vm.audioInputSelection = audioInputSelection
    vm.availableInputDevices = cachedInputDevices
    vm.audioCaptureMode = audioCaptureMode
    vm.liveTranscriptPreview = liveTranscriptPreview
    vm.livePreviewNearCursor = livePreviewNearCursor

    vm.selectedModelProfile = selectedModelProfile
    vm.installedModels = cachedInstalledModels
    vm.downloadSource = modelDownloadSource
    vm.asrServerWarm = isQwenServerRunning()

    vm.llmConfig = llmCorrectionConfig

    let activity7 = historyActivity(entries: history.entries, endingAt: Date(), days: 7, calendar: .current)
    vm.historyEntries = history.entries
    vm.historyRetention = history.retention
    vm.todayCount = activity7.last?.count ?? 0
    vm.todayCharacters = activity7.last?.characters ?? 0
    vm.weekCount = activity7.reduce(0) { $0 + $1.count }

    vm.personalVocabulary = personalVocabulary
    vm.useBuiltInTechLexicon = useBuiltInTechLexicon
    vm.workspaceName = workspaceURL?.lastPathComponent
    vm.workspacePath = workspaceURL?.path
    vm.workspaceTermCount = workspaceVocabulary.count + branchHotwords.count
    vm.quickPhrases = quickPhrases

    vm.recognitionLanguage = recognitionLanguage
    vm.modelIdlePolicy = modelIdlePolicy
    vm.punctuationStyle = punctuationStyle
    vm.removeFillerWords = removeFillerWords
    vm.cjkLatinSpacing = cjkLatinSpacing
    vm.launchAtLogin = SMAppService.mainApp.status == .enabled
    vm.checkUpdatesOnLaunch = checkUpdatesOnLaunch
    vm.updateManifestURL = resolvedUpdateManifestURL()
    vm.isCheckingUpdate = downloadTask != nil
  }

  private func switchToModelProfile(_ profile: QwenModelProfile) {
    guard canMutateModel else { return }
    reloadInstalledModelsCache()
    guard cachedInstalledModels[profile] != nil else { return }
    if selectedModelProfile != profile {
      selectedModelProfile = profile
      appDefaults.set(profile.rawValue, forKey: "selectedModelProfile")
      scheduleModelProfileWarmup(profile)
      status = "已切换为 \(profile.displayName)"
      dashboardViewModel.showToast("已切换至 \(profile.displayName)")
    } else {
      status = idleStatus
    }
    refreshMenu()
  }

  private func startModelDownload(artifact: QwenModelArtifact) {
    guard modelDownloadTask == nil, !isImportingModel, !dashboardViewModel.isReloadingASR else { return }
    let source = modelDownloadSource
    let downloadID = UUID()
    activeModelDownloadID = downloadID
    dashboardViewModel.downloadError = nil
    dashboardViewModel.activeDownload = ModelDownloadProgress(
      artifact: artifact,
      receivedBytes: ModelDownloader.partialDownloadBytes(for: artifact),
      totalBytes: Int64(artifact.size),
      bytesPerSecond: 0,
      stage: .connecting
    )
    status = "正在下载 \(artifact.profile.displayName)…"
    refreshMenu()

    modelDownloadTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          if self.activeModelDownloadID == downloadID {
            self.activeModelDownloadID = nil
          }
          self.modelDownloadTask = nil
          self.dashboardViewModel.activeDownload = nil
          self.dashboardViewModel.refreshPartialDownloadSizes()
          self.refreshMenu()
        }
      }
      do {
        let installed = try await ModelDownloader.downloadAndInstall(
          artifact: artifact,
          source: source
        ) { [weak self] progress in
          Task { @MainActor [weak self] in
            guard let self, self.activeModelDownloadID == downloadID else { return }
            self.dashboardViewModel.activeDownload = progress
            let pct = Int(progress.fractionCompleted * 100)
            switch progress.stage {
            case .connecting:
              self.status = "正在连接镜像下载 \(artifact.profile.shortLabel)…"
            case .downloading:
              self.status = "正在下载 \(artifact.profile.shortLabel) · \(pct)%"
            case .verifying:
              self.status = "正在校验 \(artifact.profile.shortLabel) SHA-256…"
            case .installing:
              self.status = "正在安装 \(artifact.profile.shortLabel)…"
            case .completed:
              self.status = "\(artifact.profile.displayName) 已就绪"
            }
            self.statusMenuItem.title = self.status
          }
        }
        guard let self else { return }
        self.reloadInstalledModelsCache()
        self.dashboardViewModel.downloadError = nil
        if self.isDictationActive {
          self.pendingActivatedProfile = installed.profile
          self.status = "\(installed.profile.displayName) 已下载，本次听写结束后自动切换"
          self.dashboardViewModel.showToast("\(installed.profile.displayName) 已下载，本次听写结束后自动切换")
        } else {
          self.selectedModelProfile = installed.profile
          appDefaults.set(installed.profile.rawValue, forKey: "selectedModelProfile")
          self.status = "\(installed.profile.displayName)（\(installed.artifact.variantLabel)）已安装并激活"
          self.dashboardViewModel.showToast("\(installed.profile.displayName) 下载完成并已激活")
          self.preparePermissions()
          self.scheduleModelProfileWarmup(installed.profile)
        }
      } catch is CancellationError {
        guard let self else { return }
        self.status = self.idleStatus
        self.dashboardViewModel.showToast("已取消下载，已缓存进度可随时断点续传")
      } catch {
        guard let self else { return }
        self.status = "模型下载失败"
        self.dashboardViewModel.downloadError = error.localizedDescription
      }
    }
  }

  private func cancelModelDownload() {
    modelDownloadTask?.cancel()
  }

  private func removeModelProfile(_ profile: QwenModelProfile) {
    guard canMutateModel else { return }
    guard profile != selectedModelProfile else { return }
    do {
      _ = try removeInstalledQwenModel(for: profile)
      reloadInstalledModelsCache()
      status = "已移除 \(profile.displayName)"
      dashboardViewModel.showToast("已移除 \(profile.displayName)")
    } catch {
      dashboardViewModel.downloadError = "移除模型失败：\(error.localizedDescription)"
    }
    refreshMenu()
  }

  private func reloadActiveASRModel() {
    guard canMutateModel, cachedInstalledModels[selectedModelProfile] != nil else { return }
    let profile = selectedModelProfile
    dashboardViewModel.isReloadingASR = true
    status = "正在重载 \(profile.displayName)…"
    syncDashboard()
    Task { @MainActor [weak self] in
      let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
        do {
          _ = try reloadQwen(profile: profile)
          return .success(())
        } catch {
          return .failure(error)
        }
      }.value
      guard let self else { return }
      self.dashboardViewModel.isReloadingASR = false
      switch result {
      case .success:
        self.status = self.idleStatus
        self.dashboardViewModel.showToast("\(profile.displayName) 引擎重载完成")
      case .failure(let error):
        self.status = "引擎重载失败"
        self.dashboardViewModel.downloadError = "重载失败：\(error.localizedDescription)"
      }
      self.refreshMenu()
    }
  }
}

#if !LINEA_UI_TEST
private func migrateLegacyUserDefaultsIfNeeded() {
  let migrationFlag = "didMigrateFromLegacyBundleID_v1"
  guard !UserDefaults.standard.bool(forKey: migrationFlag) else { return }
  let legacySuiteName = "io.github.linea.desktop-lite"
  guard Bundle.main.bundleIdentifier != legacySuiteName,
        let legacyDefaults = UserDefaults(suiteName: legacySuiteName) else {
    UserDefaults.standard.set(true, forKey: migrationFlag)
    return
  }
  let keysToMigrate = [
    "useBuiltInTechLexicon",
    "llmCorrectionConfig",
    "audioInputDeviceUID",
    "audioCaptureMode",
    "selectedModelProfile",
    "recognitionLanguage",
    "modelIdlePolicy",
    "punctuationStyle",
    "removeFillerWords",
    "cjkLatinSpacing",
    "liveTranscriptPreview",
    "livePreviewNearCursor",
    "pushToTalkShortcut",
    "customShortcut",
    "diagnosticsV2",
    "modelDownloadSource",
    "updateManifestURL",
    "checkUpdatesOnLaunch",
    "workspacePath",
  ]
  for key in keysToMigrate {
    if UserDefaults.standard.object(forKey: key) == nil,
       let value = legacyDefaults.object(forKey: key) {
      UserDefaults.standard.set(value, forKey: key)
    }
  }
  UserDefaults.standard.set(true, forKey: migrationFlag)
}
#endif

MainActor.assumeIsolated {
  if CommandLine.arguments.contains("--self-test-capture") {
    let requireLive = CommandLine.arguments.contains("--require-live-hardware")
      || ProcessInfo.processInfo.environment["LINEA_REQUIRE_LIVE_CAPTURE"] == "1"
    exit(runAppCaptureSelfTest(requireLiveHardware: requireLive))
  }
  #if !LINEA_UI_TEST
  let bundleID = Bundle.main.bundleIdentifier ?? "com.linea.lite"
  let reopenName = Notification.Name("com.linea.lite.reopen")
  if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .contains(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
    DistributedNotificationCenter.default().post(name: reopenName, object: nil)
    exit(0)
  }
  let instance: SingleInstance
  do {
    let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
      .appendingPathComponent("Linea Lite", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    instance = try SingleInstance(lockURL: directory.appendingPathComponent("instance.lock"))
  } catch let posix as POSIXError where posix.code == .EWOULDBLOCK {
    DistributedNotificationCenter.default().post(name: reopenName, object: nil)
    exit(0)
  } catch {
    NSLog("Linea Lite could not acquire its single-instance lock: %@", String(describing: error))
    exit(1)
  }
  defer { withExtendedLifetime(instance) {} }
  migrateLegacyUserDefaultsIfNeeded()
  #endif
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.run()
}
