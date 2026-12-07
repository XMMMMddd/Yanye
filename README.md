# 砚页（YanYe）— Academic & AI Edition

> 专为 macOS 打造的原生 LaTeX 写作与数学排版编辑器 —— 轻量、流畅、离线可用。
> 当前分支（`academic-ai`）为学术写作与 AI 协同增强发行版，额外内置完整的 `academic-writing` 审稿检查套件与 `yanye` CLI / MCP AI 桥接。

**砚页**采用 Swift、AppKit、SwiftUI 与 PDFKit 原生构建，将章节大纲与项目文件树、源稿编辑区与真实 PDF 预览整合在一个清晰的三栏工作区中。内置面向学术写作的数学公式就地预览、LaTeX Suite 快捷输入与双向 SyncTeX 定位，同时完整兼容你熟悉的 VS Code / LaTeX Workshop 写作快捷键。

---

## 核心特性

- **原生三栏工作区**：左侧支持「大纲」与项目「文件」视图切换；中间为流畅的原生 LaTeX 源稿编辑器；右侧由 PDFKit 实时展示排版结果，并自动统计整份 PDF 的中英文总字数（汉字逐字、其他文字按词统计）。
- **公式就地渲染与浮动预览**：
  - 独占行的块公式可在源稿中直接渲染显示，点击展开源码并在下方同步预览，离开后自动收起；
  - 光标进入行内或块公式时自动弹出紧凑浮动公式预览，离线使用 [KaTeX 0.19.1](https://github.com/KaTeX/KaTeX/releases/tag/v0.19.1) 渲染，并自动读取文稿及引用文件中的 `\newcommand`、`\DeclareMathOperator` 等自定义宏。
- **高效数学输入**：内置 272 条参考 [Obsidian LaTeX Suite](https://github.com/artisticat1/obsidian-latex-suite) 的数学输入规则（如 `mk`、`dm`、`//`、`@a`、`pmat` 等），支持可视化试运行、自定义规则、以及按正文/行内公式/块公式/特定环境（如 `align`、`proof`）精确生效。
- **智能补全与结构检查**：输入 `\`、`\begin{`、`\ref{`、`\cite{` 或 `\includegraphics{` 时自动提示语法与参数；同时扫描项目内的自定义命令、环境、标签、BibTeX 文献键和相对文件路径，并实时标示常见花括号与环境配对错误。
- **多文件项目与双向 SyncTeX**：支持 `% !TEX root = ../main.tex` 与 `% !TEX program = ...` 指令，默认使用 `latexmk (XeLaTeX)` 自动处理参考文献与多轮编译，支持源码与 PDF 双向快速定位，失败时可从日志直接跳回报错行。
- **开箱即用的学术模板**：内置「中文论文模板」（含 `elegantpaper.cls`、`references.bib` 与 `figures/`）、「学术论文」、「数学笔记」和「空白文稿」，无需联网即可创建完整项目。
- **贴合 macOS 的视觉与键位体验**：支持浅色 / 深色 / 跟随系统外观，在 macOS 26 Tahoe 上自动呈现原生液态玻璃（Liquid Glass）视觉层次（并完整兼容降低透明度与 macOS 14–15）；支持直接导入本机 VS Code 键位与两段式快捷键。
- **内置学术写作检查与工作区 Skill（`academic-ai` 发行版专属）**：集成 19 项本地学术审稿检查器（套话与防御性措辞、结论强度、段落结构、术语表一致性、缩写首次定义、公式记号、图表引用、BibTeX 匹配与投稿格式等），点击结果即可在源稿中精准跳转高亮，并支持一键将 `academic-writing` 与 `yanye-editor` Skill 引入工作目录。
- **AI 编辑器双向联动（CLI & MCP）**：应用运行时开放本地安全 Socket 接口，配合内置的 `yanye` 命令行与标准 stdio **MCP Server**（`yanye mcp`），让 Claude Code、Codex、Antigravity、Cursor 等 AI 工具直接读取光标与选区、以支持 `⌘Z` 撤销的方式改稿、触发排版并同步显示检查结果。

---

## 系统要求与安装

### 系统要求

- **系统版本**：macOS 14.0（Sonoma）或更新版本（支持 Apple Silicon 与 Intel）
- **TeX 排版环境**：编辑源码与数学预览完全离线运行；如需编译生成 PDF，请确保本机已安装任意 TeX 发行版（推荐 [MacTeX](https://www.tug.org/mactex/) 或 [BasicTeX](https://www.tug.org/mactex/morepackages.html)）。砚页会自动在 `/opt/homebrew/bin` 与 `/Library/TeX/texbin` 中查找 `latexmk`、`xelatex` 等工具。

### 安装方式

1. **下载安装包（推荐）**：前往 [GitHub Releases](https://github.com/XMMMMddd/Yanye/releases) 下载最新的 `.dmg` 镜像，打开后将「砚页」拖入「应用程序」文件夹即可。
2. **从源码构建**：参阅下方 [本地构建](#本地构建) 章节。

---

## 快速上手

1. **新建或打开文稿**：打开「砚页」后会进入文稿导航窗口。你可以从「模板」中一键创建「中文论文模板」或「学术论文 / 数学笔记」，也可以按 `⌘O` 打开已有项目的 `.tex` 主文件，或按 `⌘N` 新建空白文稿。
2. **流畅编写与数学输入**：在正文输入 `mk` 快速插入行内公式 `$...$`，输入 `dm` 插入块公式；遇到 `\` 命令时用 `Tab` / `Return` 采纳补全并跳转占位参数。
3. **排版与双向跳转**：按 `⌘⇧↩`（或点击工具栏「排版」）编译生成 PDF。在源稿按 `⌘⌥W` 可定位到 PDF 对应位置；双击 PDF 正文（或按住 `⌘` 单击）即可跳回源稿对应行。
4. **导出成果**：排版完成后，按 `⌘E` 即可将 PDF 导出到指定位置。

---

## 常用功能与快捷键

### 写作与排版

| 功能 | 快捷键 / 操作 |
| --- | --- |
| 新建 / 打开 / 保存 / 导出 PDF | `⌘N` / `⌘O` / `⌘S` / `⌘E` |
| 排版并刷新 PDF | `⌘⇧↩`、`⌘⇧L`、`⌘⌥B` 或工具栏「排版」 |
| 选择排版方案 | `⌘⌥⇧L` |
| 从源稿定位到 PDF | `⌘⌥W`（或 `⌘⌥J`） |
| 从 PDF 定位到源稿 | 双击 PDF 正文，或按住 `⌘` 点击 |
| 显示 / 隐藏文稿导航栏 | `⌘B`（或点击工具栏左侧边栏图标） |
| 快速打开项目文件 / 命令面板 | `⌘P` / `⌘⇧P` |
| 查找 / 替换 / 跳转行 | `⌘F` / `⌘⌥F` / `⌃G` |
| 切换行注释 / 格式化源码 | `⌥C` / `⌥⇧F`（需本机 `latexindent`） |
| 表格插入换行与 `&` | `⌘↩` |
| 用 `\textbf{}` 包裹选区 | 先按 `⌘L`，再按 `⌘B` |
| 打开 LaTeX 输入规则 | `⌘,`（菜单栏「砚页 → LaTeX 输入规则」） |
| 打开键盘快捷键设置 | 先按 `⌘K`，再按 `⌘S` |
| 查看排版日志 / 清理构建缓存 | `⌘⌥⇧O` / `⌘⌥C` |
| 调整源稿字号 | 点击源稿栏字号，或 `⌘⌥=` / `⌘⌥-` / `⌘⌥0` |

> **小提示**：首次启动时，砚页会自动读取本机 VS Code 的全局 `keybindings.json` 与 `LaTeX` 配置档并映射支持的操作；你也可以在「快捷键设置」中搜索命令、录制单键或两段式快捷键，或重新导入其他键位文件。

### 数学输入速查

| 输入 | 效果 | 说明 |
| --- | --- | --- |
| `mk` / `dm` | `$ $` / `$$ ... $$` | 插入行内或块级数学公式；在空公式内按 `⌫` 可成对删除定界符 |
| `@a` / `@t` | `\alpha` / `\theta` | 希腊字母速记（更多映射可在 `⌘,` 中查看） |
| `xsr` / `xcb` / `_` | `^{2}` / `^{3}` / `_{}` | 快速输入上下标模板 |
| `sq` / `//` | `\sqrt{}` / `\frac{}{}` | 插入根号或分式，按 `Tab` 切换参数 |
| `x/y` 后按 `Tab` | `\frac{x}{y}` | 将光标前的表达式直接排成分式 |
| `par` 后按 `Tab` | `\frac{\partial }{\partial }` | 插入偏导数模板 |
| `dint` / `pmat` / `iden3` | 定积分 / 括号矩阵 / 三阶单位阵 | 常用算子与矩阵快速生成 |
| `Tab` / `↩`（对齐环境内） | 插入 `&` / `\\` 并换行 | 在 `align`、`align*`、`aligned` 等环境中自动对齐辅助 |

---

## 进阶说明

- **多文件与编译指令**：在子文件顶部写 `% !TEX root = ../main.tex` 可关联主文件；支持 `% !TEX program = pdflatex`、`xelatex`、`lualatex` 等常见指令。在工具栏「排版方案」中也可手动切换 `latexmk`（支持 pdfLaTeX / XeLaTeX / LuaLaTeX）、单次 `XeLaTeX` 或 `XeLaTeX → Biber → XeLaTeX → XeLaTeX`。
- **补全与提示快捷键**：默认使用 `⌃Space` 触发补全、`⌘⇧Space` 查看参数提示。若与系统输入法快捷键冲突，可在「快捷键设置」中修改或通过菜单栏「编辑」调用。
- **外观与字号**：默认跟随 macOS 系统深浅外观，也可在菜单栏「显示 → 外观」单独指定浅色或深色模式。

---

## 学术写作检查与 AI 联动（`academic-ai` 发行版）

### 1. 在编辑器内直接运行检查 & 引入工作区 Skill

按 `⌘⇧A`（或点击工具栏「学术检查」按钮 / 菜单栏「学术与 AI」）打开右侧学术检查工作台：

- **一键运行 19 项学术体检**：支持切换「主文稿项目」或「当前文件」，提供「常用体检」「语言与结构」「公式与引用」「全部检查」预设与自定义勾选；检查术语一致性时可自动发现项目中的术语表 JSON（如 `glossary.json`）。点击任意检出条目即可在源稿中跳转到对应文件与行号。
- **按检查项 / 单条问题复制 AI 提示词**：砚页本身不内置或调用大模型，而是支持针对任意单项检查、当前已选检查或单条待复核结果一键复制结构化提示词（自动附带对应 `references/*.md` 规范路径、检出片段、周边上下文及 `yanye` 联动指令），直接粘贴给 Claude Code、Codex、Antigravity、Cursor 等外部 AI Harness 运行。
- **引入 Skill 到工作目录**：点击「引入到工作目录」可将内置的 `academic-writing` 与 `yanye-editor` 写入项目的 `.agents/skills/` 和/或 `.claude/skills/`，让在工作目录下运行的 AI Agent 自动获得审稿规范、本地 Python 检查脚本与砚页操作指南。

### 2. 使用 `yanye` CLI 与 MCP 连接外部 AI 工具

在「学术与 AI → 安装 yanye 命令行与 AI 桥接」中可一键将命令行工具软链到 `~/.local/bin/yanye`，并复制 MCP 配置：

```json
{
  "mcpServers": {
    "yanye": {
      "command": "~/.local/bin/yanye",
      "args": ["mcp"]
    }
  }
}
```

常用命令行能力：

| 命令 | 作用 |
| --- | --- |
| `yanye context --json` | 获取当前光标行列、选中文本、所在章节、周边源稿与项目状态 |
| `yanye read --json` | 读取当前内存缓冲区内容（含未保存修改） |
| `yanye edit --start-line 10 --end-line 14 --text "..."` | 以支持 `⌘Z` 撤销的方式修改打开的缓冲区 |
| `yanye navigate --line 42` / `yanye open main.tex --line 42` | 跳转并高亮指定文件与行号 |
| `yanye compile --wait --json` | 触发排版并返回编译状态、首个报错位置与日志摘要 |
| `yanye sync-pdf` | 执行 SyncTeX 正向定位到 PDF 预览 |
| `yanye audit --preset recommended --show-in-app --json` | 运行学术检查并同步把结果展示在砚页检查面板 |
| `yanye install-skill [<dir>] --target agents\|claude\|both` | 从命令行引入 Skill 到指定工作目录 |

---

## 本地构建

确保已安装 **Xcode** 或 **Apple Command Line Tools**，在仓库根目录执行：

```bash
# 编译并生成应用到 dist/砚页.app
./build.sh

# 编译并同时打包 DMG 安装镜像到 dist/
./build.sh --dmg
```

### 运行测试

```bash
for t in Tests/run-*.sh; do "$t"; done
```

---

## 开源许可与致谢

- 源码与图标基于 [MIT 许可证](LICENSE) 开源。
- 数学公式离线渲染由 [KaTeX 0.19.1](Sources/YanYe/Resources/MathPreview/LICENSE) 提供支持。
- 数学片段输入习惯参考 [Obsidian LaTeX Suite](https://github.com/artisticat1/obsidian-latex-suite)。
- 内置中文论文模板来自 [latexcustom（版本 61b17b0）](https://gitee.com/jiahaomai152XMMMM/latexcustom/tree/61b17b0d6cadfa64e2601738913c2455383c42ab/)。
- 内置学术写作检查套件 `academic-writing` 基于 [Apache 2.0 许可证](Sources/YanYe/Resources/AcademicWritingSkill/LICENSE) 分发。
