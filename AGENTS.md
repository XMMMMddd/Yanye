# YanYe（砚页）开发文档与 AI 交接指南

## 开始工作与文档回写

- 接手仓库时先读根目录 `AGENTS.md`，再查看 `git status --short` 和目标模块。工作区可能包含用户或其他任务尚未提交的源码与资源，保留这些改动。
- **本文件是砚页开发文档的维护入口。所有新增、修改或删除的开发说明都必须写回根目录 `AGENTS.md`。** 涉及架构、入口、数据格式、快捷键语义、模块职责、构建、测试、发布或外部接口的变化，在同一次改动中更新相关段落，并移除失效说明。只在改动确实影响开发说明时更新对应段落。
- `README.md` 用于介绍产品、安装和使用。随应用分发的 `SKILL.md`、模板说明、提示词和第三方授权按各自的运行时或发行用途维护。涉及这些资源如何开发、打包及验证的说明写在本文件。
- 编辑 `.doc` 或 `.docx` 时使用本机 LibreOffice 修改、排版和保存。编写或修改 Python 分析、模拟、估计和示例脚本前，先读 `/Users/xmmm/.agents/skills/python-r-interactive/SKILL.md`。本地入口默认用顶层 `# %%`、显式参数和可复用计算模块，保留中间与结果变量供 VS Code 交互运行。用户明确要求服务器大规模并行模拟时才为该入口采用 CLI、受保护的主入口及进程池，同时保留本地交互示例。

## 技术栈与源码入口

砚页是面向 LaTeX 写作的原生 macOS 应用。学术审阅与 AI 功能自 0.8 起并入 `main`。AppKit 负责应用、窗口、菜单和文本编辑，SwiftUI 负责工作区与面板，PDFKit 负责 PDF 阅读。公式预览使用 WebKit 和随应用分发的离线 KaTeX。应用的部署目标是 macOS 14，Liquid Glass 在 macOS 26 起启用。构建使用当前机器架构和 Swift 5 语言模式，正式入口为根目录 `build.sh`。

以下 Swift 文件位于 `Sources/YanYe/`，CLI 单独位于 `Sources/YanYeCLI/main.swift`。

| 改动范围 | 入口与职责 |
| --- | --- |
| 启动、窗口、项目打开 | `App.swift` 中 `YanYeApp` 启动 `NSApplication`，`ApplicationController` 管理项目窗口、应用菜单、快捷键和 AI 桥接，`ManuscriptWindow` 持有一个 `Workspace`。 |
| 文稿导航与模板 | `DocumentLibrary.swift` 管理最近打开、收藏和 `ManuscriptTemplate`，`LibraryWindow.swift` 用 `NavigationSplitView` 实现文稿浏览。模板资源放在 `Resources/Templates/`，示例文稿为 `Resources/Example.tex`。 |
| 项目与文件状态 | `Workspace.swift` 管理活动文件、编译根、缓冲区、保存、定位、排版和审阅状态。`WorkspaceProject.swift` 负责项目发现、相对路径和项目状态 JSON。`WorkspaceBuffer.swift` 持有每文件的文本、上次保存内容、选区、展示状态及 `UndoManager`。`EditorSession.swift` 定义显示状态与行书签的锚点，并兼容旧的本机偏好。`ProjectFileTree.swift` 生成文件树。 |
| 工作区界面 | `WorkspaceView.swift` 组织大纲、文件、Git、源稿、PDF 和学术检查面板。`WorkspacePaneController.swift` 管理分栏布局、分隔线拖动和显隐过渡。`NativeViews.swift` 提供 `PaperPalette`、`PaneHeader`、`PaneStatusBar` 和 `PanelSearchField`。`LiquidGlass.swift` 统一 SwiftUI 与 AppKit 的浮层材质，`SourceTypography.swift` 管理源稿字体设置。 |
| 编辑器与按键 | `SourceEditor.swift` 用 `NSViewRepresentable` 接入 `ManuscriptTextView` 和 TextKit，协调视图与缓冲区同步。`SourceInputController.swift` 管理按键、输入法和扩展的优先级，`SourceEditing.swift` 实现编辑命令和原生替换。`Shortcuts.swift` 与 `ShortcutPanels.swift` 负责命令、录制、VS Code 导入和命令面板。`MathSnippetPanel.swift` 提供 LaTeX 输入规则的筛选、编辑与试运行界面。 |
| 解析、输入与补全 | `Manuscript.swift` 构建章节与大纲，`TeXStructure.swift` 提供结构解析，`TeXCompletion.swift` 建立索引，`EditorAssistance.swift` 管理补全和占位符。`MathInput.swift`、`MathSnippets.swift`、`MathDelimiters.swift`、`SourcePairDeletion.swift`、`TeXElementDeletion.swift` 负责数学输入及结构编辑。内置片段在 `Resources/LaTeXSuiteSnippets.json`。 |
| 折叠、行号与公式投影 | `SourceFolding.swift` 管理 TextKit 中的手动折叠和视觉投影，`EnvironmentFolding.swift` 绘制环境折叠控件，`SourceLineNumbers.swift` 绘制行号、书签和 Git 行差异。`ColoredComments.swift` 提供彩色注释规则。`EditorMath.swift` 连接解析与渲染，`MathPreview.swift`、`InlineMath.swift`、`InlineFormulaLayers.swift` 及各 `Inline*Projection.swift` 管理预览、引用与符号投影，`PreviewMacros.swift` 解析项目宏。 |
| 排版、PDF 和同步 | `Typesetting.swift` 调用 TeX 工具并解析 SyncTeX。`PDFPreviewSnapshot.swift` 保存配对的 PDF 字节和同步映射。`PDFPaper.swift` 管理 PDFKit 预览，`PDFSyncText.swift` 对齐源稿与 PDF 文字，`PDFTextStatistics.swift` 统计 PDF 文本。 |
| Git | `WorkspaceGit.swift` 协调工作区 Git 状态、操作与编辑器，`GitRepository.swift` 封装本机 Git 命令、状态与差异，`GitPanel.swift` 提供面板。 |
| 学术检查和 AI | `AcademicPanel.swift` 提供界面，`AcademicReviewProfile.swift` 读取检查项、预设和提示词，`AcademicAudit.swift` 定义报告和桥接安装，`ScholarWrite.swift` 负责项目 Skill。`MagpieClient.swift` 调用 Magpie 本机网关，`MagpieConnectionWindow.swift` 配置连接并测试文本往返。`AIBridge.swift` 提供本机 Socket，`Sources/YanYeCLI/main.swift` 实现 CLI 与 stdio MCP。 |

## 项目打开、状态与迁移

- `⌘O`、文稿导航和 `yanye open` 可打开项目文件夹或源文件。`ApplicationController.openWorkspace` 先识别已登记项目，再复用同一项目的窗口。打开目录时优先使用已登记的入口，其次使用含 `\documentclass` 的根目录 `main.tex`。有多个候选时，图形界面提供主文件选择。打开目录时还原最近活动文件，直接打开源文件时优先显示指定文件。
- 直接打开单个 `.tex` 仍可进入工作区。砚页查找祖先目录的 `.yanye/workspace.json`，也可借 `% !TEX root` 推断目录，否则使用源文件所在目录。区分**项目目录**、**项目入口**、**当前编译根**和**活动文件**。同一项目可有多个独立编译根，子文件、引用和 `% !TEX root` 可改变当前排版目标。调整路径逻辑时验证这四个概念。
- `.yanye/workspace.json` 由 `WorkspaceProject.State` 定义。当前版本为 `1`，含 `entry`、`activeFile`、`views`、`bookmarks`、`expandedFolders`。每个 `views` 项保存内容指纹、UTF-16 选区、滚动锚点与偏移、手动折叠和大纲折叠。每个书签保存号码、文件相对路径和行锚点。状态使用项目相对路径和原子写入，可随目录移动。改动格式时检查旧状态读取、迁移和异常数据处理。项目文件树跳过 `.yanye`、`.git`、`.agents` 和 `.claude`。
- 旧版 `EditorSession` 的本机偏好仍作为首次迁移或无项目状态的回退。外部改动导致文件指纹不匹配时，跳过可能偏移的选区、滚动和折叠。书签按行内容指纹定位，无法唯一确认时不恢复。保存当前视图前应确保编辑器已加载对应缓冲区，恢复折叠后再定位视口。外观、应用快捷键和最近打开仍由应用级偏好管理。
- 项目排版产物在 `.yanye/build/`，项目 Skill 在 `skill/`，更新替换的 Skill 副本备份到 `.yanye/Backups/`。每个主稿的学术审阅结果保留在其旁的 `<主文件名>.review.json`。Git 和补全使用项目目录定位相关内容。

## 编辑器维护要点

- `SourceInputController` 询问输入规则得到替换范围、内容和光标目标，统一经 `ManuscriptTextView.replace` 写入 NSTextStorage，接入当前 `WorkspaceBuffer` 的原生撤销。AI 改稿走 `Workspace.applyBridgeEdit` 和同一替换入口。使用 `NSRange` 和 UTF-16 与 AppKit 交互，检查中文、组合字符、CRLF、空行、文末、多选和输入法标记文本。
- `SourceEditor.Coordinator` 用 `editorRevision` 区分视图定位和缓冲区切换，用 `textRevision`、`textGeneration` 核对文本版本及异步结果。长文档优先处理可见范围，诊断、项目索引和部分公式解析走延迟或后台任务。切换文件和重载时同步选区、折叠、书签和滚动位置。添加操作时验证真实按键、撤销/重做及换文件后的表现。
- 上下方向键和翻页沿用 TextKit 的视觉行导航。落在自动换行行尾的空格后时，`ManuscriptTextView` 在 AppKit 提交选区时把光标移到尾随空格之前，使连续移动还能回到原先的横向列。测试用长行、短软换行、长行构成的文稿驱动上下键，检查行尾和恢复列位置。
- `SourceBrackets.swift` 复用 `TeXMathMap` 中已屏蔽注释和逐字内容的源码，按 UTF-16 位置为每一代 LaTeX 缓冲区建立括号索引。花括号、方括号、圆括号及 LaTeX 数学定界符按嵌套层级循环着色。单击或单独选中括号、将光标移至括号旁时，`SourceBracketLayoutManager` 依据源稿字形基线绘制配对底色和轮廓，保留原生选区、折叠与排版。长文稿在后台建立索引，着色范围随视口更新。
- 行内和陈列公式的源码通过 `SourceEditor.Coordinator` 按 `TeXMathMap` 的正文范围着色。变量、数字、LaTeX 命令、运算符和标点使用 `PaperPalette` 的浅深色配色，括号与注释的样式优先。颜色通过 TextKit 临时属性绘制。
- 左侧大纲显示 `\section`、`\subsection`、`\subsubsection` 及其星号形式。有 `\begin{document}` 时从正文开始识别，无正文起点的子文件从文件开头识别。章节扫描跳过注释、逐字内容和宏定义，编辑器折叠与 AI 上下文仍使用完整的正文标题列表。
- 手动章节和环境折叠由 `SourceFolding` 记录。公式、引用和转义符号投影是显示层，可按文本与设置重建。投影变化完全位于手动折叠范围内时跳过 TextKit 布局失效，避免折叠后首个可见行丢失字形。恢复折叠时避免把临时公式显示状态写进项目文件。跳转到折叠范围内时展开目标。
- 书签用 `⌘⌥0–9` 设置、`⌘0–9` 跳转。同一项目每个编号对应一个位置，同一行只保留最新编号。插删内容时调整锚点，行合并时保留后设书签，空号保留原有快捷键。`SourceLineNumbers` 的圆标与 `ManuscriptTextView` 的目标行提示联动，已打开且有有效 SyncTeX 的 PDF 可跟随。行号关闭时仍可显示书签。
- PDF 预览使用配对的 PDF 和 SyncTeX 快照，避免后台增量编译或外部重排把两者错配。正反向定位检查源稿版本、编译输出及请求是否已过时，不能确认的候选不应被当作定位成功。优先检查 `Tests/run-pdf-sync.sh` 与真实多文件文稿。
- `Typesetter` 从 TeX 的 `-file-line-error` 输出提取首个有源文件位置的错误。诊断随编译根保存，临时 `manuscript.tex` 映射到未命名缓冲区。源稿状态栏显示文件、行号和错误，行号旁显示红色标记。点击可打开对应文件、展开折叠并高亮错误行。源稿版本已变化时移除行标记并要求重新排版定位。没有源文件位置时打开排版日志。
- Git 使用本机 `git`。文件状态和行标记与当前活动缓冲区和文件路径关联，变更后刷新状态与差异。切换分支或丢弃更改等会影响源稿的操作要走现有工作区流程，检查脏缓冲区与磁盘文件的同步。

## 学术审阅、CLI 与 MCP

- 学术检查面板选择范围和主题，生成提示词交给外部 AI。报告 JSON 由 `AcademicAuditReport` 解码，包含 `targetPath`、`reviewedFiles`、可选的 `coverageNotes` 和 `findings`。条目 `id` 唯一，`line` 与 `endLine` 从 1 开始。`filePath` 优先使用相对项目的路径。工作区监听结果文件的变化，面板可定位、生成复核提示词和移除条目。
- ScholarWrite 独立维护。项目 `skill/integrations/yanye/` 中的 `review.json` 定义分组、检查项、预设和默认选项，`review.md`、`fix.md`、`batch-fix.md` 分别用于审阅、单条复核和批量修复。面板会监听配置变化，`yanye audit` 也读取项目配置。旧 Skill 缺少集成配置时使用打包的兼容资源，仓库来源为 `Packaging/LegacyScholarWriteReview/`。更新逻辑应保留本地 Skill 备份和现有独立 Git 副本的边界。
- 「学术与 AI → Magpie 连接…」使用 `http://127.0.0.1:<端口>/v1/models` 枚举文本模型，使用 `/v1/responses` 发送显式提供的文本并读取最终回复。默认端口为 `3425`。端口和模型 ID 写入应用偏好 `magpieGatewayPort`、`magpieTextModelID`，空模型 ID 表示使用网关列出的首个文本模型。模型凭据和上游路由由 Magpie 管理。连接测试只发送固定消息。
- `AIWriting.swift` 管理每个工作区的临时 AI 请求，`AIWritingRequest.swift` 定义 Magpie 输入、结构化响应、LaTeX 内容保护和 UTF-16 锚点，`AIWritingPopover.swift` 提供原位指令、预览和写回。源稿右键按选区提供学术润色、精简、翻译、自定义指令、推导或接写。菜单「学术与 AI → AI 写作或推导…」与命令面板用同一入口，可在快捷键面板自定义绑定。接写使用光标前文字和用户可选的同文件邻近公式，文字编辑只发送选区并用占位符保留数学环境、公式、标签及引用。回复可要求补充条件，数学结论用现有离线 KaTeX 预览并标注核验状态。
- `SourceEditor.Coordinator` 通过 TextKit 字符编辑通知更新 AI 目标和依据范围，外部重载复用 `Workspace` 的共同前后缀定位。文件切换只关闭预览，文件重命名移动锚点，删除文件使建议失效。结果在对应行显示标记，状态栏可从其他文件找回。使用前复核原文、目标及推导依据，过期建议仍可查看和复制。确认写回时调用 `ManuscriptTextView.replace`，插入或替换可一次撤销。工作区关闭时取消请求，建议不写入项目状态。
- AI 浮层与行旁标记使用发起时的选区或光标，推导结果仍可写到公式结束后的独立位置。浮层将 TextKit 的可见选区或插入点换算到窗口坐标，测量当前内容并根据源稿可见区和屏幕空间选择上下左右方向。通过状态栏找回屏外建议时，先显示原始选区。
- 独立公式折叠为渲染预览后，`SourceLineNumbers` 将公式内部的 AI 标记显示在公式首行的行号旁，浮层使用预览的可见位置。展开源码后标记回到原行，任务和写回锚点仍按原 UTF-16 范围跟踪。
- 「AI 推导…」是独立的源稿命令，可从「学术与 AI」、命令面板或 `⇧⌘D` 发起。它采用当前选区，或识别光标所在的完整公式。快捷键面板可重绑或清除。已有键位配置在缺少该命令且默认键位无冲突时补入 `⇧⌘D`。
- `AIWritingMathLayout.swift` 在模型回复解析时整理正文中的推导片段。主等式作为独立陈列公式，长等式链只按顶层等号拆行。主稿声明 `amsmath` 或 `mathtools` 时用 `aligned`，否则自动拆行使用基础 LaTeX `array`。结论开头完全重复输入等式的首步时省去重复右式，条件中的短公式保留行内形式。预览、复制和写回使用同一份 LaTeX，展开完整推导后主操作随之切换。插入以陈列公式收尾时，光标停在下一行，源稿可立即显示公式投影。
- AI 生成片段在还原原文保护占位符前兼容化 `\mathbb`。主稿可识别到提供该命令的宏包或显式定义时保留命令，否则使用基础 LaTeX 的 `\mathbf` 表示对应集合。预览、复制和写回共用转换结果。
- 外部 AI 控制编辑器的路径是客户端 → `yanye` CLI 或 `yanye mcp` → 应用的本机 Unix Socket → `Workspace`。Socket 默认位于 `~/Library/Application Support/YanYe/bridge.sock`，路径过长时使用 `/tmp/yanye-<uid>.sock`，权限为 `0600`。测试或并行运行实例时，客户端和服务端可用同一 `YANYE_SOCKET` 指向独立的短路径。
- `AIBridge.swift` 承接 `ping`、窗口列表、上下文、读写缓冲区、保存、打开与跳转、排版、PDF 同步及 Skill 操作。CLI 同时有可离线运行的 `audit` 等命令。MCP 使用 stdio JSON-RPC，现有握手版本见 `MCPServer.protocolVersion`，工具名和输入定义见 `MCPServer.toolDefinitions`。增改接口时一并核对应用端分派、CLI 参数和输出、MCP 工具定义、退出与错误行为，以及分发给外部 AI 的 `Resources/YanYeSkill/SKILL.md`。
- `build.sh` 将 CLI 打包到 `砚页.app/Contents/Helpers/yanye`。菜单和学术面板可安装 `~/.local/bin/yanye` 软链并复制 MCP 配置。本机辅助工具通过原生 Swift 和系统库实现。保留轻量、离线可用的应用底座，引入依赖、资源或运行时时测量 `.app` 和发行产物的体积变化。

## 构建、打包与验证

在仓库根目录运行下列命令。需要安装 Xcode 或 Command Line Tools，编译 Liquid Glass 代码需要含 macOS 26 API 的 SDK。部署目标仍由 `build.sh` 设为 macOS 14。TeX 排版和 PDF 同步测试需要本机 MacTeX 或 BasicTeX，按需准备 `latexmk`、对应引擎及 `synctex`。Git 和 ScholarWrite 相关测试需要本机 Git。

```bash
bash build.sh             # 生成 dist/砚页.app
bash build.sh --dmg       # 同时生成带版本与架构的 DMG
codesign --verify --strict 'dist/砚页.app'
du -sk 'dist/砚页.app'
```

- 打包脚本编译应用和 CLI、复制模板、字体、KaTeX 与 Skill、生成图标、执行本地 ad hoc 签名并替换旧应用包。版本、构建号、Bundle ID 和最低系统版本见 `Packaging/Info.plist`，图标入口为 `Packaging/DrawIcon.swift`。
- 砚页自 0.8 起采用 Apache License 2.0。打包时将 `LICENSE`、`NOTICE` 和数学输入规则的上游 MIT 许可复制到 `Contents/Resources/`，并随模板、KaTeX、字体和 ScholarWrite 保留各自的许可文件。
- GitHub 发布使用指向 `main` 上已验证提交的标签。0.8 Beta 使用 `v0.8.0-beta` 和 GitHub 的 **Pre-release** 标记。发布说明取自 `CHANGELOG.md` 对应版本。`build.sh --dmg` 生成 `dist/砚页-<版本>-macOS-<架构>.dmg`，上传资产使用 ASCII 文件名 `YanYe-<版本>-beta-macOS-<架构>.dmg`。上传前用 `hdiutil verify` 检查镜像，并挂载检查应用版本、可执行文件架构和签名。安装要求与下载入口维护在 `README.md`。
- `Packaging/stage-academic-writing.sh` 按固定提交打包 ScholarWrite，缓存位于 `.build/scholarwrite/`。初次构建缺缓存时需要连接上游。试用本机工作树的配置时可执行 `YANYE_SCHOLARWRITE_SOURCE="/path/to/scholarwrite" bash build.sh`。修改固定版本时检查资源许可、提示词、旧 Skill 回退和审阅测试。
- 测试入口为 `Tests/run-*.sh`。脚本直接编译相关 Swift 文件，部分测试生成独立 `.app` 以读取公式、字体或 Skill 资源。运行完整本地测试可在根目录执行 `for t in Tests/run-*.sh; do bash "$t" || exit; done`。检查空白错误用 `git diff --check`。

| 测试脚本 | 覆盖范围 |
| --- | --- |
| `Tests/run-block-formula-typing.sh` | 数学输入、真实按键、片段、撤销及编辑规则。 |
| `Tests/run-preamble-math.sh` | 导言区、行内数学解析与宏。 |
| `Tests/run-caret-animation.sh` | 光标绘制、连续输入和方向键重复时的定位、闲置渐隐与编辑器可见内容。可用 `--caret-input-only` 单独验证光标响应。 |
| `Tests/run-colored-comments.sh` | 公式源码配色、彩虹括号、配对高亮、注释配色、行号基线、输入法及居中跳转。 |
| `Tests/run-environment-folding.sh` | 章节、数学和环境折叠、嵌套、鼠标交互、文件末尾的宏闭合括号及双外观公式图层。 |
| `Tests/run-multi-root.sh` | 多编译根、项目文件切换、大文稿及文件操作。 |
| `Tests/run-pdf-sync.sh` | PDF 正反向同步、外部重排、快照、页面、滚动、侧栏分隔线和源稿滚动滑块的移动轨迹、Shift＋滚轮分栏调整，以及面板往返后的分栏宽度、缩放和阅读位置。 |
| `Tests/run-git-module.sh` | 仓库状态、暂存、提交、分支和行差异。 |
| `Tests/run-academic-bridge.sh` | ScholarWrite 更新、审阅报告读取、CLI 与桥接。 |
| `Tests/run-ai-writing.sh` | 源稿右键、公式和引用保留、推导和接写、长等式拆行与条件排版、跨文件等待、UTF-16 锚点、四向浮层定位、过期拦截及单次撤销。设置 `YANYE_AI_SCREENSHOTS` 可保存双外观窗口图。 |

项目状态或打开逻辑的改动应实测用文件夹和子文件进入同一工作区、关闭或退出后恢复，以及整体移动目录后的书签、折叠、活动文件、PDF 和同步。编辑器或 UI 改动按下方视觉规范验证。临时产物放在会话 `scratch/` 或系统临时目录，构建和发布产物由 `.build/` 与 `dist/` 承载。

## UI 与动效规范

### 原生容器与材质

- `ManuscriptWindow` 使用 AppKit 的统一 `NSToolbar`，macOS 26 起通过 `NSToolbarItem.style = .prominent` 强调排版按钮。`WorkspaceSplit` 将 SwiftUI 面板挂载到 `WorkspacePaneController`，导航和学术检查使用 `PaperPalette.sidebar` 底色与原生玻璃控件。主工作区的自定义页眉放在标题栏下方，可避免被系统的滚动边缘模糊覆盖。文稿导航窗口使用 SwiftUI 的 `NavigationSplitView`。
- `PaperPalette` 提供随外观变化的文字、强调色、选中态和内容底色。Liquid Glass 用于导航、操作控件和浮层。源稿正文、PDF 页面、模板卡片及审阅结果使用各自的内容底色。

| `LiquidGlass.swift` 入口 | 用法 | macOS 26 及以上 | macOS 14–15 | 开启「降低透明度」 |
| --- | --- | --- | --- | --- |
| `yanyeGlassSurface(in:interactive:)` | 字体按钮、PDF 控件组、搜索框。单个可交互表面按需启用 `interactive` | `.glassEffect(.regular…)` | `.regularMaterial` 与系统分隔色描边 | `PaperPalette.floating` 不透明底色 |
| `LiquidGlassContainerView` | 将相邻的独立玻璃表面分组，例如 Git 差异页的文件选择与比较范围。多个控件共用一块背景时使用一个玻璃表面 | `GlassEffectContainer` | 直接呈现子视图 | 直接呈现子视图，由子视图提供回退样式 |
| `yanyeProminentGlassButton()` | 复制审阅提示词、Git 提交等 SwiftUI 主要操作 | `.glassProminent` | `.borderedProminent` | `.borderedProminent` |
| `LiquidGlassSurfaceView` | AppKit 命令面板、补全候选和公式浮层。将内容挂到 `contentContainer` | `NSGlassEffectView` | `.popover` 材质的 `NSVisualEffectView` | `PaperPalette.floating` 不透明底色，响应系统设置变化 |
| `yanyeSoftTopScrollEdge()` | 大纲、文件、Git、学术检查等可滚动面板 | 顶部 `.soft` 滚动边缘效果 | 保持原有滚动行为 | 由系统适配 |

### 工作区布局与状态

- `PaneHeader`、`PaneStatusBar` 和 `PanelSearchField` 集中在 `NativeViews.swift`。导航和学术检查使用 `PaneHeader(translucent: true)`，让系统容器提供底色。搜索组件可接收 `FocusState` 绑定，文稿导航用它保留 `⌘F` 聚焦。
- 源稿页眉显示文件名、未保存标记和字体控件。底部状态栏显示排版状态、语法提示和操作反馈，状态菜单提供当前行列。PDF 页眉提供翻页和缩放，底部提供字数与 SyncTeX 提示。Git 差异页提供比较范围、提交文件选择和差异操作菜单，按 Esc 返回源稿。
- `WorkspacePaneController` 统一处理导航、PDF、学术检查和 Git 差异的面板可见性，按可见栏组合记住分栏宽度。`WorkspaceView.minimumWidth` 汇总宽度下限。窄窗口为新面板临时扩宽，空间允许时恢复原宽度。用户手动调整窗口大小后，以手动尺寸为准。Git 差异期间源稿视图保持挂载，PDF 暂时隐藏，退出后按 `showingPreview` 恢复。
- PDF 预览可见时，指针位于源稿栏内可按住 Shift 滚动来移动两栏间的分隔线。`WorkspacePaneController` 在本窗口拦截该手势，与拖动分隔线共用宽度限制和记忆，兼容 AppKit 将 Shift＋纵向滚轮报告为横向输入的情况。
- `PaperView` 和 `SourceEditor` 在改变分栏宽度前记录阅读锚点，随宽度变化恢复锚点。PDF 保留手动缩放，适合宽度模式随当前宽度计算，页码和缩放读数在布局落定后发布。显式翻页、缩放、定位或更换 PDF 会清除旧 PDF 锚点。正文版本或选区改变以及用户开始滚动时放弃恢复旧源稿位置。

### 动效与动态尺寸

- SwiftUI 布局和状态过渡使用无回弹的系统 `.smooth` 预设。新动效禁止自设 `duration`、`extraBounce` 和贝塞尔曲线。文本和数字分别使用 `.contentTransition(.opacity)` 与 `.contentTransition(.numericText())`。通过 `@Environment(\.accessibilityReduceMotion)` 读取「减弱动态效果」，开启时向 `withAnimation` 或 `.animation` 传 `nil`。
- 切换工作区面板时先算出最终栏宽，再用 `CADisplayLink` 采样 `Spring.smooth`。各栏在同一帧更新，合计占满可用宽度。侧栏内容按固定宽度滑入裁剪区域，PDF 显隐时也使用裁剪。快速反向切换从当前可见位置出发。最后一帧直接落在目标宽度，后续无需调整分隔线。窄窗扩缩、后台和「减弱动态效果」直接应用目标布局。
- `SourceScrollView` 在面板显隐动画期间保持原生滚动滑块的纵向位置和长度，隔离 TextKit 随源稿换行产生的中间高度估算。栏宽落定后，用系统 `.smooth` 将滑块过渡到当前滚动位置和文稿高度对应的状态。滚轮、滑块交互、编辑和文件切换交回 AppKit，「减弱动态效果」直接应用原生位置。
- Git 差异首处定位的任务随当前差异文件切换而取消。`EditorMotion` 用系统 `.smooth` 绘制补全和公式浮层的淡入。环境折叠动画先写入图层终态，临时覆盖层由 Core Animation 完成回调清理。
- 源稿光标的位置和尺寸与 TextKit 插入点同步绘制。输入或移动时立即显示实色光标，闲置后使用系统 `.smooth` 预设做透明度渐变。`SourceEditor` 把 SwiftUI 的辅助功能设置传给 `ManuscriptTextView`。减弱动态效果时，光标交回 AppKit 绘制。回归测试以按键事件驱动连续输入和方向键重复、反转，并检查实际显示的图层位置。
- 胶囊、徽章与分段控件由内容决定宽度。短标签使用 `.lineLimit(1)` 与 `.fixedSize()`，可能很长的字体名或文件名设截断上限并用帮助提示保留完整名称。字号、对齐方式、Git 计数或 PDF 页码改变时，在状态变更处和相关玻璃容器上使用同一系统预设；影响相邻控件位置时也在 `PaneHeader` 层绑定该过渡。

### 视觉验收与回归

可见界面改动须在交付前通过真实窗口或视图渲染出图，并逐张核验浅色（`.aqua`）与深色（`.darkAqua`）的 Retina 图像。自绘内容须包含 `CALayer` 子图层，检查图标、中英文、数字和行内公式的基线、水平间距、行高与对比度。对齐自绘字形时，可用 `CTLineGetBoundsWithOptions(..., .useGlyphPathBounds)` 取得实际墨迹边界。

1. 运行 `bash build.sh`，打开 `dist/砚页.app`。工作区可用临时项目，以 `Sources/YanYe/Resources/Example.tex` 为主稿，再加入子稿、带改动的 Git 文件和一份有效的审阅报告。排版后检查源稿与 PDF 的显示和定位。
2. 在应用的「视图 → 外观」切换浅色和深色。按改动范围检查文稿导航、工作区、学术检查、Git 差异、快捷键、输入规则、命令面板、字体弹层、补全及公式预览。改变字体、字号、PDF 页码或缩放比例，观察控件是否贴合内容，相邻控件是否平滑过渡，文字和图标是否清晰。
3. 手动缩放 PDF 并滚到页中，反复开关学术检查、大纲和 PDF，再进入 Git 差异并按 Esc 返回。确认同一面板组合恢复原分栏宽度、缩放、阅读位置和源稿选区。用适合宽度模式复查，并快速反向切换以检查被打断的动画。将窗口缩窄，确认打开学术检查后各栏完整，关闭后窗口恢复原宽。涉及材质或动效时，分别开启系统的「降低透明度」与「减弱动态效果」复查。
4. 在解锁的桌面会话中截取真实窗口。自动化可用 `screencapture -x -o -l "$window_id" "$capture_path"`，其中 `window_id` 取待验收的 `NSWindow.windowNumber`。检查材质合成或 PDF 页面时使用窗口截图，视图缓存可能只包含背景或页面底色。临时脚本与截图放在系统临时目录或会话 `scratch/`。
5. 按上方测试表运行相关脚本。光标与公式输入测试依赖窗口焦点，锁屏或窗口失焦时先在解锁桌面上重跑。记录系统版本、外观、覆盖场景与失败项，以便复现。

AI 写作回归使用真实 `ManuscriptWindow` 和可控的模型回复，覆盖右键、跨文件写回、等待期间移动锚点、撤销以及过期建议。双外观核验可运行 `YANYE_AI_SCREENSHOTS="$(mktemp -d)" bash Tests/run-ai-writing.sh`，检查正文行旁标记、原位指令、润色差异和泰勒公式。联网验证用「Magpie 连接」配置模型，以临时文稿检查润色、积分、解方程和泰勒展开。

2026-12-10 的 Liquid Glass 重构在 macOS 27.3 完成浅色、深色共 26 张 Retina 窗口截图的核验，构建与签名检查通过。macOS 14–15 的回退样式尚未在对应系统上实测。

工作区分栏回归使用真实 `ManuscriptWindow`，覆盖审阅栏、大纲、PDF 和 Git 差异往返、快速反向切换、窄窗临时扩宽、手动缩放与适合宽度。解锁桌面并关闭「减弱动态效果」后运行 `YANYE_TEST_PANE_MOTION=1 bash Tests/run-pdf-sync.sh`，测试会将窗口置于前台，断言审阅栏开关时分隔线经过多个中间位置且单次移动没有反向，并检查大纲开关时长文稿的滚动滑块在换行期间保持稳定、随后平滑归位。视觉验收还应查看过渡中的画面和最终画面，尤其是空白 PDF 页和未保存文稿。

分栏过渡重构在 macOS 27.3 通过前台分栏轨迹、PDF 同步、环境折叠、公式输入和 Git 回归。用已排版文稿及未保存的中文模板核对了浅色、深色 Retina 窗口截图，并在未生成 PDF 时截取了侧栏关闭过程中的画面。
