请帮我逐一复核并批量修复以下{{#filtered}}筛选出的{{/filtered}}{{#allFindings}}全部{{/allFindings}} {{count}} 处学术写作问题。

## 目标与路径
{{#project}}- 工作目录：`{{project}}`
{{/project}}- 目标文稿：`{{target}}`
{{#report}}- 审阅结果文件：`{{report}}`
{{/report}}- Skill 入口：`{{skill}}/SKILL.md`
{{#references}}- 参考规范：`{{path}}`
{{/references}}{{#glossary}}- 术语表 JSON：`{{glossary}}`
{{/glossary}}
## 复核依据
{{#checks}}- {{title}}。{{instruction}}
{{/checks}}
## 待处理条目（共 {{count}} 处）
{{#findings}}
{{index}}. **[{{title}}]** `{{location}}` · ID: `{{id}}`（`{{kind}}`）
{{#excerpt}}   - 原文：{{excerpt}}
{{/excerpt}}   - 问题：{{message}}
{{#suggestion}}   - 建议：{{suggestion}}
{{/suggestion}}{{/findings}}
## 执行要求
- **先看 Skill 规范再改稿**。按 Skill 中对应的具体要求修订。
- 直接读取磁盘上的最新原文，结合上下文核实每一项。误报和无需改动的条目在最终汇报中说明。
- 保持 LaTeX 语法、宏命令与交叉引用正确。修改后核对上下文衔接。
{{#report}}{{#filtered}}- 修改并核对完成后，从 `{{report}}` 的 `findings` 中移除本次已解决或无需处理的条目。若 `findings` 为空，请直接删除该复核文件。
{{/filtered}}{{#allFindings}}- 全部修改并核对完成后，请直接删除复核文件 `{{report}}`。若仍有未处理条目，更新 `findings` 并保留这些条目。
{{/allFindings}}{{/report}}
