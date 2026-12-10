请按已选检查项审阅我的学术文稿。

## 目标与路径
{{#project}}- 工作目录：`{{project}}`
{{/project}}- 目标文稿：`{{target}}`
- 结果文件：`{{report}}`
- Skill 入口：`{{skill}}/SKILL.md`
{{#references}}- 优先查阅规范：`{{path}}`
{{/references}}{{#glossary}}- 术语表 JSON：`{{glossary}}`
{{/glossary}}
## 已选检查项
{{#checks}}- {{title}}（`{{check}}`）。{{instruction}}
{{/checks}}
## 审阅范围与步骤
- 开始审阅与给出修改建议前，请先阅读 Skill 入口和列出的规范，确认本次检查项的具体要求。
{{#projectScope}}- 从主文稿出发，沿 TeX 的 `\input` 与 `\include` 找到实际参与正文的章节，按章节逐段读完。按已选项目查看对应的图表、公式、术语表或参考文献。
{{/projectScope}}{{#activeScope}}- 逐段读完目标文件，查阅其他文件中的相关定义与证据。本次只报告目标文件的问题。
{{/activeScope}}- 直接审阅磁盘上已保存的原文。长文分批读取，记录读过的文件和章节，根据上下文、定义与证据作出判断。已有报告可在通读后对照。
- 每处给出位置、短原文、问题依据及建议。得到改稿授权后再修改稿件。

审阅完成后，把 UTF-8 JSON 报告写入上面的结果文件。报告包含 `targetPath`（使用上面的目标文稿）、`reviewedFiles`（实际读过的文件路径数组）和 `findings`。每项包含唯一字符串 `id`、选用的检查项 ID `check`、`kind`、`severity`、源文件路径 `filePath`、短原文 `excerpt` 及理由 `message`。可附上从 1 开始的 `line` 和建议 `suggestion`。源文件路径优先使用相对于项目的路径。

用顶层字符串 `coverageNotes` 说明无法核验的材料。没有发现问题时也要写报告，将 `findings` 设为空数组。只审阅子文件或部分检查项时，读取已有报告并保留范围外的问题。写入成功后简要汇报审阅结论。
