import Foundation

private func expectTextRegression(
  _ actual: String, _ expected: String, file: StaticString = #file, line: UInt = #line
) {
  precondition(actual == expected, "Expected: \(expected)\nActual: \(actual)", file: file, line: line)
}

private func expectTextRegression(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
  precondition(condition, "Text regression failed", file: file, line: line)
}

func runTextRegressionTests() throws {
  let developerCases: [(String, String)] = [
    ("D.E.V.一点一", "dev/1.1"),
    ("D. E. V. 一点一", "dev/1.1"),
    ("d.e.v一点十点零", "dev/1.10.0"),
    ("D．E．V．一点一", "dev/1.1"),
    ("D E V 一点一", "dev/1.1"),
    ("D.E.V.1.1", "dev/1.1"),
    ("DEV一点一", "dev/1.1"),
    ("Dev 一点一。", "dev/1.1"),
    ("DEV1.1", "DEV1.1"),
    ("版本DEV一点一", "版本DEV一点一"),
    ("切到D.E.V.一点一", "切到dev/1.1"),
    ("在D.E.V.一点一分支", "在dev/1.1分支"),
    ("D.E.V.斜杠一点一", "dev/1.1"),
    ("`D.E.V.一点一`", "`D.E.V.一点一`"),
    ("“D.E.V.一点一”", "“D.E.V.一点一”"),
    ("/tmp/D.E.V.一点一", "/tmp/D.E.V.一点一"),
    ("D.E.V.一点一.swift", "D.E.V.一点一.swift"),
    ("D.E.V.example.com", "D.E.V.example.com"),
    ("在DEV一点一分支", "在dev/1.1分支"),
    ("切到 DEV 一点十点零 分支", "切到 dev/1.10.0 分支"),
    ("在DEV1.1分支", "在dev/1.1分支"),
    ("从Dev一点一分支合并到Release二点零分支", "从dev/1.1分支合并到release/2.0分支"),
    ("DEV一点一版本", "DEV一点一版本"),
    ("DEV/1.1分支", "DEV/1.1分支"),
    ("/tmp/DEV一点一分支", "/tmp/DEV一点一分支"),
    ("DEV一点一.txt分支", "DEV一点一.txt分支"),
    ("`DEV一点一分支`", "`DEV一点一分支`"),
    ("“DEV一点一分支”", "“DEV一点一分支”"),
    ("分支是Dev斜杠一点一", "分支是dev/1.1"),
    ("切到 dev/一点一 分支", "切到 dev/1.1 分支"),
    ("合并到dev斜杠一点一分支", "合并到dev/1.1分支"),
    ("切到 D E V 斜杠 一点一", "切到 dev/1.1"),
    ("切到戴夫斜杠一点一分支", "切到dev/1.1分支"),
    ("release/一点十点零", "release/1.10.0"),
    ("hotfix／2点零点一", "hotfix/2.0.1"),
    ("版本 v一点二点三", "版本 v1.2.3"),
    ("版本号升到V二点三点零", "版本号升到v2.3.0"),
    ("V2.3.0保持不变", "V2.3.0保持不变"),
    ("像P零、P一、P二、P三、P四问题", "像P0、P1、P2、P3、P4问题"),
    ("DEV/1.1，src/一.swift，dev/一.txt", "DEV/1.1，src/一.swift，dev/一.txt"),
    ("戴夫今天发布一点东西", "戴夫今天发布一点东西"),
    ("`dev/一点一`", "`dev/一点一`"),
    (#""dev斜杠一点一""#, #""dev斜杠一点一""#),
  ]
  for (input, expected) in developerCases {
    expectTextRegression(formattedTranscript(input), expected)
  }
  expectTextRegression(formattedTranscript("在DEV一点一分支", paragraphBreaks: false), "在dev/1.1分支")
  expectTextRegression(formattedTranscript("D.E.V.一点一", paragraphBreaks: false), "dev/1.1")
  let formattingCases: [(String, String)] = [
    ("第一修复登录，第二补充测试，第三发布版本。", "1. 修复登录\n2. 补充测试\n3. 发布版本"),
    ("第一名和第二名需要参加评审。", "第一名和第二名需要参加评审"),
    ("第一季度完成开发，第二季度开始上线。", "第一季度完成开发，第二季度开始上线"),
    ("第一点修复登录。换行。第二点补充测试。", "1. 修复登录\n2. 补充测试"),
    ("接口已经修复。换段。接下来补测试。换段。最后发布版本。",
     "接口已经修复。\n\n接下来补测试。\n\n最后发布版本。"),
    ("接口已经修复。换行。接下来补测试。", "接口已经修复。\n接下来补测试。"),
    ("接口已经修复。\n接下来补测试。", "接口已经修复。\n接下来补测试。"),
    ("这里需要换行处理，另外两个参数暂时保留。", "这里需要换行处理，另外两个参数暂时保留"),
    ("这个字段的描述里面包含另外一个参数的信息，不能拆开。", "这个字段的描述里面包含另外一个参数的信息，不能拆开"),
    ("请原样保留“换段”这两个字。", "请原样保留“换段”这两个字"),
    ("```swift\nlet 一 = 二\n```", "```swift\nlet 一 = 二\n```"),
    ("第一，修复登录。第二，补充测试。第三，发布版本。", "1. 修复登录\n2. 补充测试\n3. 发布版本"),
    ("今天的任务：第一步修复登录，第二步补充测试，第三步发布版本。",
     "今天的任务：\n1. 修复登录\n2. 补充测试\n3. 发布版本"),
    ("第一点是延迟，第二点是准确率，第三点是稳定性。", "1. 延迟\n2. 准确率\n3. 稳定性"),
    ("第一天写接口，第二天补测试。", "第一天写接口，第二天补测试"),
    ("第一，修复登录，第三，发布版本。", "第一，修复登录，第三，发布版本"),
    ("下面有三点：第一，修复登录，第二，补充测试。", "下面有三点：第一，修复登录，第二，补充测试"),
    (#"示例是"第一，修复登录，第二，补充测试""#, #"示例是"第一，修复登录，第二，补充测试""#),
    ("示例是“第一，修复登录，第二，补充测试”", "示例是“第一，修复登录，第二，补充测试”"),
    ("当前先完成配置和本地测试 后续的话 再进行录音验证和发布检查 最后整理结果并确认功能稳定",
     "当前先完成配置和本地测试。\n\n后续的话，再进行录音验证和发布检查。\n\n最后整理结果并确认功能稳定。"),
    ("第一段保留。\n\n第二段保留。\n\n第三段保留。", "第一段保留。\n\n第二段保留。\n\n第三段保留。"),
    ("支持三个环境：1开发，2测试，3生产。", "支持三个环境：\n1. 开发\n2. 测试\n3. 生产"),
    ("可以吃三种食物 一苹果 二香蕉 三西瓜", "可以吃三种食物：\n1. 苹果\n2. 香蕉\n3. 西瓜"),
    ("我下面说三点：第一点是延迟；第二点是准确率；第三点是稳定性。",
     "我下面说三点：\n1. 延迟\n2. 准确率\n3. 稳定性"),
    ("二三下面有3.1苹果二头三西瓜。", "二三下面有3：\n1. 苹果\n2. 头\n3. 西瓜"),
    ("下面有3.1苹果二苹果汁三苹果酱。", "下面有3：\n1. 苹果\n2. 苹果汁\n3. 苹果酱"),
    ("房间有3.1米宽二米高三米长。", "房间有3.1米宽二米高三米长"),
    ("1. Apple 2. Banana 3. Cherry.", "1. Apple\n2. Banana\n3. Cherry"),
    ("1. 分析 2. 总结。", "1. 分析\n2. 总结"),
    ("1. 3.14 2. v1.2.3 3. 127.0.0.1", "1. 3.14\n2. v1.2.3\n3. 127.0.0.1"),
    ("水果：3.1 Apple 3.2 Banana 3.3 Cherry.", "水果：\n3.1 Apple\n3.2 Banana\n3.3 Cherry"),
    ("3.1苹果，3.2香蕉，3.3西瓜。", "3.1 苹果\n3.2 香蕉\n3.3 西瓜"),
    ("3. Fruit 3.1 Apple 3.2 Banana 4. Water.", "3. Fruit\n3.1 Apple\n3.2 Banana\n4. Water"),
    ("3.1 Apple 3.3 Cherry", "3.1 Apple 3.3 Cherry"),
    ("3.14 Apple 3.15 Banana", "3.14 Apple 3.15 Banana"),
    ("Use 3.1 and 3.2 for comparison", "Use 3.1 and 3.2 for comparison"),
    ("v1.2.3 Apple v1.2.4 Banana", "v1.2.3 Apple v1.2.4 Banana"),
    ("/tmp/3.1 Apple /tmp/3.2 Banana", "/tmp/3.1 Apple /tmp/3.2 Banana"),
    ("3.1米宽 3.2米高", "3.1米宽 3.2米高"),
    ("普通数值 3.14，版本 v1.2.3，IP 127.0.0.1，路径 src/main.swift。",
     "普通数值 3.14，版本 v1.2.3，IP 127.0.0.1，路径 src/main.swift"),
    ("请在 DEV/2.5.1 分支检查 src-tauri/src/lib.rs 然后连接 127.0.0.1 端口",
     "请在 DEV/2.5.1 分支检查 src-tauri/src/lib.rs，然后连接 127.0.0.1 端口"),
    ("Open .env and ../src/main.swift then cd ..", "Open .env and ../src/main.swift then cd .."),
    ("cd .", "cd ."),
    ("cd ../..", "cd ../.."),
    (#"Open C:\src\main.swift and C:\src\.."#, #"Open C:\src\main.swift and C:\src\.."#),
    ("1. ../src/main.swift 2. /tmp/..", "1. ../src/main.swift\n2. /tmp/.."),
    ("这个 API uses MLX and Swift 处理一个 request。", "这个 API uses MLX and Swift 处理一个 request"),
    ("This is one English sentence with enough words to trigger the existing punctuation threshold.",
     "This is one English sentence with enough words to trigger the existing punctuation threshold"),
    ("Ready?!", "Ready?!"),
    ("为什么这个接口会超时呢？", "为什么这个接口会超时呢？"),
    ("太好了！", "太好了！"),
    ("第一周写代码，第二周测试。", "第一周写代码，第二周测试"),
    ("第一行报错，第二行正常。", "第1行报错，第二行正常"),
    ("第一页报错，第二页正常。", "第一页报错，第二页正常"),
    ("第一种方案，第二种方案。", "第一种方案，第二种方案"),
    ("今天有三个任务：一起开会，二维码修复，三方对接。", "今天有三个任务：一起开会，二维码修复，三方对接"),
    ("帮我P一张图然后P一下背景。", "帮我P一张图然后P一下背景"),
    ("我们，三点零五，出发。", "我们，三点零五，出发"),
    ("今晚，八点一五，见。", "今晚，八点一五，见"),
    ("下一段，是重点。", "下一段，是重点"),
    ("换行", "换行"),
    ("First sentence. Second sentence.", "First sentence. Second sentence."),
    ("这个这个功能要慢慢检查，真的真的有用。", "这个这个功能要慢慢检查，真的真的有用"),
    ("We had had enough and that that clause is valid.", "We had had enough and that that clause is valid"),
  ]
  for (input, expected) in formattingCases {
    expectTextRegression(formattedTranscript(input), expected)
  }
  let numberCases: [(String, String)] = [
    ("三点一四一五九二六三", "3.14159263"),
    ("数值是三点一四一五九二六三", "数值是3.14159263"),
    ("比如说三点一四一五九二六三这样的", "比如说3.14159263这样的"),
    ("这个值是三点一四一五九二六三这样的", "这个值是3.14159263这样的"),
    ("参数是负零点零零一", "参数是-0.001"),
    ("数值是七七八八", "数值是7788"),
    ("负零点零零一零", "-0.0010"),
    ("零点一二三四五六七八九零一二三四五六七八九零", "0.12345678901234567890"),
    ("一二三四五六七八九零一二三四五六七八九零点零零", "12345678901234567890.00"),
    ("零零一二三", "00123"),
    ("〇一〇", "010"),
    ("零", "0"),
    ("一", "1"),
    ("两", "2"),
    ("十二", "12"),
    ("负四十二", "-42"),
    ("两千零二十四", "2024"),
    ("二十三万四千五百六十七", "234567"),
    ("一万零三", "10003"),
    ("一百零二点零一零", "102.010"),
    ("九千九百九十九亿九千九百九十九万九千九百九十九", "999999999999"),
    ("端口八零八零", "端口8080"),
    ("请把端口改成八千零八十", "请把端口改成8080"),
    ("端口号：三零零零", "端口号：3000"),
    ("版本是一点二点三", "版本是1.2.3"),
    ("版本号十二点十点零", "版本号12.10.0"),
    ("版本三点十四", "版本3.14"),
    ("跳到第一百二十八行", "跳到第128行"),
    ("第十二行的代码", "第12行的代码"),
    ("行号为二百五十六", "行号为256"),
    ("圆周率是三点一四一五九二六三", "圆周率是3.14159263"),
    ("阈值设为负零点零一", "阈值设为-0.01"),
    ("百分之三点五", "3.5%"),
    ("成功率百分之九十九点九零", "成功率99.90%"),
    ("百分之负零点五", "-0.5%"),
    ("负百分之二十", "-20%"),
    ("百分之二十的请求", "20%的请求"),
    ("1. 三点一四 2. 负十二", "1. 3.14\n2. -12"),
    ("我说两点：第一点是端口八零八零；第二点是版本一点二点三。",
     "我说两点：\n1. 端口8080\n2. 版本1.2.3"),
    ("数值为三点一四。\n\n端口八零八零。", "数值为3.14。\n\n端口8080。"),
    ("检查 src/一.swift，端口八零八零", "检查 src/一.swift，端口8080"),
    ("三点一，三点二", "3.1，3.2"),
    ("接口返回五零二错误", "接口返回502错误"),
    ("返回四零四报错和五零零状态码", "返回404报错和500状态码"),
    ("把超时时间改成零点五秒", "把超时时间改成0.5秒"),
    ("把延迟设为一点五毫秒", "把延迟设为1.5毫秒"),
  ]
  for (input, expected) in numberCases {
    expectTextRegression(formattedTranscript(input), expected)
  }
  let fillerCases: [(String, String)] = [
    ("嗯，不一定是按照这个方案。", "不一定是按照这个方案"),
    ("这里有三，呃，需要创建三个文件。", "这里有三，需要创建三个文件"),
    ("需要按照，嗯，当前已有的规范去实现。", "需要按照，当前已有的规范去实现"),
    ("那个就是说，我们先把登录问题修掉。", "我们先把登录问题修掉"),
    ("其实的话，这个接口还是比较稳定的。", "这个接口还是比较稳定的"),
    ("那个，是谁写的？", "那个，是谁写的？"),
    ("唉，太难了。", "唉，太难了"),
    ("Um, let's fix this bug.", "let's fix this bug"),
    ("这个方案可行，嗯。", "这个方案可行"),
    ("这个方案可行，嗯", "这个方案可行"),
    ("嗯。", "嗯"),
    ("请保留“嗯，好的”原话。", "请保留“嗯，好的”原话"),
    ("```swift\n// 嗯，保留注释\n```", "```swift\n// 嗯，保留注释\n```"),
  ]
  for (input, expected) in fillerCases {
    expectTextRegression(formattedTranscript(input, removeFillerWords: true), expected)
  }
  expectTextRegression(formattedTranscript("这里有三，呃，需要创建三个文件。", removeFillerWords: false), "这里有三，呃，需要创建三个文件")
  let spacingCases: [(String, String)] = [
    ("把Swift代码和TypeScript接口升到v2.3.0，超时0.5秒。", "把 Swift 代码和 TypeScript 接口升到 v2.3.0，超时 0.5 秒"),
    ("成功率99.5%的请求", "成功率 99.5% 的请求"),
    ("检查src/一.swift和foo_一二变量", "检查 src/一.swift 和 foo_一二变量"),
    ("检查src/a一b.swift和foo_bar变量", "检查 src/a一b.swift 和 foo_bar 变量"),
    ("It's a bug，把端口改成八零八零，修一下Swift代码。", "It's a bug，把端口改成 8080，修一下 Swift 代码"),
    ("在feature/优化1 分支和https://example.com/s?q=中文123 检查C++语言和C#开发", "在 feature/优化1 分支和 https://example.com/s?q=中文123 检查 C++ 语言和 C# 开发"),
    ("请保留“把Swift写好”原话。", "请保留“把Swift写好”原话"),
    ("```swift\nlet 值 = 1\n```", "```swift\nlet 值 = 1\n```"),
  ]
  for (input, expected) in spacingCases {
    expectTextRegression(formattedTranscript(input, cjkLatinSpacing: true), expected)
  }
  let unchangedNumbers = [
    "一点问题", "有一点问题", "三点要求", "第一点", "第一点是延迟", "统一处理", "一心一意",
    "不三不四", "七七八八", "三三两两", "三三五五", "千千万万", "略知一二", "二进制", "三维数组",
    "比如说七七八八的事情", "例如三三五五的人",
    "三点一刻", "三点三刻", "三点十五", "三点零五分", "下午三点一五", "下午 三点一五",
    "一点二点三", "一百二", "一千二", "十百", "一百百", "一百零零二", "一亿亿",
    "三点", "三点点一", "负负三", "负百分之负三", "百分之一点问题", "版本一律不变",
    "第一行星", "第十二点要求", "第负三行", "第三点一行", "端口三号文件", "一.二", "../一/二", "三点一四.txt",
    "src/一二.swift", #"C:\一\二.swift"#, "https://example.com/一二", "foo一二", "一二foo", "值_一二",
    "变量三点一四", "let 一 = 二", "一 + 二", "函数(一)", "`一二三`", "`三点一四",
    "一 - 二", "一/二", "一 / 二", "一 % 二", "2 - 三",
    "let 一", "return 一", "let 一: 二", "for 一 in 二", "echo 一", "一两", "一点两", "一万万亿",
    #""三点一四""#, #"print("三点一四")"#,
    "3.14159263", "-0.0010", "v1.2.3", "127.0.0.1", "localhost:8080", "3.50%",
  ]
  for input in unchangedNumbers {
    expectTextRegression(formattedTranscript(input), cleanedTranscript(input))
  }
  expectTextRegression(cleanedQwenOutput("第一段。\n\n第二段。"), "第一段。\n\n第二段。")
  expectTextRegression(cleanedQwenOutput("```swift\n  let x = 1\n```"), "```swift\n  let x = 1\n```")
  expectTextRegression(
    formattedTranscript("修复登录。换段。补充测试。", paragraphBreaks: false),
    "修复登录。换段。补充测试。"
  )
  expectTextRegression(formattedTranscript("三点一四一五九二六三", paragraphBreaks: false), "3.14159263")
  expectTextRegression(
    formattedTranscript("3.1 Apple 3.2 Banana", paragraphBreaks: false), "3.1 Apple 3.2 Banana"
  )
  expectTextRegression(
    formattedTranscript("当前先完成配置和本地测试 后续的话 再进行真实录音验证和发布检查", paragraphBreaks: false),
    "当前先完成配置和本地测试。后续的话，再进行真实录音验证和发布检查。"
  )
  let technicalSentence = String(repeating: "check 3.14 v1.2.3 127.0.0.1 src/main.swift ", count: 30)
  expectTextRegression(formattedTranscript(technicalSentence), technicalSentence.trimmingCharacters(in: .whitespaces))
  let longDictation = "第一部分主要说明当前项目的背景、目标和限制，并确认所有内容都在本地处理。"
    + "第二部分会检查语音识别、自动标点和历史记录在完整流程中是否保持一致。"
    + "第三部分开始验证较长文本在不同工作应用中的段落结构、阅读节奏和内容保护。"
    + "第四部分继续确认技术名词、版本号和文件路径不会因为格式处理发生变化。"
    + "最后一部分整理测试结果，并在确认没有内容被改写之后完成本地发布。"
  expectTextRegression(
    formattedTranscript(longDictation),
    "第一部分主要说明当前项目的背景、目标和限制，并确认所有内容都在本地处理。"
      + "第二部分会检查语音识别、自动标点和历史记录在完整流程中是否保持一致。\n\n"
      + "第三部分开始验证较长文本在不同工作应用中的段落结构、阅读节奏和内容保护。"
      + "第四部分继续确认技术名词、版本号和文件路径不会因为格式处理发生变化。\n\n"
      + "最后一部分整理测试结果，并在确认没有内容被改写之后完成本地发布。"
  )
  expectTextRegression(
    applyWorkspaceVocabulary(to: "当前模型使用坤三 A S R零点六 B四 bit M L X balanced。", entries: defaultDeveloperVocabulary),
    "当前模型使用Qwen3-ASR0.6B4-bit MLX balanced。"
  )
  expectTextRegression(
    applyWorkspaceVocabulary(to: "Release this Feature to DEV/1.1.", entries: defaultDeveloperVocabulary),
    "Release this Feature to DEV/1.1."
  )
  let aliases = [
    WorkspaceVocabularyEntry(canonical: "Beta", aliases: ["Alpha"]),
    WorkspaceVocabularyEntry(canonical: "Gamma", aliases: ["Beta"]),
    WorkspaceVocabularyEntry(canonical: "Delta", aliases: ["Alpha Beta"]),
    WorkspaceVocabularyEntry(canonical: "Typeless", aliases: ["Tablas"]),
    WorkspaceVocabularyEntry(canonical: "CPlusPlus", aliases: ["C++"]),
    WorkspaceVocabularyEntry(canonical: "", aliases: [""]),
    WorkspaceVocabularyEntry(canonical: "Ignored", aliases: ["", String(repeating: "x", count: 129)]),
  ]
  expectTextRegression(applyWorkspaceVocabulary(to: "Alpha Beta; Alpha; Beta", entries: aliases), "Delta; Beta; Gamma")
  expectTextRegression(
    applyWorkspaceVocabulary(to: "Tablas TablasPlus preTablas Tablas_name Tablasé 使用Tablas。", entries: aliases),
    "Typeless TablasPlus preTablas Tablas_name Tablasé 使用Typeless。"
  )
  expectTextRegression(applyWorkspaceVocabulary(to: "Alpha Betamax", entries: aliases), "Beta Betamax")
  expectTextRegression(applyWorkspaceVocabulary(to: "C++ C++Builder", entries: aliases), "CPlusPlus C++Builder")
  expectTextRegression(
    applyWorkspaceVocabulary(to: "Tablas", entries: aliases + [WorkspaceVocabularyEntry(canonical: "Zed", aliases: ["Tablas"])]),
    "Zed"
  )

  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("linea-text-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: directory) }
  let personalURL = directory.appendingPathComponent("support/personal-vocabulary.json")
  expectTextRegression(try loadPersonalVocabulary(from: personalURL).isEmpty)
  let firstSave = try savePersonalVocabularyCorrection(alias: " Tablas ", canonical: " Typeless ", to: personalURL)
  precondition(firstSave == [WorkspaceVocabularyEntry(canonical: "Typeless", aliases: ["Tablas"])])
  _ = try savePersonalVocabularyCorrection(alias: "千问三 ASR", canonical: "Qwen3-ASR", to: personalURL)
  let repeatedSave = try savePersonalVocabularyCorrection(alias: "Tablas", canonical: "Typeless", to: personalURL)
  expectTextRegression(repeatedSave == (try loadPersonalVocabulary(from: personalURL)))
  precondition(repeatedSave.count == 2)
  expectTextRegression(
    applyWorkspaceVocabulary(to: "使用 Tablas 和千问三 ASR。", entries: repeatedSave), "使用 Typeless 和Qwen3-ASR。"
  )
  let permissions = try FileManager.default.attributesOfItem(atPath: personalURL.path)[.posixPermissions] as? NSNumber
  precondition(permissions?.intValue == 0o600)
  let remapped = try savePersonalVocabularyCorrection(alias: "Tablas", canonical: "Linea Lite", to: personalURL)
  expectTextRegression(applyWorkspaceVocabulary(to: "Tablas", entries: remapped), "Linea Lite")
  try savePersonalVocabularyCorrection(alias: "M L X", canonical: "mlx", to: personalURL)
  let recased = try savePersonalVocabularyCorrection(alias: "M L X", canonical: "MLX", to: personalURL)
  expectTextRegression(applyWorkspaceVocabulary(to: "M L X", entries: recased), "MLX")
  let savedData = try Data(contentsOf: personalURL)
  for (alias, canonical) in [("", "Good"), ("x", "Good"), ("wrong", "a"), ("same", "same"),
                             ("two\nlines", "Good"), ("整句话。", "新句子"),
                             (String(repeating: "x", count: 129), "Good")] {
    do {
      try savePersonalVocabularyCorrection(alias: alias, canonical: canonical, to: personalURL)
      preconditionFailure("Invalid correction was accepted")
    } catch PersonalVocabularyError.invalidCorrection { }
    expectTextRegression(try Data(contentsOf: personalURL) == savedData)
  }
  try Data("not json".utf8).write(to: personalURL)
  do {
    try savePersonalVocabularyCorrection(alias: "wrong", canonical: "correct", to: personalURL)
    preconditionFailure("Corrupt vocabulary was overwritten")
  } catch is DecodingError { }
  expectTextRegression(try Data(contentsOf: personalURL) == Data("not json".utf8))

  let workspaceURL = directory.appendingPathComponent("workspace")
  try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
  precondition(workspaceBranchHotwords(from: workspaceURL).isEmpty)
  let git = URL(fileURLWithPath: "/usr/bin/git")
  _ = try processOutput(executableURL: git,
    arguments: ["init", "--initial-branch=dev/1.1", workspaceURL.path], timeout: 5)
  precondition(workspaceBranchHotwords(from: workspaceURL) == ["dev/1.1"])
  _ = try processOutput(executableURL: git,
    arguments: ["-C", workspaceURL.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "-m", "fixture"], timeout: 5)
  _ = try processOutput(executableURL: git,
    arguments: ["-C", workspaceURL.path, "branch", "feature/parser"], timeout: 5)
  _ = try processOutput(executableURL: git,
    arguments: ["-C", workspaceURL.path, "pack-refs", "--all"], timeout: 5)
  let branches = workspaceBranchHotwords(from: workspaceURL)
  precondition(branches.first == "dev/1.1" && Set(branches) == ["dev/1.1", "feature/parser"])
  let package = Data(#"{"name":"@linea/desktop","dependencies":{"swift-argument-parser":"1.5.0"}}"#.utf8)
  try package.write(to: workspaceURL.appendingPathComponent("package.json"))
  let composer = Data(#"{"name":"linea/backend","require":{"php":"^8.2","ext-json":"*","symfony/console":"^7"},"require-dev":{"phpunit/phpunit":"^11"}}"#.utf8)
  try composer.write(to: workspaceURL.appendingPathComponent("composer.json"))
  let workspaceAliases = Data(#"{"terms":[{"canonical":"Typeless","aliases":["Tablas"]},{"canonical":"CER"}]}"#.utf8)
  try workspaceAliases.write(to: workspaceURL.appendingPathComponent(".linea-vocabulary.json"))
  let workspaceEntries = try loadWorkspaceVocabulary(from: workspaceURL)
  let terms = Set(workspaceEntries.map(\.canonical))
  precondition(terms.isSuperset(of: ["workspace", "@linea/desktop", "swift-argument-parser", "linea/backend", "symfony/console", "phpunit/phpunit", "CER"]))
  precondition(!terms.contains("php") && !terms.contains("ext-json"))
  expectTextRegression(applyWorkspaceVocabulary(to: "Tablas", entries: workspaceEntries), "Typeless")
  let updatedWorkspace = try saveWorkspaceVocabularyCorrection(
    alias: "BadParser", canonical: "GoodParser", in: workspaceURL
  )
  expectTextRegression(applyWorkspaceVocabulary(to: "BadParser and CER", entries: updatedWorkspace), "GoodParser and CER")
  let updatedManifest = try Data(contentsOf: workspaceURL.appendingPathComponent(".linea-vocabulary.json"))
  let updatedTerms = try JSONSerialization.jsonObject(with: updatedManifest) as! [String: Any]
  let manifestTerms = updatedTerms["terms"] as! [[String: Any]]
  precondition(manifestTerms.contains { $0["canonical"] as? String == "Typeless" && ($0["aliases"] as? [String]) == ["Tablas"] })
  precondition(manifestTerms.contains { $0["canonical"] as? String == "GoodParser" && ($0["aliases"] as? [String]) == ["BadParser"] })
  let preservedManifest = updatedManifest
  do {
    try saveWorkspaceVocabularyCorrection(alias: "BadParser", canonical: "", in: workspaceURL)
    preconditionFailure("Invalid workspace correction was accepted")
  } catch PersonalVocabularyError.invalidCorrection { }
  expectTextRegression(try Data(contentsOf: workspaceURL.appendingPathComponent(".linea-vocabulary.json")) == preservedManifest)
  let workspaceVocabularyURL = workspaceURL.appendingPathComponent(".linea-vocabulary.json")
  try Data("not json".utf8).write(to: workspaceVocabularyURL)
  do {
    try saveWorkspaceVocabularyCorrection(alias: "BadParser", canonical: "GoodParser", in: workspaceURL)
    preconditionFailure("Corrupt workspace vocabulary was overwritten")
  } catch is DecodingError { }
  expectTextRegression(try Data(contentsOf: workspaceVocabularyURL) == Data("not json".utf8))
  try preservedManifest.write(to: workspaceVocabularyURL)
  try savePersonalVocabularyCorrection(alias: "Tablas", canonical: "Typeless", to: directory.appendingPathComponent("other/personal.json"))
  expectTextRegression(try Data(contentsOf: workspaceURL.appendingPathComponent("package.json")) == package)
  expectTextRegression(try Data(contentsOf: workspaceURL.appendingPathComponent("composer.json")) == composer)
  expectTextRegression(try Data(contentsOf: workspaceURL.appendingPathComponent(".linea-vocabulary.json")) == preservedManifest)

  // Priority preservation, optional phonetics round-trip, CJK pinyin fuzzy matching, and Latin fuzzy matching.
  let phoneticURL = directory.appendingPathComponent("phonetic-personal.json")
  let phoneticJSON = Data("""
  {
    "terms": [
      { "canonical": "VelaNova", "aliases": ["Vela nova"], "phonetics": ["wei la nuo wa", "wei la na wa"] },
      { "canonical": "NovaLoom", "aliases": ["Nova loom"], "phonetics": ["nuo wa lu mu", "诺瓦卢姆"] },
      { "canonical": "AlphaOcean", "aliases": [] },
      { "canonical": "GraphDeck", "aliases": [] },
      { "canonical": "AirBridge", "aliases": [], "phonetics": ["ai er bu li ji"] },
      { "canonical": "PlayForge", "aliases": [] },
      { "canonical": "Paywall", "aliases": [] }
    ]
  }
  """.utf8)
  try phoneticJSON.write(to: phoneticURL)
  let loadedPhonetics = try loadPersonalVocabulary(from: phoneticURL)
  precondition(loadedPhonetics.map(\.canonical) == ["VelaNova", "NovaLoom", "AlphaOcean", "GraphDeck", "AirBridge", "PlayForge", "Paywall"], "personal vocabulary preserves priority order")
  precondition(loadedPhonetics[0].phonetics == ["wei la nuo wa", "wei la na wa"])
  let afterCorrection = try savePersonalVocabularyCorrection(alias: "Vela N", canonical: "VelaNova", to: phoneticURL)
  precondition(afterCorrection.first?.canonical == "VelaNova" && afterCorrection.first?.phonetics == ["wei la nuo wa", "wei la na wa"], "saving alias preserves priority and phonetics")

  // CJK pinyin fuzzy matches catch real accented transliterations without hardcoding every homophone.
  let cjkPhoneticCases: [(String, String)] = [
    ("比如说维拉诺瓦这个功能", "比如说VelaNova这个功能"),
    ("我们看下微拉那哇的配置", "我们看下VelaNova的配置"),
    ("伟拉洛瓦今天上线", "VelaNova今天上线"),
    ("维拉诺娃和微拉纳瓦都要查", "VelaNova和VelaNova都要查"),
    ("检查诺瓦卢姆和诺娃路木服务", "检查NovaLoom和NovaLoom服务"),
    ("洛瓦鲁姆和诺瓦鹿木日志", "NovaLoom和NovaLoom日志"),
    ("调用艾尔布里吉接口", "调用AirBridge接口"),
  ]
  for (input, expected) in cjkPhoneticCases {
    expectTextRegression(applyWorkspaceVocabulary(to: input, entries: loadedPhonetics), expected)
  }

  // Adversarial everyday Chinese phrases must never false-positive into phonetic vocabulary entries.
  let cjkSafeProse = [
    "账号被拉黑了需要处理",
    "他被拉来了现场",
    "我本来拿了两个方案",
    "别拉那了先看这里",
    "这趟白来了吧",
    "为了那事不用管",
    "给了那个再确认",
    "背了那了一遍",
    "不要忘了提交代码",
    "本来就了不起",
    "进度条被拉满了",
    "人都被拉走了",
    "门被拉住了打不开",
  ]
  for sentence in cjkSafeProse {
    expectTextRegression(applyWorkspaceVocabulary(to: sentence, entries: loadedPhonetics), sentence)
  }

  // Latin phonetic fuzzy matches catch close misspellings while keeping inflections, paths, and unrelated words safe.
  let latinFuzzyCases: [(String, String)] = [
    ("Check AlphOcean and AlphaOcen status", "Check AlphaOcean and AlphaOcean status"),
    ("Open GrafDeck dashboard", "Open GraphDeck dashboard"),
    ("Deploy Vela Nava and Velanova", "Deploy VelaNova and VelaNova"),
    ("Check Novaloomm and Nova Lomm", "Check NovaLoom and NovaLoom"),
    ("Update Paywalls and GraphDecks plural", "Update Paywalls and GraphDecks plural"),
    ("Check payroll and payload and application", "Check payroll and payload and application"),
    ("Open src/GrafDeck/main.swift and GrafDeck_v2", "Open src/GrafDeck/main.swift and GrafDeck_v2"),
  ]
  for (input, expected) in latinFuzzyCases {
    expectTextRegression(applyWorkspaceVocabulary(to: input, entries: loadedPhonetics), expected)
  }
  // Exact alias wins over fuzzy match and does not double-trigger.
  expectTextRegression(
    applyWorkspaceVocabulary(to: "Vela nova 和维拉诺瓦", entries: loadedPhonetics),
    "VelaNova 和VelaNova"
  )

  // Round 1 regressions: Bundle-ID & Chinese macOS terminal/chat/IDE classification, Layer B everyday English protection,
  // Layer A missing Mandarin finals + ü preservation + unspaced pinyin + 3-char common-bigram guard.
  expectTextRegression(!paragraphFormattingAllowed(appName: "终端"))
  expectTextRegression(!paragraphFormattingAllowed(appName: "Ghostty"))
  expectTextRegression(!paragraphFormattingAllowed(appName: "CustomName", bundleIdentifier: "com.apple.Terminal"))
  expectTextRegression(isCodeEditorApp(appName: "Unknown", bundleIdentifier: "com.microsoft.VSCode"))
  expectTextRegression(isChatApp(appName: "微信"))
  expectTextRegression(isChatApp(appName: "Unknown", bundleIdentifier: "com.tencent.xinWeChat"))
  expectTextRegression(normalizedChatSingleSentencePunctuation("后天上午十点开会吧。"), "后天上午十点开会吧")
  expectTextRegression(normalizedChatSingleSentencePunctuation("为什么这个接口会超时呢？"), "为什么这个接口会超时呢？")
  expectTextRegression(normalizedChatSingleSentencePunctuation("太好了！"), "太好了！")
  expectTextRegression(normalizedChatSingleSentencePunctuation("第一句。第二句。"), "第一句。第二句。")

  // Everyday English phrases must NEVER be corrupted by Layer B fuzzy matching against built-in defaultTechLexicon!
  let safeEnglishPhrases = [
    "The election result is premier news",
    "Download from Google Play and check data log",
    "Store it in a fast app with code preview",
    "Check file base and test light with click mouse",
    "Read the spring book in story box and wind sure",
    "Use Tailwind CSS for styling",
  ]
  for phrase in safeEnglishPhrases {
    expectTextRegression(applyWorkspaceVocabulary(to: phrase, entries: defaultTechLexicon), phrase)
  }
  // Symmetric inflection guard: lowercase scraped "settings"/"services" must not corrupt singular words.
  let pluralEntries = [
    WorkspaceVocabularyEntry(canonical: "Settings"),
    WorkspaceVocabularyEntry(canonical: "Services"),
    WorkspaceVocabularyEntry(canonical: "settings"),
  ]
  expectTextRegression(applyWorkspaceVocabulary(to: "check setting and service", entries: pluralEntries), "check setting and service")

  // Layer A unspaced pinyin, ü preservation, missing finals (ong/iao/iu), and 3-char common-word guard.
  let cjkRound1Entries = [
    WorkspaceVocabularyEntry(canonical: "VelaNova", phonetics: ["weilanuowa"]),
    WorkspaceVocabularyEntry(canonical: "LvXiong", phonetics: ["lv xiong iao"]),
    WorkspaceVocabularyEntry(canonical: "Velas", phonetics: ["wei la si"]),
    WorkspaceVocabularyEntry(canonical: "MaxOS", phonetics: ["ma ke si"]),
  ]
  expectTextRegression(applyWorkspaceVocabulary(to: "检查维拉诺瓦配置", entries: cjkRound1Entries), "检查VelaNova配置")
  expectTextRegression(applyWorkspaceVocabulary(to: "未来是美好的", entries: cjkRound1Entries), "未来是美好的")
  expectTextRegression(applyWorkspaceVocabulary(to: "这码可是对的", entries: cjkRound1Entries), "这码可是对的")

  // Round 2 regressions: closed-set Mandarin syllable DP splitter (tian+an+men, ying+er+ke, yong+you+yun, nv+er+guo) + short English safety.
  let cjkRound2Entries = [
    WorkspaceVocabularyEntry(canonical: "TianAnMenApp", phonetics: ["tiananmen"]),
    WorkspaceVocabularyEntry(canonical: "YingErKeSDK", phonetics: ["yingerke"]),
    WorkspaceVocabularyEntry(canonical: "YongYouYunKit", phonetics: ["yongyouyun"]),
    WorkspaceVocabularyEntry(canonical: "NvErGuoApp", phonetics: ["nverguo"]),
  ]
  expectTextRegression(applyWorkspaceVocabulary(to: "打开天安门应用", entries: cjkRound2Entries), "打开TianAnMenApp应用")
  expectTextRegression(applyWorkspaceVocabulary(to: "接入婴儿科接口", entries: cjkRound2Entries), "接入YingErKeSDK接口")
  expectTextRegression(applyWorkspaceVocabulary(to: "配置用友云服务", entries: cjkRound2Entries), "配置YongYouYunKit服务")
  expectTextRegression(applyWorkspaceVocabulary(to: "启动女儿国页面", entries: cjkRound2Entries), "启动NvErGuoApp页面")
  let round2ShortEnglish = "We can see the next shift demo nation strike strip clause reacts raw map"
  expectTextRegression(applyWorkspaceVocabulary(to: round2ShortEnglish, entries: defaultTechLexicon), round2ShortEnglish)

  // Round 3 regressions: Pangu spacing after ASCII slash tokens (CI/CD, A/B, feature/login) + ellipsis preservation in chat.
  expectTextRegression(formattedCJKSpacing("今天把CI/CD流程和Xcode16配置好"), "今天把 CI/CD 流程和 Xcode16 配置好")
  expectTextRegression(formattedCJKSpacing("A/B测试的QPS提升50%"), "A/B 测试的 QPS 提升 50%")
  expectTextRegression(formattedCJKSpacing("切到feature/login分支用Swift跑测试"), "切到 feature/login 分支用 Swift 跑测试")
  expectTextRegression(formattedCJKSpacing("查看docs/中文/README.md文档"), "查看 docs/中文/README.md 文档")
  expectTextRegression(normalizedChatSingleSentencePunctuation("好的..."), "好的...")

  // P0-12 crash regression: stray Unicode combining marks / non-aligned UTF-16 boundaries in list formatters must never crash.
  for adversarialList in [
    "1. \u{0301}第一项 2. \u{0301}第二项",
    "第一，\u{0301}核对需求 第二，\u{0301}提交代码",
    "总结：1. a\u{0301} 2. b\u{0301}",
    "\u{0301}1. alpha 2. beta",
  ] {
    let formatted = formattedTranscript(adversarialList, paragraphBreaks: true)
    expectTextRegression(!formatted.isEmpty)
  }

  // Pause-punctuation suppression & PunctuationStyle regressions (.smart / .spaceOnPause / .none) + chunk boundary smoothing.
  expectTextRegression(formattedTranscript("我把。这个接口的，代码改好了。"), "我把这个接口的代码改好了")
  expectTextRegression(formattedTranscript("其中。还有另一个问题。"), "其中还有另一个问题")
  expectTextRegression(formattedTranscript("请保留“我把，它放这里”原话。"), "请保留“我把，它放这里”原话")
  expectTextRegression(
    formattedTranscript("另外，这些内容的话，需要解决一个问题。其中还有另一个问题。", punctuationStyle: .spaceOnPause),
    "另外 这些内容的话 需要解决一个问题 其中还有另一个问题"
  )
  expectTextRegression(
    formattedTranscript("今天把v0.4.0的src/main.swift和3.14改好了，可以发布吗？", cjkLatinSpacing: true, punctuationStyle: .spaceOnPause),
    "今天把 v0.4.0 的 src/main.swift 和 3.14 改好了 可以发布吗？"
  )
  expectTextRegression(
    formattedTranscript("支持三个环境：1开发，2测试，3生产。", punctuationStyle: .spaceOnPause),
    "支持三个环境：\n1. 开发\n2. 测试\n3. 生产"
  )
  expectTextRegression(
    formattedTranscript("另外，这些内容的话，需要解决一个问题。", punctuationStyle: .none),
    "另外这些内容的话需要解决一个问题"
  )
  expectTextRegression(
    formattedTranscript("检查v0.4.0的3.14参数，然后发布。", cjkLatinSpacing: true, punctuationStyle: .none),
    "检查 v0.4.0 的 3.14 参数然后发布"
  )
  expectTextRegression(
    formattedTranscript("check v0.4.0, then run 3.14 test.", punctuationStyle: .none),
    "check v0.4.0 then run 3.14 test"
  )
  expectTextRegression(mergedTranscriptParts(["我今天想把。", "这个接口改好。"]), "我今天想把这个接口改好。")
  expectTextRegression(mergedTranscriptParts(["第一句说完了。", "第二句也说完了。"]), "第一句说完了。第二句也说完了。")

  print("PASS: text regression tests")
}

#if TEXT_REGRESSION_STANDALONE
@main
private struct TextRegressionRunner {
  static func main() throws {
    try runTextRegressionTests()
  }
}
#endif
