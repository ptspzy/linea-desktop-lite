<div align="center">
  <img src="Design/AppIcon.png" alt="Linea Desktop Lite" width="96" height="96" />
  <h1>Linea Desktop Lite</h1>
  <p><strong>极简、本地优先的 macOS 语音输入工具 —— 多引擎离线识别、断点续传镜像下载与原生 macOS 26 水玻璃界面。</strong></p>

  <p>
    <a href="https://github.com/ptspzy/linea-desktop-lite/actions/workflows/ci.yml"><img src="https://github.com/ptspzy/linea-desktop-lite/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-1D1C1A?style=flat" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1D1C1A?style=flat" alt="Universal Binary" />
    <img src="https://img.shields.io/badge/Swift-6%20Strict-F05138?style=flat" alt="Swift 6" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-1D7A66?style=flat" alt="Apache-2.0 License" /></a>
  </p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="docs/ARCHITECTURE.md">架构文档</a> · <a href="SECURITY.md">安全说明</a> · <a href="CHANGELOG.md">更新日志</a>
  </p>
</div>

---

## 简介

**Linea Desktop Lite** 是一款纯原生 Swift（`AppKit` + `SwiftUI`）编写的 macOS 菜单栏语音输入工具。在任意应用轻按或长按全局快捷键即可说话，中英文混说、技术术语、Git 分支号与版本号都会在本地由内置 [CrispASR](https://github.com/CrispStrobe/CrispASR) + Metal 加速引擎识别，并干净地写入当前光标位置。

无账号、无遥测、无订阅、无强制云端服务，安装包本身也不捆绑动辄数 GB 的模型权重。

### 界面预览

<table>
  <tr>
    <td><img src="docs/screenshots/voice-input-light.png" alt="语音输入（浅色）" /></td>
    <td><img src="docs/screenshots/model-engine-light.png" alt="模型引擎（浅色）" /></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/history-insights-light.png" alt="历史与统计（浅色）" /></td>
    <td><img src="docs/screenshots/voice-input-dark.png" alt="语音输入（深色）" /></td>
  </tr>
</table>

---

## 核心特性

- **4 款本地 ASR 引擎并存切换**：内置支持 **SenseVoice-Small**、**Whisper-Large-v3-Turbo**、**Qwen3-ASR 0.6B**、**Qwen3-ASR 1.7B**，支持应用内一键下载、随时切换与在线热重载，同时支持离线 `.gguf`/`.bin` 文件本地导入。
- **高速镜像下载 + 断点续传 + SHA-256 强制校验**：内置 **国内加速镜像（HF-Mirror）**、**HuggingFace 官方源** 和 **团队自建 / 内网镜像源**（支持平铺目录或 `{repo}/{revision}/{filename}` URL 模板）。下载支持 HTTP `Range` 断点续传，落盘前强制校验精确字节数与 `SHA-256`。
- **团队一键分发（`team-config.json`）**：打包前放入 `Resources/team-config.json` 或部署至应用支持目录，即可为团队成员预置团队名称、内网模型镜像、默认推荐模型、手动更新源与 LLM 默认参数（不覆盖已有用户偏好）。
- **原生 macOS 26 Liquid Glass 水玻璃主控台**：在 macOS 26（Tahoe）上采用原生 `NavigationSplitView` 悬浮水玻璃侧栏、统一工具栏与交互式试录胶囊，内容区保持温润纸面编辑排版；macOS 13–25 自动回退至原生材质，关闭主窗口后静默常驻菜单栏。
- **低延迟收音与实时悬浮字幕**：支持切换麦克风（系统默认 / 优先内置麦克风以规避蓝牙 HFP 延迟 / 指定设备）、3 种收音模式（`近场聚焦 VPIO` / `仅近场门限` / `标准直录`）、双色实时悬浮字幕预览（可选跟随光标），失败录音本地加密暂存 10 分钟支持无损重试。
- **面向研发的高精度文本管线**：自动标点、0 ms 盘古中英文空格、口述版本号/分支号规范化（`dev/1.1`、`v1.2.3`）、连续序号自动分点、可视化个人词库与工作区词库（`.linea-vocabulary.json` + Git 分支热词）、双层拼音/拉丁音素匹配，以及 0 ms 快捷常用语展开（`quick-phrases.json`）。
- **可选 LLM 文本润色与语音改写（默认关闭）**：兼容本地 `Ollama`（推荐 `qwen2.5:3b`）、`LM Studio` 或任意 HTTPS OpenAI 兼容接口；API Key 仅存于 macOS 钥匙串，支持在主控台可视化自定义系统提示词与风格预设，超时自动静默回退本地原文，并支持一键「还原原文」。
- **安全上屏与本地统计**：原生 Apple 文本框优先走 Accessibility 直接写入（零剪贴板污染），其他应用采用瞬态 `Cmd+V` 并自动还原原剪贴板；自动跳过密码框；内置 16 周活跃日历与全文历史搜索。

---

## 支持的本地语音模型

模型权重按需下载到 `~/Library/Application Support/Linea Lite/models/`，永不打入 `.app` 或 `.dmg`。

| 引擎 | 支持量化 | 约占空间 | 后端 | 原生热词 | 适用场景 |
| --- | --- | --- | --- | --- | --- |
| **SenseVoice-Small** | `Q4_K` / `Q8_0` (`.gguf`) | 约 129 MiB | `sensevoice` | — | 极致轻快，老机型 / 低内存首选 |
| **Whisper-Large-v3-Turbo** | `Q5_0` / `Q8_0` (`.bin`) | 约 547 MiB | `whisper` | 提示词热词 | 多语种通用 + GPU 加速 |
| **Qwen3-ASR 0.6B** | `Q4_K` / `imatrix` / `Q8_0` (`.gguf`) | 约 638 MiB | `qwen3` | 支持 | 日常中英混说与研发术语均衡首选（推荐） |
| **Qwen3-ASR 1.7B** | `Q4_K` / `imatrix` / `Q5_K` / `Q8_0` (`.gguf`) | 约 1.50 GiB | `qwen3` | 支持 | 旗舰精度，复杂长句与专业术语最强 |

---

## 快速开始（源码构建）

系统要求：**macOS 13.0+**（Apple Silicon / Intel 均支持），构建依赖 Xcode Command Line Tools 与 `cmake`（`brew install cmake`）。

```bash
git clone https://github.com/ptspzy/linea-desktop-lite.git
cd linea-desktop-lite

# 1. 构建当前架构的 CrispASR 原生推理运行时（首次执行）
make runtime-$(uname -m)

# 2. 编译并启动 build/Linea Lite.app
make run
```

首次启动且本机未安装模型时，应用会自动打开 **模型引擎** 页面：

1. 选择镜像源（推荐国内用户使用 **国内加速镜像 HF-Mirror**，或切换 **团队镜像源** / **本地导入…**）；
2. 点击下载任意模型（自动断点续传 + `SHA-256` 校验）；
3. 按提示授权 **麦克风** 与 **辅助功能** 权限；
4. 在任意输入框轻按或长按 **Right Option**（支持自定义快捷键）即可开始听写。

---

## 团队内网分发（`team-config.json`）

将配置好的 `team-config.json` 放入 `Resources/` 后执行 `make package`（或直接部署到 `~/Library/Application Support/Linea Lite/team-config.json`），详见模板 [examples/team-config.example.json](examples/team-config.example.json)：

```json
{
  "teamName": "研发团队语音输入",
  "defaultMirror": "custom",
  "customMirrorBaseURL": "https://models.company.internal/linea-models/",
  "defaultModelProfile": "qwen3-asr-0.6b",
  "updateManifestURL": "https://releases.company.internal/linea/update.json",
  "defaultLLMBaseURL": "http://127.0.0.1:11434/v1",
  "defaultLLMModel": "qwen2.5:3b"
}
```

- 支持平铺静态文件目录（如 `http://192.168.1.10/linea-models/`）或含 `{repo}/{revision}/{filename}` 占位符的 URL 模板；
- `Info.plist` 已通过 `NSAllowsLocalNetworking` 放行局域网 / 内网 HTTP 镜像（公网地址仍强制 HTTPS）；
- `Resources/team-config.json` 已加入 `.gitignore`，防止误提交公司内部地址。

---

## 测试与打包

```bash
# 推荐改动后一键执行全量验证（lint + 覆盖率>=70% + 菜单/HUD + 真机收音 + 构建 + 冒烟 + 端到端）
make check

# 构建 Universal DMG（同时包含 arm64 与 x86_64，不含模型权重）
make runtimes
make package

# 使用公司 Developer ID 证书签名并提交 Apple 公证
make release \
  SIGN_IDENTITY="Developer ID Application: Company Name (TEAMID)" \
  NOTARY_PROFILE="linea-notary"
```

---

## 隐私、安全与开源协议

- 完整隐私边界、剪贴板保护、钥匙串与更新校验机制见 [SECURITY.md](SECURITY.md)。
- 代码模块结构见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，贡献规范见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 本项目基于 **Apache-2.0** 协议开源，第三方运行时与可选模型致谢见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
