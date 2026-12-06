# LaTeX 可复用模板

基于 `elegantpaper` 文档类的中文学术论文模板，适用于医学/生物统计类研究报告。

本模板采用**单文件写法**：导言区、摘要、正文各章节、表格示例全部写在 `main.tex` 一个文件里，不按章节拆分成 `sections/*.tex` 等模块文件。

## 目录结构

```
latexcustom/
├── main.tex              # 主文档（导言区 + 摘要 + 全部正文 + 表格示例）
├── elegantpaper.cls      # 文档类文件
├── references.bib        # 参考文献数据库
├── Makefile              # 编译自动化
└── figures/              # 图片目录
```

## 使用方法

### 1. 克隆模板

```bash
git clone https://gitee.com/jiahaomai152XMMMM/latexcustom.git
cd latexcustom
git config --local core.hooksPath .githooks
```

每个克隆只需执行一次最后一行，即可启用提交和推送检查。检查会拒绝所有 `.pdf` 文件（扩展名大小写均可）和任意格式超过 5 MiB 的单个文件。推送时也会检查待上传的提交，包含后来已删除的大文件。PDF 可在本地正常编译和使用。

### 2. 编辑文档

所有内容都在 `main.tex` 中直接编辑：

- 修改文档信息区的标题、作者、日期；
- 摘要写在 `abstract` 环境内，关键词写在 `\keywords{}` 中；
- 正文按 `\section`、`\subsection`、`\subsubsection` 顺次往下写；
- 表格、图片、公式直接写在对应章节处，不再 `\input` 外部文件；
- 表格模板见 `main.tex` 文末「附录：常用表格模板」，取消注释即可使用；
- 图片放入 `figures/` 目录，用 `\includegraphics{figures/文件名}` 引用。

### 3. 编译

```bash
# 使用 Makefile
make

# 或直接使用 latexmk
latexmk -xelatex main.tex
```

#### 夜间阅读

运行 `make night` 生成 `main-night.pdf`，与默认的浅色 `main.pdf` 可以同时保留。夜间版使用深蓝灰纸面、灰蓝正文与公式（`#BAC2DF`）和淡紫标题，链接、引文和代码块也采用 [Catppuccin Mocha 色板](https://catppuccin.com/palette/#mocha)。

使用 XeLaTeX 和默认中文字体配置时，夜间版的正文、标题和摘要优先使用[思源黑体简体版](https://github.com/adobe-fonts/source-han-sans)（Source Han Sans SC）。如果系统未安装思源黑体，模板自动使用 CTeX 配置的黑体。

使用 XeLaTeX 时，夜间版的西文使用无衬线字体 TeX Gyre Heros，代码优先使用无衬线等宽字体 Fira Mono。

使用 XeLaTeX 和默认数学字体设置时，夜间版优先用 [CM Bright](https://ctan.org/pkg/cmbright) 排版公式中的拉丁变量和小写希腊字母，并用 [Lete Sans Math](https://ctan.org/pkg/lete-sans-math) 排版 `+`、`=`、`≤`、`∑` 和 `∫`。缺少相应字体时，这些字形会自动使用模板默认字体。

使用 Overleaf 或编辑器直接编译时，可以在 `main.tex` 的文档类选项里加入 `mocha`，编译得到深色 PDF。去掉该选项即可切回浅色。

```latex
\documentclass[lang=cn,11pt,a4paper,mocha]{elegantpaper}
```

插入的图片保留原有颜色，白底统计图也会保留白底。

### 4. 清理编译文件

```bash
make clean      # 清理中间文件
make distclean  # 清理所有生成文件
```

## 自定义命令

模板在导言区预定义了以下数学命令：

| 命令 | 含义 |
|------|------|
| `\E` | 期望 $\mathbb{E}$ |
| `\Var` | 方差 $\operatorname{Var}$ |
| `\Cov` | 协方差 $\operatorname{Cov}$ |
| `\tr` | 迹 $\operatorname{tr}$ |
| `\SE` | 标准误 $\operatorname{SE}$ |

## 表格模板

`main.tex` 文末附有三种常用表格模板：

1. **描述统计表** — 组间比较的典型格式
2. **模型性能比较表** — 多模型指标对比
3. **横排大表** — 列数较多时使用 `landscape` 环境

使用时取消对应注释，并把表格块移到正文需要的位置即可。

## 依赖

- TeX Live 或 MiKTeX（需包含 XeLaTeX）
- `elegantpaper` 文档类（已包含在仓库中）

## 许可证

MIT License

## 专有名词库

本模板不附带词库、词库快照或同步脚本。专有名词统一在 [biostatistics-terminology-bank](https://gitee.com/jiahaomai152XMMMM/biostatistics-terminology-bank) 维护，每条仅包含官方中文表达和官方英文表达，至少填写一个。

需要术语检查时，在学术写作工坊的「专有名词库 → 官方词库」中关联。词库的搜索、编辑、获取更新和提交优化均由插件完成；模板不复制词库，因此维护源更新无需再同步到模板仓库。
