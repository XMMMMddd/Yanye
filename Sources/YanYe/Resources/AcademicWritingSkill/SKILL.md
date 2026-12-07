---
name: academic-writing
description: 中英文学术论文、学位论文和投稿返修材料的撰写、润色、翻译与审阅。Use for academic writing, manuscript revision, translation, terminology and abbreviation checks, results and figure descriptions, and peer-review correspondence.
---

# 学术写作

按作者指定的语言、体裁和改动范围交付。采用作者已确认的术语、范文和项目约定。投稿格式以目标期刊对该文章类型的要求为准。没有特别指定文风时，用直接的动词说明谁对什么做了什么，写清读者理解这一步所需的条件。

## 从用户要拿到的东西开始

| 用户要求 | 做法与交付 |
| --- | --- |
| 起草或润色 | 读相关标题、上下段和事实依据，直接交付可用正文。轻校保留作者句式。要求实质修改时，可重写整段、调整内容归属，并同步受影响的指代和定义。 |
| 翻译 | 按目标语言重组句法。对照原文逐项核对主语、条件、否定、比较方向和不确定性。沿用已定译名、公式和引文键。按要求给出译文或双语对照。 |
| 审阅或查错 | 给出位置或短引文、具体问题和判断依据。规则命中后回到原文判断。只有用户要求改稿时才写回正文。[候选复核与全文审阅](references/review-and-revision.md) |
| 拟大纲或按大纲改写 | 拟大纲时说明每节要回答的问题和已有材料。改写时检查正文是否实际完成该任务，列出仍缺的证据。[结构规划与正文改写](references/review-and-revision.md#outline-and-body-revision) |
| 写投稿信、回审稿意见或核查投稿材料 | 回信按意见逐条对应，核对具体修改及所在版本。核查格式时先确定期刊、文章类型和投稿阶段。[信件与审稿](references/manuscript-and-correspondence.md#submission-and-revision-correspondence) · [投稿要求核对](references/journal-submission-conventions.md) |

## 按内容查阅

- **措辞、术语和缩写。** 核对同一概念的表达和首次定义。保留估计量与估计值等实质区别。普通操作尽量用动作和对象表述。[语言与术语](references/language-and-terminology.md)
- **句子和段落。** 一个段落完成一个论述任务。定义与公式、主张与依据、操作与必要条件可以在同一段。拆段时说清新的任务从哪里开始。[句法、段落与重复](references/sentences-paragraphs-repetition.md)
- **方法。** 按执行顺序写输入、操作、阈值与条件。同一步的输入边界交代一次，保留影响后续步骤的条件和要求给出的推导。[章节写法](references/manuscript-and-correspondence.md#manuscript-structure)
- **结果、图表与公式。** 核对每个数值对应的对象、比较组和场景。结果写到最后一项观察或不确定性即可。描述结果图时按分面说明有依据的比较，涉及检验效能时先核对第一类错误率。[结果与数字](references/results-numbers-notation.md) · [图表、公式与引用](references/figures-formulas-citations.md)
- **文件与排版。** 按项目配置处理 TeX。修改 Word 文档时遵循用户指定的编辑器。精确复刻模板时读取指定模板及相关页面。[排版与验证](references/layout-and-validation.md) · [Word 模板比对](references/word-template-matching.md)

## 核对与交付

粘贴的文字可直接处理。有源文件时，读取与任务有关的章节、定义和图表。实质改写后比较原稿与改稿，特别检查数字、单位、公式、引用和结论强度。全文审阅按实际读到的范围报告。关键事实缺失时，先交付有依据的部分，在正文外指出缺口。

可用 Python 和本地文件时，按问题选用 [本地检查器](references/local-audits.md)。脚本路径相对于本 Skill 目录。检查新写、翻译或修改的内容时，用 [交付核对](references/final-checklist.md) 回读本次输出及必要上下文。直接返回所需正文、审阅意见或已保存的文件。
