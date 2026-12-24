import Foundation

private let punctuationSpacingExpression = try! NSRegularExpression(
  pattern: #"\s+([，。！？；：,!?;:])"#
)
private let connectorExpression = try! NSRegularExpression(
  pattern: #"(?<![，。！？；：,.!?;:])\s+(然后|但是|不过|所以|而且|同时|接着|因此)\s*"#
)
private let declaredListCountExpression = try! NSRegularExpression(
  pattern: #"([二两三四五六七八九十]|[2-9][0-9]*)\s*(?:种|个|项|点|条|类|份|组|步|方面|段)"#
)
private let inlineListMarkerExpression = try! NSRegularExpression(
  pattern: #"(?:^|[\s：:,，；;。.!！？?])([一二两三四五六七八九十]|[1-9][0-9]*)(?:[、.．)]?)\s*"#
)
private let spokenListMarkerExpression = try! NSRegularExpression(
  pattern: #"(?:^|[\s：:,，；;。.!！？?])(?:第([一二两三四五六七八九十]|[1-9][0-9]*)(?:[点项条步](?:是)?|(?![0-9零〇一二两三四五六七八九十百千万天年月季代名届次级层章节集册卷组轮版位个部批期行列页周类种段句场篇题件份套方遍回站]))|([一二两三四五六七八九十]|[1-9][0-9]*)点是)[，,。.!！？?：:；;、\s]*"#
)
private let compactThreeItemListExpression = try! NSRegularExpression(
  pattern: #"^(.*?有\s*(?:三|3)(?:种|个|项|点|条|类|份|组|步|方面|段)?)[：:.．]?\s*(?:一|1)[、.．)]?\s*(.+?)(?:二|2)[、.．)]?\s*(.+?)(?:三|3)[、.．)]?\s*(.+?)[。.!！？?]?$"#
)
private let numberedListMarkerExpression = try! NSRegularExpression(
  pattern: #"(?:^|[\s：:,，；;。!！？?])(?:([1-9][0-9]*(?:\.[1-9][0-9]*)+)(?:[.)．、])?(?:\s+|(?=\p{Han}))|([1-9][0-9]*)[.)．、]\s+)"#
)
private let paragraphCues = ["后续的话", "另外的话", "另一方面", "接下来", "另外", "最后"]
private let sentenceEndings: Set<Character> = ["。", "！", "？", ".", "!", "?"]
private let expressiveEndings: Set<Character> = ["？", "?", "！", "!"]
private let terminalPunctuation: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", ",", ".", "!", "?", ";", ":"]
private let strippableSingleSentencePunctuation: Set<Character> = ["，", "。", "；", "：", "、", ",", ".", ";", ":"]
private let listTrimCharacters = CharacterSet.whitespacesAndNewlines.union(
  CharacterSet(charactersIn: "，,；;。.!！？?：:、")
)
private let listItemTrimCharacters = listTrimCharacters.subtracting(CharacterSet(charactersIn: "."))
private let questionCues = ["吗", "么", "呢", "为什么", "怎么样", "怎么办", "是什么", "有什么区别", "有什么不同"]
private let spokenNumberTimePrefixes = [
  "上午", "下午", "晚上", "凌晨", "中午", "早上", "早晨", "傍晚",
  "今天", "明天", "后天", "今晚", "明晚", "明早", "大概", "定在",
  "周一", "周二", "周三", "周四", "周五", "周六", "周日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期天",
]
private let spokenNumberTimeSuffixes = [
  "刻", "分", "秒", "钟", "半", "整", "左右", "前后",
  "出发", "见", "开会", "开始", "结束", "集合", "到", "上线", "发版",
]
private let statusCodeInitials: Set<Character> = ["一", "二", "三", "四", "五"]
private let statusCodeSuffixes = ["错误", "报错", "状态码", "异常"]
private let durationSuffixes = ["秒", "毫秒"]
private let spokenNumberIdioms: Set<String> = ["七七八八", "三三两两", "三三五五"]
private let exampleContextNames: Set<String> = ["比如说", "比如", "例如"]
private let spokenDevAliases: Set<String> = ["戴夫", "德夫", "迪夫"]
private let terminalAppNames: Set<String> = [
  "terminal", "终端", "iterm", "iterm2", "warp", "alacritty", "kitty", "wezterm", "ghostty", "hyper", "tabby", "rio",
]
private let terminalBundleIdentifiers: Set<String> = [
  "com.apple.terminal",
  "com.googlecode.iterm2",
  "dev.warp.warp-stable",
  "dev.warp.warp-preview",
  "com.mitchellh.ghostty",
  "org.alacritty",
  "io.alacritty",
  "net.kovidgoyal.kitty",
  "com.github.wez.wezterm",
  "co.zeit.hyper",
  "org.tabby",
  "com.raphaelamorim.rio",
]
private let codeEditorAppNamesSet: Set<String> = [
  "cursor", "code", "visual studio code", "xcode", "zed", "windsurf", "antigravity",
  "t3 code", "intellij idea", "webstorm", "goland", "pycharm", "android studio",
  "sublime text", "nova", "fleet",
]
private let codeEditorBundleIdentifiers: Set<String> = [
  "com.todesktop.230313mzl4w4u92", // Cursor
  "com.microsoft.vscode",
  "com.microsoft.vscodeinsiders",
  "com.apple.dt.xcode",
  "dev.zed.zed",
  "com.exafunction.windsurf",
  "com.jetbrains.intellij",
  "com.jetbrains.intellij.ce",
  "com.jetbrains.webstorm",
  "com.jetbrains.goland",
  "com.jetbrains.pycharm",
  "com.google.android.studio",
  "com.sublimetext.4",
  "com.panic.nova",
]
private let chatAppNamesSet: Set<String> = [
  "wechat", "微信", "feishu", "飞书", "lark", "slack", "discord", "messages", "信息",
  "telegram", "dingtalk", "钉钉", "qq", "whatsapp", "wecom", "企业微信",
]
private let chatBundleIdentifiers: Set<String> = [
  "com.tencent.xinwechat",
  "com.electron.lark",
  "com.bytedance.feishu",
  "com.tinyspeck.slackmacgap",
  "com.hnc.discord",
  "com.apple.mobilesms",
  "ru.keepcoder.telegram",
  "com.alibaba.dingtalkmac",
  "com.tencent.qq",
  "net.whatsapp.whatsapp",
  "com.tencent.weworkmac",
]
private let bareChineseNumeralCompounds: Set<String> = [
  "一起", "一直", "一般", "一下", "一样", "一定", "一些", "一个", "一次", "一点", "一套", "一种",
  "二次", "二维", "二手", "二级", "二线", "二话", "二楼",
  "三方", "三天", "三角", "三次", "三个", "三点", "三年", "三楼", "三线",
]
private let spokenNumberBoundaryChars: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", ",", ".", "!", "?", ";", ":", "（", "）"]
private let cueBoundaryChars: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
private let chineseNumbers = [
  "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
  "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
]
private let measurementUnitInitials: Set<Character> = [
  "米", "厘", "元", "斤", "克", "秒", "分", "时", "年", "月", "日", "岁", "层", "楼", "度",
]

@inline(__always)
private func isCleanedWhitespace(_ ch: Character) -> Bool {
  ch.isWhitespace || ch == "\u{200B}"
}

func cleanedTranscript(_ value: String) -> String {
  guard !value.isEmpty else { return "" }
  var needsWork = false
  var prevWasSpace = true
  for ch in value {
    if ch == " " {
      if prevWasSpace { needsWork = true; break }
      prevWasSpace = true
    } else if isCleanedWhitespace(ch) {
      needsWork = true
      break
    } else {
      prevWasSpace = false
    }
  }
  if !needsWork && !prevWasSpace { return value }
  return value.split(whereSeparator: isCleanedWhitespace).joined(separator: " ")
}

enum PunctuationStyle: String, CaseIterable, Codable, Sendable {
  case smart
  case spaceOnPause
  case none

  var title: String {
    switch self {
    case .smart: "智能标点（去停顿碎标点）"
    case .spaceOnPause: "停顿转空格（无逗号句号）"
    case .none: "无标点（保留技术符号）"
    }
  }

  var shortTitle: String {
    switch self {
    case .smart: "智能标点"
    case .spaceOnPause: "停顿转空格"
    case .none: "无标点"
    }
  }

  var caption: String {
    switch self {
    case .smart: "保留语义断句与问号，自动消除口语停顿产生的多余逗号和句号"
    case .spaceOnPause: "用空格替代中文逗号、句号和分号，保留问号/感叹号与代码/版本号/小数"
    case .none: "去除日常标点，仅保留英文空格与代码、版本号、路径、小数"
    }
  }
}

private let hesitationPeriodExpression = try! NSRegularExpression(
  pattern: #"(?:把|给|被|让|向|从|对|跟|和|与|的|地|得|在|将|因为|所以|但是|不过|如果|虽然|而且|或者|其实|另外|其中|觉得|认为|我想|我要|我把|需要|应该|可以|就是说|就是)(。)\s*(?=[\p{Han}A-Za-z0-9])"#
)
private let hesitationCommaExpression = try! NSRegularExpression(
  pattern: #"(?:^|[\p{Han}A-Za-z0-9\s])(?:把|给|被|让|向|从|对|跟|和|与|的|地|得|将)(，)\s*(?=[\p{Han}A-Za-z0-9])"#
)
private let protectedNumberTokenExpression = try! NSRegularExpression(
  pattern: #"(?<![A-Za-z0-9_])(?:v?\d+(?:\.\d+)+|\d{1,3}(?:,\d{3})+)(?![A-Za-z0-9_])"#
)
private let lineListPrefixExpression = try! NSRegularExpression(
  pattern: #"(?:^|\n)[ \t]*\d+\.[ \t]+"#
)

func smoothedPausePunctuation(_ text: String) -> String {
  guard !text.isEmpty, !text.contains("```"),
        text.contains("。") || text.contains("，") else {
    return text
  }
  var result = text
  if result.contains("。") {
    let matches = unquotedMatches(hesitationPeriodExpression, in: result)
    for match in matches.reversed() {
      guard let pRange = Range(match.range(at: 1), in: result) else { continue }
      result.replaceSubrange(pRange, with: "")
    }
  }
  if result.contains("，") {
    let matches = unquotedMatches(hesitationCommaExpression, in: result)
    for match in matches.reversed() {
      guard let cRange = Range(match.range(at: 1), in: result) else { continue }
      result.replaceSubrange(cRange, with: "")
    }
  }
  return result
}

private func trimmedPathProtectedEnd(in slice: Substring, defaultEnd: String.Index) -> String.Index {
  guard !slice.contains("://") && !slice.contains("?"),
        let lastSlash = slice.lastIndex(where: { $0 == "/" || $0 == "\\" }) else {
    return defaultEnd
  }
  let segment = slice[slice.index(after: lastSlash)...]
  // If the final path segment has an ASCII file extension (e.g. "main.swift和3.14", "a一b.swift和foo",
  // "README.md文档"), trim trailing Chinese prose starting right after the extension.
  var search = segment.startIndex
  while let dot = segment[search...].firstIndex(of: ".") {
    let afterDot = segment.index(after: dot)
    if afterDot < segment.endIndex,
       let ch = segment[afterDot].asciiValue,
       (65...90).contains(ch) || (97...122).contains(ch) {
      let extTail = segment[afterDot...]
      if let firstHan = extTail.firstIndex(where: { $0.unicodeScalars.contains(where: isHanScalar) }) {
        return firstHan
      }
      return defaultEnd
    }
    search = afterDot
  }
  // Otherwise, for ASCII slash tokens without an extension (e.g. "CI/CD流程", "feature/login分支"),
  // trim trailing Chinese prose while preserving genuine CJK path segments ("docs/中文", "feature/优化1").
  if let first = segment.first, first.isASCII,
     let firstHan = segment.firstIndex(where: { $0.unicodeScalars.contains(where: isHanScalar) }) {
    return firstHan
  }
  return defaultEnd
}

func applyPunctuationStyle(
  _ text: String,
  style: PunctuationStyle,
  cjkLatinSpacing: Bool = false
) -> String {
  guard !text.isEmpty, !text.contains("```") else { return text }
  guard style != .smart else {
    let smoothed = smoothedPausePunctuation(text)
    return cjkLatinSpacing ? formattedCJKSpacing(smoothed) : smoothed
  }

  var protected: [Range<String.Index>] = []
  let fullNSRange = NSRange(text.startIndex..., in: text)
  if containsQuoteOpener(text) {
    for match in quotedNumberExpression.matches(in: text, range: fullNSRange) {
      if let r = Range(match.range, in: text) { protected.append(r) }
    }
  }
  if text.utf8.contains(0x2F) || text.utf8.contains(0x5C) {
    for match in cjkSpacingProtectedPathExpression.matches(in: text, range: fullNSRange) {
      guard let rawRange = Range(match.range, in: text) else { continue }
      let end = trimmedPathProtectedEnd(in: text[rawRange], defaultEnd: rawRange.upperBound)
      if rawRange.lowerBound < end { protected.append(rawRange.lowerBound..<end) }
    }
  }
  for match in protectedNumberTokenExpression.matches(in: text, range: fullNSRange) {
    if let r = Range(match.range, in: text) { protected.append(r) }
  }
  for match in lineListPrefixExpression.matches(in: text, range: fullNSRange) {
    if let r = Range(match.range, in: text) { protected.append(r) }
  }

  func isProtected(_ idx: String.Index) -> Bool {
    protected.contains { idx >= $0.lowerBound && idx < $0.upperBound }
  }

  let pauseCJKSymbols: Set<Character> = ["，", "。", "；", "、"]
  let allCJKSymbols: Set<Character> = ["，", "。", "；", "、", "：", "？", "！"]

  var output = ""
  output.reserveCapacity(text.count)
  var index = text.startIndex
  while index < text.endIndex {
    let ch = text[index]
    let next = text.index(after: index)
    if isProtected(index) {
      output.append(ch)
      index = next
      continue
    }
    switch style {
    case .smart:
      output.append(ch)
    case .spaceOnPause:
      let isProsePeriod = ch == "." && isSentenceEnding(in: text, at: index)
      if pauseCJKSymbols.contains(ch) || ch == "," || ch == ";" || isProsePeriod {
        if let last = output.last, last != " ", last != "\n" {
          output.append(" ")
        }
      } else {
        output.append(ch)
      }
    case .none:
      let isProsePeriod = ch == "." && isSentenceEnding(in: text, at: index)
      if allCJKSymbols.contains(ch) || ch == "," || ch == ";" || ch == "?" || ch == "!" || isProsePeriod {
        // Keep word separation when removing punctuation between two ASCII words.
        let prevIsASCIIWord = output.last?.unicodeScalars.last.map { isASCIIAlnumScalar($0.value) } == true
        let nextIsASCIIWord = next < text.endIndex
          && (text[next].unicodeScalars.first.map { isASCIIAlnumScalar($0.value) } == true)
        if prevIsASCIIWord && nextIsASCIIWord {
          output.append(" ")
        }
      } else {
        output.append(ch)
      }
    }
    index = next
  }

  let normalizedLines = output
    .components(separatedBy: "\n")
    .map { line -> String in
      var collapsed = ""
      collapsed.reserveCapacity(line.count)
      var prevSpace = true
      for ch in line {
        if ch == " " || ch == "\t" {
          if !prevSpace {
            collapsed.append(" ")
            prevSpace = true
          }
        } else {
          collapsed.append(ch)
          prevSpace = false
        }
      }
      if collapsed.last == " " { collapsed.removeLast() }
      return collapsed
    }
    .joined(separator: "\n")
    .trimmingCharacters(in: .whitespacesAndNewlines)

  return cjkLatinSpacing ? formattedCJKSpacing(normalizedLines) : normalizedLines
}

func formattedTranscript(
  _ value: String,
  paragraphBreaks: Bool = true,
  removeFillerWords: Bool = false,
  cjkLatinSpacing: Bool = false,
  punctuationStyle: PunctuationStyle = .smart
) -> String {
  autoreleasepool {
    let base = formattedTranscriptBody(
      value,
      paragraphBreaks: paragraphBreaks,
      removeFillerWords: removeFillerWords,
      punctuationStyle: punctuationStyle
    )
    return applyPunctuationStyle(base, style: punctuationStyle, cjkLatinSpacing: cjkLatinSpacing)
  }
}

private func formattedTranscriptBody(
  _ value: String,
  paragraphBreaks: Bool,
  removeFillerWords: Bool,
  punctuationStyle: PunctuationStyle
) -> String {
  // Preformatted code is literal, including indentation and line breaks.
  if value.contains("```") {
    return paragraphBreaks ? value.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedTranscript(value)
  }
  let defillered = removeFillerWords ? strippedStandaloneFillerWordsBody(value) : value
  let smoothed = smoothedPausePunctuation(defillered)
  let rawTrimmed = smoothed.trimmingCharacters(in: .whitespacesAndNewlines)
  let preserveExpressiveEnding = rawTrimmed.last.map(expressiveEndings.contains) ?? false
  let value = normalizedDeveloperIdentifiers(smoothed)
  let structured = paragraphBreaks ? expandedLayoutCommands(value) : value
  let cleaned = normalizedPunctuationSpacing(cleanedTranscript(value))
  guard !cleaned.isEmpty else { return "" }
  let paragraphs: [String]
  if structured == value, !structured.utf8.contains(0x0A), !structured.utf8.contains(0x0D) {
    paragraphs = [cleaned]
  } else {
    let normalizedNewlines = structured.utf8.contains(0x0D)
      ? structured.replacingOccurrences(of: "\r\n", with: "\n")
      : structured
    paragraphs = normalizedNewlines
      .components(separatedBy: "\n\n")
      .map { paragraph in
        paragraph.components(separatedBy: "\n")
          .map { normalizedPunctuationSpacing(cleanedTranscript($0)) }
          .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      }
      .filter { !$0.isEmpty }
  }
  let checkedSingleParagraph = paragraphBreaks && paragraphs.count == 1
  if checkedSingleParagraph, let list = formattedExplicitList(paragraphs[0]) {
    return normalizedSpokenNumbers(list)
  }

  let sections = (paragraphBreaks ? paragraphs : [cleaned]).flatMap(strongParagraphSections)
  let formatted = sections
    .map { section in
      if paragraphBreaks,
         !(checkedSingleParagraph && sections.count == 1),
         let list = formattedExplicitList(section) {
        return list
      }
      if punctuationStyle == .smart {
        return section.components(separatedBy: "\n").map(formatSentenceSequence).joined(separator: "\n")
      }
      return section.components(separatedBy: "\n").map(cleanedTranscript).joined(separator: "\n")
    }
    .joined(separator: paragraphBreaks && sections.count > 1 ? "\n\n" : "")
  let result = paragraphBreaks ? groupedLongParagraphs(formatted) : formatted
  return normalizedSpokenNumbers(
    withoutSingleSentenceTerminalPunctuation(result, preserveExpressiveEnding: preserveExpressiveEnding)
  )
}

private let layoutCommandExpression = try! NSRegularExpression(
  pattern: #"(?:^|(?<=[\s，,。.!！？?；;：:]))(另起一段|换一段|新段落|下一段|换段|另起一行|换行)(?=$|[\s，,。.!！？?；;：:])[ \t，,。.!！？?；;：:]*"#
)

private func expandedLayoutCommands(_ text: String) -> String {
  guard text.contains("段") || text.contains("行") else { return text }
  let matches = unquotedMatches(layoutCommandExpression, in: text)
  guard !matches.isEmpty else { return text }
  let nsText = text as NSString
  var result = text
  var appliedAny = false
  for match in matches.reversed() {
    let command = nsText.substring(with: match.range(at: 1))
    // Avoid treating natural clause-initial prose like "下一段，是重点" or standalone "换行" as layout breaks.
    if match.range.location == 0 && (command == "下一段" || command == "换行" || command == "换段") {
      continue
    }
    result = (result as NSString).replacingCharacters(
      in: match.range, with: command.hasSuffix("行") ? "\n" : "\n\n"
    )
    appliedAny = true
  }
  guard appliedAny else { return text }
  let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
  return trimmed.isEmpty ? text : result
}

private let spokenNumberExpression = try! NSRegularExpression(
  pattern: #"(?:负?百分之)?[负零〇一二两三四五六七八九十百千万亿点]+"#
)
private let spokenNumberContextExpression = try! NSRegularExpression(
  pattern: #"(版本号?|端口号?|行号|数值|数字|小数|圆周率|阈值|百分比|等于|设置为|设为|改为|改成|比如说|比如|例如|(?:参数|值|系数|常量)(?:为|是))(?:设置为|设为|改为|改成|为|是)?[\s：:]*$"#
)
private let quotedNumberExpression = try! NSRegularExpression(
  pattern: #"`[^`]*(?:`|$)|"(?:\\.|[^"\\])*(?:"|$)|(?<![A-Za-z0-9])'(?:\\.|[^'\\])*'(?![A-Za-z0-9])|“[^”]*(?:”|$)|‘[^’]*(?:’|$)|「[^」]*(?:」|$)"#
)
private let technicalNumberExpression = try! NSRegularExpression(
  pattern: #"""
    (?<![^\n，。！？；,!?;])[^\n，。！？；,!?;]*
      (?:[-=+*/%<>{}()\[\]]|\b(?:let|var|const|func|class|struct|enum|def|return|case|import|from|if|for|while|switch|echo|export)\s)
      [^\n，。！？；,!?;]*
    |(?<![^\s，。！？；：、,!?;:])[^\s，。！？；：、,!?;:]*
      (?:[A-Za-z0-9_/@\\-]|\.(?=[^\s，。！？；：、,!?;:]))[^\s，。！？；：、,!?;:]*
    """#,
  options: .allowCommentsAndWhitespace
)
private let spokenDigits: [Character: String] = [
  "零": "0", "〇": "0", "一": "1", "二": "2", "两": "2", "三": "3", "四": "4",
  "五": "5", "六": "6", "七": "7", "八": "8", "九": "9",
]
private let developerIdentifierExpression = try! NSRegularExpression(
  pattern: #"""
    (?<![A-Za-z0-9_./\\-])(?:
      ((?i:dev|develop|release|hotfix|feature|bugfix|d[.．\h]+e[.．\h]+v[.．]?)|戴夫|德夫|迪夫)
      \h*([/／]|正?斜杠|(?i:slash))?\h*
      ([0-9零〇一二两三四五六七八九十百千]+(?:\h*(?:点|[.．])\h*[0-9零〇一二两三四五六七八九十百千]+)+)
      |([vV])([0-9零〇一二两三四五六七八九十百千]+(?:\h*(?:点|[.．])\h*[0-9零〇一二两三四五六七八九十百千]+)+)
    )(?![A-Za-z0-9_./\\点零〇一二两三四五六七八九十百千-])
    """#,
  options: .allowCommentsAndWhitespace
)

private let standaloneClauseFillerExpression = try! NSRegularExpression(
  pattern: #"(?:^|(?<=[，,。.!！？?；;：:\s]))(?:[嗯呃额]+(?:那个)?|那个就是说|就是说|其实的话|然后就是|(?i:um|uh))[，,、\s]+"#
)
private let trailingClauseFillerExpression = try! NSRegularExpression(
  pattern: #"[，,、\s]+[嗯呃额]+(?=[。.!！？?；;]|$)"#
)

// Conservatively remove standalone hesitation markers ("嗯，", "呃，", "那个就是说，", "um, ") outside quotes
// without ever blanking an entire short acknowledgement such as "嗯。" or stripping meaningful "那个，" / "唉，".
func strippedStandaloneFillerWords(_ text: String) -> String {
  autoreleasepool {
    strippedStandaloneFillerWordsBody(text)
  }
}

private func containsFillerScalar(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x55EF, 0x5443, 0x989D, // 嗯, 呃, 额
         0x90A3, 0x5C31, 0x5176, 0x7136, // 那, 就, 其, 然
         0x55, 0x75: // U, u (um, uh)
      return true
    default:
      continue
    }
  }
  return false
}

private func strippedStandaloneFillerWordsBody(_ text: String) -> String {
  guard containsFillerScalar(text) else { return text }
  var result = text
  for regex in [standaloneClauseFillerExpression, trailingClauseFillerExpression] {
    for match in unquotedMatches(regex, in: result).reversed() {
      result = (result as NSString).replacingCharacters(in: match.range, with: "")
    }
  }
  let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty,
        trimmed.contains(where: { !terminalPunctuation.contains($0) && !$0.isWhitespace }) else {
    return text
  }
  return result
}

private let priorityLevelExpression = try! NSRegularExpression(
  pattern: #"(?<![A-Za-z0-9_])([Pp])\h*([零〇一二三四五])(?![零〇一二两三四五六七八九十百千万亿点张下个次遍图完好边起直])"#
)

private func containsDeveloperDotOrDian(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x2E, 0xFF0E, 0x70B9: // '.', '．', '点'
      return true
    default:
      continue
    }
  }
  return false
}

private func hasLeadingHorizontalWhitespaceThenBranch(_ text: Substring) -> Bool {
  var idx = text.startIndex
  while idx < text.endIndex {
    let ch = text[idx]
    if ch.isWhitespace && !ch.isNewline {
      idx = text.index(after: idx)
    } else {
      break
    }
  }
  return text[idx...].hasPrefix("分支")
}

private func normalizedDeveloperIdentifiers(_ text: String) -> String {
  var result = text
  if containsDeveloperDotOrDian(text) {
    let matches = unquotedMatches(developerIdentifierExpression, in: text)
    if !matches.isEmpty {
      let nsText = text as NSString
      for match in matches.reversed() {
        let isBranch = match.range(at: 1).location != NSNotFound
        let inferredBranch = isBranch && match.range(at: 2).location == NSNotFound
        let prefix = nsText.substring(with: match.range(at: isBranch ? 1 : 4))
        let version = nsText.substring(with: match.range(at: isBranch ? 3 : 5))
        let spelledDev = prefix.contains { $0.isWhitespace || $0 == "." || $0 == "．" }
        let standaloneSpokenDev = prefix.lowercased() == "dev"
          && version.unicodeScalars.contains { $0.properties.isIdeographic }
          && nsText.replacingCharacters(in: match.range, with: "")
            .trimmingCharacters(in: listTrimCharacters).isEmpty
        if inferredBranch && !spelledDev && !standaloneSpokenDev {
          guard let matchRange = Range(match.range, in: text),
                hasLeadingHorizontalWhitespaceThenBranch(text[matchRange.upperBound...]) else { continue }
        }
        let raw = version
          .replacingOccurrences(of: "．", with: "点").replacingOccurrences(of: ".", with: "点")
          .filter { !$0.isWhitespace }
        let parts = raw.split(separator: "点", omittingEmptySubsequences: false)
        let numbers = parts.compactMap(spokenInteger)
        guard numbers.count == parts.count else { continue }
        let original = nsText.substring(with: match.range)
        let hasIdeograph = original.unicodeScalars.contains { $0.properties.isIdeographic }
        let spokenBranch = isBranch && hasIdeograph
        let name: String
        if spokenDevAliases.contains(prefix) || spelledDev {
          name = "dev"
        } else if !isBranch && hasIdeograph {
          // Spoken Chinese versions such as "V二点三点零" normalize to lowercase "v2.3.0"; literal "V2.3.0" stays as-is.
          name = prefix.lowercased()
        } else if inferredBranch || (spokenBranch && prefix == prefix.capitalized) {
          name = prefix.lowercased()
        } else {
          name = prefix
        }
        // Spelled DEV and standalone spoken DEV versions also imply a branch, not arbitrary paths.
        let replacement = name + (isBranch ? "/" : "") + numbers.joined(separator: ".")
        result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
      }
    }
  }
  if result.utf8.contains(0x50) || result.utf8.contains(0x70) {
    let priorityMatches = unquotedMatches(priorityLevelExpression, in: result)
    if !priorityMatches.isEmpty {
      for match in priorityMatches.reversed() {
        let digitChar = (result as NSString).substring(with: match.range(at: 2)).first
        guard let digitChar, let digit = spokenDigits[digitChar] else { continue }
        result = (result as NSString).replacingCharacters(in: match.range, with: "P" + digit)
      }
    }
  }
  return result
}

private final class SpokenIntegerParser: @unchecked Sendable {
  private let lock = NSLock()
  private let formatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.numberStyle = .spellOut
    return formatter
  }()

  func parse(_ text: Substring) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard let number = formatter.number(from: String(text)),
          number.compare(0) != .orderedAscending,
          number.compare(999_999_999_999_999) != .orderedDescending,
          let spelling = formatter.string(from: number) else { return nil }
    let normalized = text.replacingOccurrences(of: "两", with: "二").replacingOccurrences(of: "〇", with: "零")
    // Reject partial parses and ambiguous shorthand such as 一百二 (Foundation reads it as 102).
    guard spelling.replacingOccurrences(of: "〇", with: "零") == normalized else { return nil }
    return number.stringValue
  }
}

private let spokenIntegerParser = SpokenIntegerParser()

private func containsSpokenNumberScalar(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x8D1F, 0x96F6, 0x3007, 0x4E00, 0x4E8C, 0x4E24, 0x4E09, 0x56DB,
         0x4E94, 0x516D, 0x4E03, 0x516B, 0x4E5D, 0x5341, 0x767E, 0x5343,
         0x4E07, 0x4EBF, 0x70B9:
      return true
    default:
      continue
    }
  }
  return false
}

private func normalizedSpokenNumbers(_ text: String) -> String {
  guard containsSpokenNumberScalar(text) else { return text }
  let fullRange = NSRange(text.startIndex..., in: text)
  let matches = spokenNumberExpression.matches(in: text, range: fullRange)
  guard !matches.isEmpty else { return text }
  var protected = technicalNumberExpression.matches(in: text, range: fullRange).map(\.range)
  if containsQuoteOpener(text) {
    protected += quotedNumberExpression.matches(in: text, range: fullRange).map(\.range)
  }
  protected.sort { $0.location < $1.location }
  var protectedIndex = 0
  var cursor = text.startIndex
  var output = ""
  for match in matches {
    while protectedIndex < protected.count, NSMaxRange(protected[protectedIndex]) <= match.range.location {
      protectedIndex += 1
    }
    if protectedIndex < protected.count,
       NSIntersectionRange(protected[protectedIndex], match.range).length > 0 { continue }
    guard let range = Range(match.range, in: text) else { continue }
    let token = String(text[range])
    let before = String(text[..<range.lowerBound].suffix(48))
    let after = text[range.upperBound...]
    let context = spokenNumberContextExpression.firstMatch(
      in: before, range: NSRange(before.startIndex..., in: before)
    )
    let contextName = context.flatMap { Range($0.range(at: 1), in: before) }
      .map { String(before[$0]) }
    let version = contextName?.hasPrefix("版本") ?? false
    let standalone = spokenNumberBoundary(before.last) && spokenNumberBoundary(after.first)
    let lineNumber = before.hasSuffix("第") && after.hasPrefix("行")
      && !token.contains("点") && !token.contains("负")
      && (spokenNumberBoundary(after.dropFirst().first) || after.hasPrefix("行的") || after.hasPrefix("行报错"))
    let percentage = token.hasPrefix("百分之") || token.hasPrefix("负百分之")
    let statusCode = !token.contains("点") && !token.contains("负") && token.count == 3
      && token.allSatisfy({ spokenDigits[$0] != nil })
      && token.first.map(statusCodeInitials.contains) == true
      && statusCodeSuffixes.contains(where: after.hasPrefix)
    let durationDecimal = token.contains("点") && context != nil
      && durationSuffixes.contains(where: after.hasPrefix)
    guard standalone || lineNumber || statusCode || durationDecimal
      || ((context != nil || percentage) && (spokenNumberBoundary(after.first)
        || after.hasPrefix("的") || after.hasPrefix("这样的"))) else { continue }
    if (context == nil || exampleContextNames.contains(contextName ?? "")),
       spokenNumberIdioms.contains(token) { continue }
    if token.contains("点"), !version, !durationDecimal {
      let previous = before.trimmingCharacters(in: listTrimCharacters)
      let following = after.prefix(10).trimmingCharacters(in: listTrimCharacters)
      if spokenNumberTimePrefixes.contains(where: previous.hasSuffix)
        || spokenNumberTimeSuffixes.contains(where: following.hasPrefix) { continue }
    }
    guard let number = spokenNumber(token, version: version) else { continue }
    output += text[cursor..<range.lowerBound] + number
    cursor = range.upperBound
  }
  guard cursor != text.startIndex else { return text }
  output += text[cursor...]
  return output
}

private func spokenNumberBoundary(_ character: Character?) -> Bool {
  guard let character else { return true }
  return character.isWhitespace || spokenNumberBoundaryChars.contains(character)
}

private func spokenNumber(_ token: String, version: Bool) -> String? {
  var body = token[...]
  var negative = body.hasPrefix("负")
  if negative { body.removeFirst() }
  let percentage = body.hasPrefix("百分之")
  if percentage {
    body = body.dropFirst(3)
    if !negative, body.hasPrefix("负") {
      negative = true
      body.removeFirst()
    }
  }
  let parts = body.split(separator: "点", omittingEmptySubsequences: false)
  guard let first = parts.first, let integer = spokenInteger(first) else { return nil }
  var number = integer
  if version {
    guard !negative, !percentage else { return nil }
    for part in parts.dropFirst() {
      guard let component = spokenInteger(part) else { return nil }
      number += "." + component
    }
  } else if parts.count > 1 {
    guard parts.count == 2, !parts[1].isEmpty else { return nil }
    // Fractional digits stay strings, including leading/trailing zeros and arbitrarily long decimals.
    let fraction = parts[1].compactMap { spokenDigits[$0] }
    guard fraction.count == parts[1].count, !parts[1].contains("两") else { return nil }
    number += "." + fraction.joined()
  }
  return (negative ? "-" : "") + number + (percentage ? "%" : "")
}

private func spokenInteger(_ text: Substring) -> String? {
  guard !text.isEmpty else { return nil }
  if text.allSatisfy({ $0.isASCII && $0.isNumber }) { return String(text) }
  let digits = text.compactMap { spokenDigits[$0] }
  if digits.count == text.count {
    guard text.count == 1 || !text.contains("两") else { return nil }
    return digits.joined()
  }
  // ponytail: unit-form integers are limited to 15 digits; larger values need exact parser tests.
  guard text.count <= 48, !text.contains("负") else { return nil }
  return spokenIntegerParser.parse(text)
}

func paragraphFormattingAllowed(appName: String?, bundleIdentifier: String? = nil) -> Bool {
  if let bundle = bundleIdentifier?.lowercased(), terminalBundleIdentifiers.contains(bundle) {
    return false
  }
  guard let name = appName?.lowercased() else { return true }
  return !terminalAppNames.contains(name)
}

func isCodeEditorApp(appName: String?, bundleIdentifier: String? = nil) -> Bool {
  if let bundle = bundleIdentifier?.lowercased(), codeEditorBundleIdentifiers.contains(bundle) {
    return true
  }
  guard let name = appName?.lowercased() else { return false }
  return codeEditorAppNamesSet.contains(name)
}

func isChatApp(appName: String?, bundleIdentifier: String? = nil) -> Bool {
  if let bundle = bundleIdentifier?.lowercased(), chatBundleIdentifiers.contains(bundle) {
    return true
  }
  guard let name = appName?.lowercased() else { return false }
  return chatAppNamesSet.contains(name)
}

/// Strips stiff trailing period (`。` / `.`) on single-sentence IM chat messages while preserving
/// expressive punctuation (`？` / `?` / `！` / `!`) and multi-sentence/multi-line formatting.
func normalizedChatSingleSentencePunctuation(_ text: String) -> String {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty,
        !trimmed.contains("\n"),
        splitSentences(trimmed).filter({ semanticUnitCount($0) > 0 }).count <= 1 else {
    return trimmed
  }
  guard let last = trimmed.last, last == "。" || last == "." else { return trimmed }
  if last == "." {
    if trimmed.hasSuffix("..") { return trimmed }
    if !isSentenceEnding(in: trimmed, at: trimmed.index(before: trimmed.endIndex)) {
      return trimmed
    }
  }
  return String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func formattedExplicitList(_ text: String) -> String? {
  formattedNumberedList(text) ?? formattedInlineList(text)
    ?? formattedSpokenList(text) ?? formattedCompactThreeItemList(text)
}

private func formattedNumberedList(_ text: String) -> String? {
  guard text.utf8.contains(where: { $0 >= 49 && $0 <= 57 }) else { return nil }
  let matches = numberedListMarkerExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
  guard matches.count >= 2 else { return nil }
  let labels = matches.compactMap { match -> String? in
    let group = match.range(at: 1).location == NSNotFound ? 2 : 1
    return Range(match.range(at: group), in: text).map { String(text[$0]) }
  }
  let numbers = labels.map { $0.split(separator: ".").compactMap { Int($0) } }
  guard zip(labels, numbers).allSatisfy({ $0.split(separator: ".").count == $1.count }),
        numbers[0].last == 1 || numbers[1] == numbers[0] + [1] else { return nil }
  for (previous, next) in zip(numbers, numbers.dropFirst()) {
    if next == previous + [1] { continue }
    guard next.count <= previous.count,
          next.dropLast() == previous.prefix(next.count - 1),
          previous[next.count - 1] < Int.max,
          next.last == previous[next.count - 1] + 1 else { return nil }
  }

  var lines: [String] = []
  let firstGroup = matches[0].range(at: 1).location == NSNotFound ? 2 : 1
  guard let firstRange = Range(matches[0].range(at: firstGroup), in: text) else { return nil }
  let heading = String(text[..<firstRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
  guard heading.isEmpty || heading.hasSuffix(":") || heading.hasSuffix("：")
    || declaredListCount(in: heading) != nil else { return nil }
  if !heading.isEmpty { lines.append(heading) }
  for (index, match) in matches.enumerated() {
    guard let matchRange = Range(match.range, in: text) else { return nil }
    let start = matchRange.upperBound
    let end: String.Index
    if index + 1 < matches.count {
      guard let nextRange = Range(matches[index + 1].range, in: text) else { return nil }
      end = nextRange.lowerBound
    } else {
      end = text.endIndex
    }
    let item = trimmedListItem(String(text[start..<end]))
    guard let initial = item.first else { return nil }
    if numbers[index].count > 1, !text[text.index(before: start)].isWhitespace,
       measurementUnitInitials.contains(initial) { return nil }
    let label = labels[index] + (numbers[index].count == 1 ? "." : "")
    lines.append("\(label) \(item)")
  }
  return lines.joined(separator: "\n")
}

private func canMatchCompactThreeItemListNewlines(_ text: String) -> Bool {
  guard text.utf8.contains(0x0A) else { return true }
  var idx = text.startIndex
  while idx < text.endIndex {
    if text[idx] == "\n" {
      var left = idx
      while left > text.startIndex {
        let prev = text.index(before: left)
        if text[prev].isWhitespace { left = prev } else { break }
      }
      let leftOK: Bool
      if left > text.startIndex {
        let ch = text[text.index(before: left)]
        leftOK = "有一1二2三3、.．)".contains(ch)
      } else {
        leftOK = false
      }
      var right = text.index(after: idx)
      while right < text.endIndex && text[right].isWhitespace {
        right = text.index(after: right)
      }
      let rightOK = right < text.endIndex && "一1三3".contains(text[right])
      if !leftOK && !rightOK { return false }
    }
    idx = text.index(after: idx)
  }
  return true
}

private func formattedCompactThreeItemList(_ text: String) -> String? {
  guard text.contains("有"), (text.contains("三") || text.contains("3")),
        canMatchCompactThreeItemListNewlines(text),
        let match = compactThreeItemListExpression.firstMatch(
          in: text,
          range: NSRange(text.startIndex..., in: text)
        ) else { return nil }

  let parts = (1...4).compactMap { index -> String? in
    guard let range = Range(match.range(at: index), in: text) else { return nil }
    return trimmedListItem(String(text[range]))
  }
  let itemInitials = parts.dropFirst().compactMap(\.first)
  guard parts.count == 4,
        parts.allSatisfy({ !$0.isEmpty }),
        !itemInitials.allSatisfy(measurementUnitInitials.contains) else { return nil }
  // Guard bare Chinese numeral compounds like "一起/二维/三方" from being sliced into list items.
  let numeralLabels = ["一", "二", "三"]
  for (offset, item) in parts.dropFirst().enumerated() {
    if let firstChar = item.first,
       let rawRange = Range(match.range(at: offset + 2), in: text),
       rawRange.lowerBound > text.startIndex,
       text[text.index(before: rawRange.lowerBound)] == Character(numeralLabels[offset]),
       bareChineseNumeralCompounds.contains("\(numeralLabels[offset])\(firstChar)") {
      return nil
    }
  }

  return parts[0] + "：\n" + parts.dropFirst().enumerated()
    .map { "\($0.offset + 1). \($0.element)" }
    .joined(separator: "\n")
}

private func containsDeclaredListUnitScalar(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x79CD, 0x4E2A, 0x9879, 0x70B9, 0x6761, 0x7C7B, 0x4EFD, 0x7EC4, 0x6B65, 0x65B9, 0x6BB5:
      // 种, 个, 项, 点, 条, 类, 份, 组, 步, 方(面), 段
      return true
    default:
      continue
    }
  }
  return false
}

private func formattedInlineList(_ text: String) -> String? {
  guard containsDeclaredListUnitScalar(text),
        declaredListCount(in: text) != nil else { return nil }
  let fullRange = NSRange(text.startIndex..., in: text)
  let matches = inlineListMarkerExpression.matches(in: text, range: fullRange)
  guard matches.count >= 2,
        let firstRange = Range(matches[0].range, in: text) else { return nil }

  let heading = String(text[..<firstRange.lowerBound])
    .trimmingCharacters(in: listTrimCharacters)
  guard !heading.isEmpty,
        declaredListCount(in: heading) == matches.count else { return nil }

  let values = matches.compactMap { match -> Int? in
    guard let range = Range(match.range(at: 1), in: text) else { return nil }
    return numberValue(String(text[range]))
  }
  guard values == Array(1...matches.count) else { return nil }

  var items: [String] = []
  for (index, match) in matches.enumerated() {
    guard let markerRange = Range(match.range, in: text),
          let numRange = Range(match.range(at: 1), in: text) else { return nil }
    let itemEnd: String.Index
    if index + 1 < matches.count {
      guard let nextRange = Range(matches[index + 1].range, in: text) else { return nil }
      itemEnd = nextRange.lowerBound
    } else {
      itemEnd = text.endIndex
    }
    let rawTail = text[markerRange.upperBound..<itemEnd]
    let item = trimmedListItem(String(rawTail))
    guard !item.isEmpty else { return nil }
    // If bare Chinese numeral has no delimiter after it, protect common compounds like "一起/二维/三方".
    if markerRange.upperBound == numRange.upperBound,
       let firstChar = rawTail.first,
       bareChineseNumeralCompounds.contains("\(text[numRange])\(firstChar)") {
      return nil
    }
    items.append(item)
  }

  return heading + "：\n" + items.enumerated()
    .map { "\($0.offset + 1). \($0.element)" }
    .joined(separator: "\n")
}

private func formattedSpokenList(_ text: String) -> String? {
  guard text.contains("第") || text.contains("点是") else { return nil }
  let matches = unquotedMatches(spokenListMarkerExpression, in: text)
  guard matches.count >= 2,
        let firstRange = Range(matches[0].range, in: text) else { return nil }

  let heading = String(text[..<firstRange.lowerBound])
    .trimmingCharacters(in: listTrimCharacters)
  if let declared = declaredListCount(in: heading), declared != matches.count { return nil }

  let values = matches.compactMap { match -> Int? in
    let group = match.range(at: 1).location == NSNotFound ? 2 : 1
    guard let range = Range(match.range(at: group), in: text) else { return nil }
    return numberValue(String(text[range]))
  }
  guard values == Array(1...matches.count) else { return nil }

  var items: [String] = []
  for (index, match) in matches.enumerated() {
    guard let fullMarkerRange = Range(match.range, in: text) else { return nil }
    let itemEnd: String.Index
    if index + 1 < matches.count {
      guard let nextRange = Range(matches[index + 1].range, in: text) else { return nil }
      itemEnd = nextRange.lowerBound
    } else {
      itemEnd = text.endIndex
    }
    let body = trimmedListItem(String(text[fullMarkerRange.upperBound..<itemEnd]))
    guard !body.isEmpty else { return nil }
    items.append(body)
  }

  return (heading.isEmpty ? "" : heading + "：\n") + items.enumerated()
    .map { "\($0.offset + 1). \($0.element)" }
    .joined(separator: "\n")
}

private func containsQuoteOpener(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x60, 0x22, 0x27, 0x201C, 0x2018, 0x300C: // `, ", ', “, ‘, 「
      return true
    default:
      continue
    }
  }
  return false
}

private func unquotedMatches(_ expression: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
  let range = NSRange(text.startIndex..., in: text)
  let matches = expression.matches(in: text, range: range)
  guard !matches.isEmpty, containsQuoteOpener(text) else { return matches }
  let quoted = quotedNumberExpression.matches(in: text, range: range).map(\.range)
  guard !quoted.isEmpty else { return matches }
  return matches.filter { match in
    !quoted.contains { NSIntersectionRange($0, match.range).length > 0 }
  }
}

private func declaredListCount(in text: String) -> Int? {
  guard containsDeclaredListUnitScalar(text),
        let match = declaredListCountExpression.firstMatch(
          in: text,
          range: NSRange(text.startIndex..., in: text)
        ), let range = Range(match.range(at: 1), in: text) else { return nil }
  return numberValue(String(text[range]))
}

private func numberValue(_ value: String) -> Int? {
  Int(value) ?? chineseNumbers[value]
}

private func containsAnyWhitespace(_ text: String) -> Bool {
  for ch in text where ch.isWhitespace {
    return true
  }
  return false
}

private func normalizedPunctuationSpacing(_ text: String) -> String {
  guard containsAnyWhitespace(text) else { return text }
  return punctuationSpacingExpression.stringByReplacingMatches(
    in: text,
    range: NSRange(text.startIndex..., in: text),
    withTemplate: "$1"
  )
}

private func trimmedListItem(_ value: String) -> String {
  var result = value.trimmingCharacters(in: listItemTrimCharacters)
  while result.last == ".", isSentenceEnding(in: result, at: result.index(before: result.endIndex)) {
    result.removeLast()
  }
  return result.trimmingCharacters(in: .whitespacesAndNewlines)
}

@inline(__always)
private func isHanScalar(_ scalar: UnicodeScalar) -> Bool {
  let v = scalar.value
  if v >= 0x4E00 && v <= 0x9FFF { return true }
  if v < 0x2E80 { return false }
  switch v {
  case 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B739, 0x2B740...0x2B81D,
       0x2B820...0x2CEA1, 0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D, 0x30000...0x3134A,
       0x31350...0x323AF, 0xF900...0xFA6D, 0xFA70...0xFAD9, 0x2F800...0x2FA1D,
       0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x3005, 0x3007,
       0x3021...0x3029, 0x3038...0x303B, 0x16FE2...0x16FE3, 0x16FF0...0x16FF1:
    return true
  default:
    return false
  }
}

@inline(__always)
private func isASCIIAlnumScalar(_ v: UInt32) -> Bool {
  (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
}

@inline(__always)
private func isSemanticUnitSeparator(_ v: UInt32) -> Bool {
  v == 46 || v == 95 || v == 47 || v == 45 // . _ / -
}

private func semanticUnitCount(_ text: String) -> Int {
  semanticUnitCount(text[...])
}

private func semanticUnitCount(_ text: Substring) -> Int {
  let scalars = text.unicodeScalars
  var count = 0
  var idx = scalars.startIndex
  let end = scalars.endIndex
  while idx < end {
    let scalar = scalars[idx]
    let v = scalar.value
    if isASCIIAlnumScalar(v) {
      count += 1
      idx = scalars.index(after: idx)
      while idx < end {
        let cur = scalars[idx].value
        if isASCIIAlnumScalar(cur) {
          idx = scalars.index(after: idx)
        } else if isSemanticUnitSeparator(cur) {
          let next = scalars.index(after: idx)
          if next < end && isASCIIAlnumScalar(scalars[next].value) {
            idx = scalars.index(after: next)
          } else {
            break
          }
        } else {
          break
        }
      }
    } else if isHanScalar(scalar) {
      count += 1
      idx = scalars.index(after: idx)
    } else {
      idx = scalars.index(after: idx)
    }
  }
  return count
}

private func strongParagraphSections(_ text: String) -> [String] {
  var sections: [String] = []
  var remainder = text

  while let range = firstValidParagraphCue(in: remainder) {
    sections.append(String(remainder[..<range.lowerBound]))
    remainder = String(remainder[range.lowerBound...])
  }
  sections.append(remainder)
  return sections
}

private func containsParagraphCueStarter(_ text: String) -> Bool {
  for scalar in text.unicodeScalars {
    switch scalar.value {
    case 0x540E, 0x53E6, 0x63A5, 0x6700: // 后, 另, 接, 最
      return true
    default:
      continue
    }
  }
  return false
}

private func firstValidParagraphCue(in text: String) -> Range<String.Index>? {
  guard containsParagraphCueStarter(text) else { return nil }
  var searchStart = text.startIndex
  var quoted: [NSRange]?

  while searchStart < text.endIndex {
    var bestRange: Range<String.Index>?
    var bestLen = 0
    for cue in paragraphCues {
      guard let range = text.range(of: cue, range: searchStart..<text.endIndex) else { continue }
      let len = cue.count
      if let current = bestRange {
        if range.lowerBound < current.lowerBound || (range.lowerBound == current.lowerBound && len > bestLen) {
          bestRange = range
          bestLen = len
        }
      } else {
        bestRange = range
        bestLen = len
      }
    }
    guard let range = bestRange else { return nil }

    let before = text[..<range.lowerBound]
    let after = text[range.lowerBound...]
    let boundary = before.last.map { $0.isWhitespace || cueBoundaryChars.contains($0) } ?? false
    if boundary, semanticUnitCount(before) >= 8, semanticUnitCount(after) >= 8 {
      let quotedRanges: [NSRange]
      if let existing = quoted {
        quotedRanges = existing
      } else if containsQuoteOpener(text) {
        let computed = quotedNumberExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
        quoted = computed
        quotedRanges = computed
      } else {
        quoted = []
        quotedRanges = []
      }
      let isQuoted = !quotedRanges.isEmpty && quotedRanges.contains {
        NSIntersectionRange($0, NSRange(range, in: text)).length > 0
      }
      if !isQuoted {
        return range
      }
    }
    searchStart = range.upperBound
  }
  return nil
}

private func formatSentenceSequence(_ value: String) -> String {
  var text = cleanedTranscript(value)
  if containsAnyWhitespace(text) {
    let matches = unquotedMatches(connectorExpression, in: text)
    if !matches.isEmpty {
      let nsText = text as NSString
      var updated = text
      for match in matches.reversed() {
        let connector = nsText.substring(with: match.range(at: 1))
        updated = (updated as NSString).replacingCharacters(in: match.range, with: "，\(connector)")
      }
      text = updated
    }
  }
  text = addLeadingCueComma(text)
  return addTerminalPunctuation(text)
}

private func addLeadingCueComma(_ text: String) -> String {
  for cue in paragraphCues where text.hasPrefix(cue) {
    let rawRest = text.dropFirst(cue.count)
    let rest = rawRest.trimmingCharacters(in: .whitespaces)
    guard !rest.isEmpty, !rest.hasPrefix("，"), !rest.hasPrefix(",") else { return text }
    guard cue.hasSuffix("的话") || cue == "另一方面" || rawRest.first?.isWhitespace == true else {
      return text
    }
    return "\(cue)，\(rest)"
  }
  return text
}

private func addTerminalPunctuation(_ text: String) -> String {
  guard let last = text.last, !sentenceEndings.contains(last), !"；;：:".contains(last) else {
    return text
  }

  let base = "，,、".contains(last) ? String(text.dropLast()) : text
  if questionCues.contains(where: { base.hasSuffix($0) }) {
    return base + "？"
  }
  if base != text { return base + "。" }
  return semanticUnitCount(text) > 10 ? text + "。" : text
}

private func groupedLongParagraphs(_ text: String) -> String {
  if text.contains("\n\n") {
    return text.components(separatedBy: "\n\n")
      .map(groupedLongParagraphs)
      .joined(separator: "\n\n")
  }
  guard semanticUnitCount(text) >= 121 else { return text }
  let sentences = splitSentences(text)
  guard sentences.count > 1 else { return text }

  var paragraphs: [[String]] = []
  var current: [String] = []
  var currentUnits = 0
  for sentence in sentences {
    let units = semanticUnitCount(sentence)
    if !current.isEmpty, currentUnits + units > 85 {
      paragraphs.append(current)
      current = []
      currentUnits = 0
    }
    current.append(sentence)
    currentUnits += units
  }
  if !current.isEmpty { paragraphs.append(current) }

  if paragraphs.count > 1,
     paragraphs.last!.reduce(0, { $0 + semanticUnitCount($1) }) < 30,
     paragraphs[paragraphs.count - 2].count > 1 {
    let previousIndex = paragraphs.count - 2
    let candidate = paragraphs[previousIndex].last!
    let remaining = paragraphs[previousIndex].dropLast().reduce(0) { $0 + semanticUnitCount($1) }
    if remaining >= 30 {
      paragraphs[previousIndex].removeLast()
      paragraphs[paragraphs.count - 1].insert(candidate, at: 0)
    }
  }

  return paragraphs.map { $0.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
    .joined(separator: "\n\n")
}

private func splitSentences(_ text: String) -> [String] {
  var sentences: [String] = []
  var current = ""
  for index in text.indices {
    current.append(text[index])
    let next = text.index(after: index)
    if isSentenceEnding(in: text, at: index),
       next == text.endIndex || !sentenceEndings.contains(text[next]) {
      sentences.append(current)
      current = ""
    }
  }
  if !current.isEmpty { sentences.append(current) }
  return sentences
}

private func isSentenceEnding(in text: String, at index: String.Index) -> Bool {
  guard sentenceEndings.contains(text[index]) else { return false }
  let ch = text[index]
  guard ch == "." || ch == "?" else { return true }
  let next = text.index(after: index)
  if next < text.endIndex, !text[next].isWhitespace, !sentenceEndings.contains(text[next]) {
    return false
  }
  if ch == "?" { return true }
  let tokenStart = text[..<index].lastIndex(where: \.isWhitespace)
    .map { text.index(after: $0) } ?? text.startIndex
  let token = text[tokenStart...index]
  return token != "." && token != ".." && !token.hasSuffix("/.") && !token.hasSuffix("/..")
    && !token.hasSuffix("\\.") && !token.hasSuffix("\\..")
}

private let cjkSpacingProtectedPathExpression = try! NSRegularExpression(
  pattern: #"https?://[^\s，。！？；：、,！]+|(?:[A-Za-z]:\\|\.\.?/|/|[A-Za-z0-9._-]+[/\\])[A-Za-z0-9._\-/\\\p{Han}?=&%#:+]+"#
)

/// Inserts natural Pangu-style spacing between CJK ideographs and ASCII letters/digits/percent
/// while strictly protecting fenced code blocks, quoted spans, URLs, and paths/branches with embedded CJK segments.
func formattedCJKSpacing(_ text: String) -> String {
  guard !text.isEmpty, !text.contains("```") else { return text }
  var hasHan = false
  var hasASCIIAlnum = false
  for scalar in text.unicodeScalars {
    if !hasHan && isHanScalar(scalar) { hasHan = true }
    else if !hasASCIIAlnum && isASCIIAlnumScalar(scalar.value) { hasASCIIAlnum = true }
    if hasHan && hasASCIIAlnum { break }
  }
  guard hasHan && hasASCIIAlnum else { return text }

  var protected: [Range<String.Index>] = []
  let fullNSRange = NSRange(text.startIndex..., in: text)
  if containsQuoteOpener(text) {
    for match in quotedNumberExpression.matches(in: text, range: fullNSRange) {
      if let r = Range(match.range, in: text) { protected.append(r) }
    }
  }
  if text.utf8.contains(0x2F) || text.utf8.contains(0x5C) { // '/' or '\'
    for match in cjkSpacingProtectedPathExpression.matches(in: text, range: fullNSRange) {
      guard let rawRange = Range(match.range, in: text) else { continue }
      let end = trimmedPathProtectedEnd(in: text[rawRange], defaultEnd: rawRange.upperBound)
      if rawRange.lowerBound < end {
        protected.append(rawRange.lowerBound..<end)
      }
    }
  }

  func isProtectedBoundary(_ idx: String.Index) -> Bool {
    protected.contains { idx > $0.lowerBound && idx < $0.upperBound }
  }

  var output = ""
  output.reserveCapacity(text.count + 8)
  var prevPrevChar: Character?
  var prevChar: Character?
  var index = text.startIndex
  while index < text.endIndex {
    let ch = text[index]
    if let prev = prevChar, !isProtectedBoundary(index),
       let prevScalar = prev.unicodeScalars.last,
       let curScalar = ch.unicodeScalars.first {
      let hanToLatin = isHanScalar(prevScalar) && isASCIIAlnumScalar(curScalar.value)
      let isCPlusPlusOrCSharp = (prev == "+" && prevPrevChar == "+") || (prev == "#" && (prevPrevChar == "C" || prevPrevChar == "c"))
      let latinToHan = (isASCIIAlnumScalar(prevScalar.value) || prev == "%" || isCPlusPlusOrCSharp) && isHanScalar(curScalar)
      if hanToLatin || latinToHan {
        output.append(" ")
      }
    }
    output.append(ch)
    prevPrevChar = prevChar
    prevChar = ch
    index = text.index(after: index)
  }
  return output
}

private func withoutSingleSentenceTerminalPunctuation(
  _ text: String,
  preserveExpressiveEnding: Bool = false
) -> String {
  guard !text.contains("\n\n"),
        splitSentences(text).filter({ semanticUnitCount($0) > 0 }).count <= 1 else { return text }
  let stripSet = preserveExpressiveEnding ? strippableSingleSentencePunctuation : terminalPunctuation
  var result = text
  while let last = result.last, stripSet.contains(last) {
    if last == ".", !isSentenceEnding(in: result, at: result.index(before: result.endIndex)) { break }
    result.removeLast()
  }
  return result.trimmingCharacters(in: .whitespacesAndNewlines)
}
