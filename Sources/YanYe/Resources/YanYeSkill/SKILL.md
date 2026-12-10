---
name: yanye-editor
description: Interact with a running YanYe (砚页) macOS LaTeX editor instance via the `yanye` CLI or MCP server: inspect cursor/selection/outline, read or edit open buffers with undo support, navigate to files/lines, compile PDFs, sync to PDF, and prepare prompts for full-text academic review.
---

# 砚页编辑器 AI 交互指南（YanYe Editor Bridge）

当用户在工作区使用 **砚页（YanYe）** 编写 LaTeX 文稿时，优先通过 `yanye` 命令行（或 `yanye mcp` MCP 工具）与正在运行的编辑器保持同步，避免直接覆盖未保存缓冲区或让用户手动来回跳转。

## 常用 CLI 命令

若尚未安装到 `PATH`，可直接在应用包内调用：
`/Applications/砚页.app/Contents/Helpers/yanye`（或在砚页的「学术检查 → AI 交互配置」中一键安装到 `~/.local/bin/yanye`）。

| 命令 | 用途 |
| --- | --- |
| `yanye status --json` | 列出当前打开的砚页窗口、主文件、活动文件、修改状态、编译状态 |
| `yanye context --json` | 获取光标行列、当前选中文本、所在章节、光标附近源稿、项目文件与 PDF 统计 |
| `yanye read [--file PATH] [--start-line L1] [--end-line L2] --json` | 读取当前内存中的缓冲区内容（包含尚未保存的改动） |
| `yanye edit [--file PATH] (--start-line L1 --end-line L2 \| --selection \| --cursor) --text "..." --json` | 以支持 `⌘Z` 撤销的方式修改砚页中打开的源稿（长文本可用 `--stdin`） |
| `yanye open <path> [--line N] [--column M]` | 在砚页中打开文件并跳转光标 |
| `yanye navigate [--file PATH] --line N [--column M]` | 跳转到指定文件与行号并高亮提示 |
| `yanye compile [--wait] [--json]` | 触发 LaTeX 排版并返回编译状态、耗时、报错行号与日志摘要 |
| `yanye sync-pdf [--line N]` | 执行 SyncTeX 正向定位到右侧 PDF 预览 |
| `yanye audit <main-file> [--preset recommended\|language\|references\|submission\|all]` | 生成 AI 审阅提示词及项目结果文件路径 |

## 推荐协作流程

1. **先读上下文**：用户说“润色我选中的这段”或“看看这里哪里不对”时，先运行 `yanye context --json` 获取当前活动文件、选区文本或光标周边行。
2. **安全改稿**：对正在编辑的 `.tex` 文件改稿时，优先用 `yanye edit` 写入内存缓冲区（用户可随时在砚页里按 `⌘Z` 撤销），而不是绕开编辑器直接覆写磁盘。
3. **审阅与改稿先读规范**：审阅稿件或按审阅条目改稿前，务必先阅读 `academic-writing` Skill（`SKILL.md` 及对应 `references/*.md`）中对该检查项的具体要求，再结合磁盘上已保存的原文与上下文核对修改。将审阅结果写入提示词指定的项目文件，砚页会自动显示；得到改稿授权并确认问题解决后，从结果文件中移除对应条目，保留其余结论。

## MCP 配置

在支持 stdio MCP 的客户端（Claude Code / Claude Desktop / Cursor / Antigravity 等）中配置：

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
