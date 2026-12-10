# 砚页 YanYe

砚页是面向论文、学位文稿和数学笔记的原生 macOS LaTeX 编辑器。在同一个窗口里浏览章节、编辑公式、对照排版后的 PDF，也可以用中文模板开始写作。

> [!WARNING]
> **0.8 是 Beta 测试版，仍可能遇到不稳定或兼容性问题，不建议用于生产环境。** 请用有备份的文稿或项目副本试用。

**[下载 0.8 Beta](https://github.com/XMMMMddd/Yanye/releases/tag/v0.8.0-beta)** · [查看更新说明](CHANGELOG.md) · [使用手册](docs/guide.md) · [反馈问题](https://github.com/XMMMMddd/Yanye/issues/new/choose)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workspace-dark.png">
  <img src="docs/images/workspace-light.png" alt="砚页工作区，左侧显示章节大纲，中间显示含公式的 LaTeX 源稿，右侧显示排版后的 PDF">
</picture>

## 下载与安装

1. 在[发布页](https://github.com/XMMMMddd/Yanye/releases/tag/v0.8.0-beta)的 **Assets** 下载 Apple 芯片（M 系列，`arm64`）版 DMG。应用的最低系统版本为 **macOS 14 Sonoma**，本次 Beta 在 Apple 芯片和 macOS 27.3 上验证。Intel Mac 可尝试[从源码构建](AGENTS.md#构建打包与验证)。
2. 打开 DMG，把「砚页」拖到「应用程序」。安装包使用临时签名，未经 Apple 公证。从可信的 GitHub 发布页下载后，如果 macOS 拦截首次打开，可到「系统设置 → 隐私与安全性」查看该应用的「仍要打开」选项。
3. 源稿编辑和公式预览可离线使用。要编译 PDF，请安装 [MacTeX](https://www.tug.org/mactex/) 或 [BasicTeX](https://www.tug.org/mactex/morepackages.html)。默认排版方案需要 `latexmk` 和 `xelatex`。BasicTeX 可能需要另装工具及模板依赖的宏包。

## 第一次使用

1. 在文稿导航里新建「中文基础文稿」「中文论文模板」或「数学笔记」，也可以按 `⌘O` 打开已有的 `.tex` 文件或项目文件夹。
2. 在正文输入 `mk` 或 `dm` 插入行内或独立公式。输入 `\` 开始命令补全，按 `Tab` 跳到下一个参数。
3. 点击工具栏「排版」或按 `⇧⌘↩`。用 `⌥⌘W` 从源稿跳到 PDF 对应位置，双击 PDF 正文可跳回源稿，按 `⌘E` 导出 PDF。

## 写作功能

- **公式就地预览**。用离线 KaTeX 渲染行内和独立公式。点击独立公式可以展开源码，输入规则可编辑，也支持括号配对着色和常用数学片段。
- **多文件项目**。在大纲、文件和 Git 视图之间切换。项目可记住活动文件、书签、折叠和阅读位置，也可以比较、暂存和提交 Git 改动。
- **源码与 PDF 对照**。支持双向 SyncTeX、PDF 字数统计及编译错误行定位。按住 Shift 在源稿栏滚动可调整分栏宽度。
- **可选的学术检查和 AI**。使用 ScholarWrite 生成可回到原文的审阅结果，连接 Magpie 后可对选区润色、翻译、接写和推导。`yanye` CLI 和 MCP 也可连接外部 AI 工具。设置方法见[使用手册](docs/guide.md#学术检查与-ai)。

## 反馈与贡献

欢迎报告崩溃、排版异常和编辑问题。请附砚页版本、macOS 版本、芯片型号及复现步骤。排版问题请尽量提供可分享的最小 `.tex` 示例和日志。 [提交问题](https://github.com/XMMMMddd/Yanye/issues/new/choose)

构建、测试和源码入口见[开发文档](AGENTS.md)。砚页源码与图标自 0.8 起采用 [Apache License 2.0](LICENSE)。随附的 KaTeX、字体、数学输入规则、模板组件和 ScholarWrite 见[授权与致谢](NOTICE)。
