import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
  private let viewModel: DashboardViewModel
  var onVisibilityChanged: ((Bool) -> Void)?
  var onBecameKey: (() -> Void)?

  init(viewModel: DashboardViewModel) {
    self.viewModel = viewModel
    let rootView = DashboardRootView(viewModel: viewModel)
      .frame(minWidth: 860, idealWidth: 1020, minHeight: 600, idealHeight: 720)
    let hosting = NSHostingController(rootView: rootView)
    hosting.sizingOptions = []

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1020, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Linea Lite"
    window.toolbarStyle = .unified
    window.minSize = NSSize(width: 860, height: 600)
    window.contentViewController = hosting
    window.setContentSize(NSSize(width: 1020, height: 720))
    window.center()
    window.isReleasedWhenClosed = false
    super.init(window: window)
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func open(tab: DashboardTab? = nil) {
    if let tab {
      viewModel.selectedTab = tab
    }
    NSApp.setActivationPolicy(.regular)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    onVisibilityChanged?(true)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    onBecameKey?()
  }

  func windowWillClose(_ notification: Notification) {
    onVisibilityChanged?(false)
    DispatchQueue.main.async {
      let hasVisibleStandardWindow = NSApp.windows.contains {
        $0.isVisible && $0.level == .normal && $0.canBecomeMain
      }
      if !hasVisibleStandardWindow {
        NSApp.setActivationPolicy(.accessory)
      }
    }
  }
}

// MARK: - Root Shell: Native macOS 26 NavigationSplitView (Real Liquid Glass Sidebar & Toolbar)

struct DashboardRootView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var viewModel: DashboardViewModel

  private var selectionBinding: Binding<DashboardTab?> {
    Binding(
      get: { viewModel.selectedTab },
      set: { if let next = $0 { viewModel.selectedTab = next } }
    )
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)

    NavigationSplitView {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          LineaLogoBadge(size: 20)
          Text(viewModel.teamName ?? "Linea Lite")
            .font(.system(size: 13.5, weight: .semibold))
            .tracking(-0.25)
            .foregroundColor(theme.text)
            .lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 10)

        List(selection: selectionBinding) {
          Section {
            ForEach(DashboardTab.primaryTabs) { tab in
              sidebarRow(tab: tab, theme: theme)
                .tag(tab)
            }
          }

          Section {
            sidebarRow(tab: .settings, theme: theme)
              .tag(DashboardTab.settings)
          }
        }
        .listStyle(.sidebar)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HStack(spacing: 7) {
          Circle()
            .fill(sidebarStatusColor(theme: theme))
            .frame(width: 6, height: 6)
          Text(sidebarStatusText)
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundColor(theme.muted)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text("v\(viewModel.appVersion)")
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundColor(theme.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
      }
      .navigationSplitViewColumnWidth(min: 196, ideal: 214, max: 236)
    } detail: {
      ZStack(alignment: .bottom) {
        theme.canvas.ignoresSafeArea()

        Group {
          switch viewModel.selectedTab {
          case .voiceInput:
            VoiceInputPageView(viewModel: viewModel)
          case .modelEngine:
            ModelEnginePageView(viewModel: viewModel)
          case .history:
            HistoryPageView(viewModel: viewModel)
          case .vocabulary:
            VocabularyPageView(viewModel: viewModel)
          case .prompts:
            PromptsPageView(viewModel: viewModel)
          case .settings:
            SettingsPageView(viewModel: viewModel)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if let toast = viewModel.toastMessage {
          LineaFloatingGlassCapsule {
            HStack(spacing: 7) {
              Circle()
                .fill(theme.success)
                .frame(width: 6, height: 6)
              Text(toast)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.text)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
          }
          .padding(.bottom, 18)
          .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
      }
      .navigationTitle(viewModel.selectedTab.title)
      .toolbar {
        contextualToolbarItems
      }
    }
    .navigationSplitViewStyle(.balanced)
    .foregroundColor(theme.text)
    .animation(.easeOut(duration: 0.16), value: viewModel.toastMessage)
  }

  @ViewBuilder
  private func sidebarRow(tab: DashboardTab, theme: LineaTheme) -> some View {
    let isSelected = viewModel.selectedTab == tab
    HStack(spacing: 8) {
      Label {
        Text(tab.title)
          .font(.system(size: 13, weight: isSelected ? .medium : .regular))
      } icon: {
        Image(systemName: sidebarSymbol(for: tab))
          .font(.system(size: 13.5, weight: .regular))
      }
      Spacer(minLength: 4)
      if tab == .history, viewModel.todayCount > 0 {
        Text("\(viewModel.todayCount)")
          .font(.system(size: 11, design: .monospaced))
          .foregroundColor(theme.muted)
      } else if tab == .modelEngine, let dl = viewModel.activeDownload {
        Text("\(Int(dl.fractionCompleted * 100))%")
          .font(.system(size: 11, design: .monospaced))
          .foregroundColor(theme.muted)
      } else if (tab == .modelEngine && !viewModel.hasActiveInstalledModel)
                  || (tab == .voiceInput && (!viewModel.microphoneAuthorized || !viewModel.accessibilityAuthorized || !viewModel.inputMonitoringAuthorized)) {
        Circle()
          .fill(theme.warning)
          .frame(width: 6, height: 6)
      } else if tab == .settings, viewModel.availableUpdateVersion != nil {
        Circle()
          .fill(theme.success)
          .frame(width: 6, height: 6)
      }
    }
  }

  private func sidebarSymbol(for tab: DashboardTab) -> String {
    switch tab {
    case .voiceInput: "mic"
    case .modelEngine: "cpu"
    case .history: "chart.bar"
    case .vocabulary: "book.closed"
    case .prompts: "text.quote"
    case .settings: "gearshape"
    }
  }

  @ToolbarContentBuilder
  private var contextualToolbarItems: some ToolbarContent {
    ToolbarItemGroup(placement: .automatic) {
      contextualAutomaticToolbarContent
    }
    if viewModel.selectedTab == .modelEngine {
      ToolbarItem(placement: .primaryAction) {
        reloadASRToolbarButton
      }
    }
  }

  @ViewBuilder
  private var contextualAutomaticToolbarContent: some View {
    switch viewModel.selectedTab {
    case .voiceInput:
      voiceInputToolbarButton
    case .modelEngine:
      importModelToolbarButton
    case .history:
      historyToolbarControls
    case .vocabulary:
      vocabularyToolbarButton
    case .prompts:
      promptsToolbarButton
    case .settings:
      settingsToolbarButton
    }
  }

  private var voiceInputToolbarButton: some View {
    Button {
      viewModel.selectedTab = .modelEngine
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "waveform")
          .font(.system(size: 11.5))
        Text(viewModel.hasActiveInstalledModel ? viewModel.selectedModelProfile.displayName : "未安装模型")
          .font(.system(size: 12))
      }
    }
    .help("切换本地语音模型")
  }

  private var importModelToolbarButton: some View {
    Button("本地导入…") {
      viewModel.onImportLocalModel?(nil)
    }
    .disabled(!viewModel.canModifyModel)
  }

  private var reloadASRToolbarButton: some View {
    Button {
      viewModel.onReloadASR?()
    } label: {
      if viewModel.isReloadingASR {
        ProgressView().controlSize(.small)
      } else {
        Label("重载引擎", systemImage: "arrow.clockwise")
      }
    }
    .disabled(!viewModel.canModifyModel || !viewModel.hasActiveInstalledModel)
    .help("重新加载当前语音模型")
  }

  @ViewBuilder
  private var historyToolbarControls: some View {
    Menu {
      ForEach(orderedRetentions, id: \.self) { retention in
        Button {
          viewModel.onSetHistoryRetention?(retention)
        } label: {
          if viewModel.historyRetention == retention {
            Label(retentionLabel(retention), systemImage: "checkmark")
          } else {
            Text(retentionLabel(retention))
          }
        }
      }
    } label: {
      Text(retentionLabel(viewModel.historyRetention))
        .font(.system(size: 12))
    }
    .help("历史保留策略")

    Button("清空") {
      viewModel.onClearHistory?()
    }
    .disabled(viewModel.historyEntries.isEmpty)
  }

  private var vocabularyToolbarButton: some View {
    Button("打开词库文件") {
      viewModel.onOpenPersonalVocabularyFile?()
    }
  }

  @ViewBuilder
  private var promptsToolbarButton: some View {
    if !viewModel.llmConfig.enabled {
      Button("前往开启润色") {
        viewModel.expandLLMConfig = true
        viewModel.selectedTab = .modelEngine
      }
    }
  }

  private var settingsToolbarButton: some View {
    Button(viewModel.isCheckingUpdate ? "取消检查" : "检查更新") {
      if viewModel.isCheckingUpdate {
        viewModel.onCancelUpdate?()
      } else {
        viewModel.onCheckForUpdates?()
      }
    }
  }

  private var orderedRetentions: [HistoryRetention] {
    [.never, .days7, .days30, .days90, .keep500]
  }

  private func retentionLabel(_ retention: HistoryRetention) -> String {
    switch retention {
    case .never: "不保存（无痕）"
    case .days7: "保留 7 天"
    case .days30: "保留 30 天"
    case .days90: "保留 90 天"
    case .keep500: "最多 500 条"
    }
  }

  private func sidebarStatusColor(theme: LineaTheme) -> Color {
    if viewModel.isRecording { return theme.danger }
    if viewModel.activeDownload != nil || viewModel.isImportingModel { return theme.warning }
    if !viewModel.hasActiveInstalledModel { return theme.warning }
    return theme.success
  }

  private var sidebarStatusText: String {
    if viewModel.isRecording { return "正在聆听" }
    if let dl = viewModel.activeDownload { return "下载中 \(Int(dl.fractionCompleted * 100))%" }
    if viewModel.isImportingModel { return "正在导入模型" }
    if !viewModel.hasActiveInstalledModel { return "待下载模型" }
    return "本地运行中"
  }
}
