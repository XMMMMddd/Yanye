请帮我复核并处理这一处「{{title}}」问题。

- 位置：`{{location}}`
- 规则类型：`{{kind}}`（{{title}}）
{{#project}}- 工作目录：`{{project}}`
{{/project}}- Skill 入口：`{{skill}}/SKILL.md`
{{#references}}- 参考规范：`{{path}}`
{{/references}}{{#instruction}}- 复核依据：{{instruction}}
{{/instruction}}{{#glossary}}- 术语表 JSON：`{{glossary}}`
{{/glossary}}{{#excerpt}}- 检出片段：{{excerpt}}
{{/excerpt}}- 检出原因：{{message}}
{{#suggestion}}- 修改方向：{{suggestion}}
{{/suggestion}}{{#context}}
### 周边源码上下文
```tex
{{context}}
```
{{/context}}
请先阅读上方 `Skill 入口` 与 `参考规范` 中对「{{title}}」的具体要求，再读取磁盘上的最新原文并结合上下段判断。得到改稿授权后，按 Skill 规范修改项目文件并核对结果。
{{#report}}确认问题已解决后，从 `{{report}}` 的 `findings` 中移除 ID 为 `{{id}}` 的条目。若 `findings` 为空，直接删除该复核文件。
{{/report}}
