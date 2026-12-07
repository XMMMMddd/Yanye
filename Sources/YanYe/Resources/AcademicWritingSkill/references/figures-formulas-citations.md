# Figures, Formulas, And Citations

Part of the `academic-writing` skill. The procedure lives in `../SKILL.md`; the other rule sets are the sibling files in this directory.

## Figures, Tables, And Formulas

- Cite every figure and table in the text, and make the text match the figure and table content.
- A range such as Figures 1–6, Equations (1)–(6), or Sections 1–6 refers to every object in the inclusive range, not just its endpoints. Recognize `\crefrange{first}{last}` and `\ref{first}--\ref{last}` as range references. Resolve them using object type and source order, never by assuming label names are printed numbers. If actual numbering depends on external chapters or counters, verify the compiled numbering before declaring a missing citation. A valid range itself is not an error; assess hand-typed numbering separately against the document's rules.
- Order supplementary figures and tables by their first appearance in the main text.
- Submit tables as editable tables, not images; convert image tables to an editable form when the journal requires it.
- Save the panels of a multi-panel figure as one combined graphic file, label each panel `(a)`, `(b)`, … or `A`, `B`, … at its upper-left, and describe every panel in the caption. Captions must explain the content in detail rather than in a single sentence. Export figures as EPS, TIFF, or PDF.
- Distinguish supplementary numbering from main-text numbering: `Figure 1`, `Table 1`, and `Eq. (1)` in the main text; `Figure S1`, `Table S1`, and `Eq. (S1)` in the supplementary material.
- Do not report the same result in both a figure and a table.
- Respect the journal's limits on the total number of figures and tables and on caption length.

## Figure Description Prompt

Use the following prompt when writing or revising the manuscript's description of a results figure. It governs the authorized passage, not unrelated figures or sections. For a caption-only task, use the caption requirements in item 8 rather than generate a body-results passage.

请根据实际图片、题注、模拟或研究设定及可用数据，撰写可直接用于论文结果部分的图像描述。按“整体设定—逐分面结果—具体方法比较—跨场景变化—对应补充结果”组织连续段落。充分报告图中支持研究问题的比较，不以“趋势一致”“表现较好”“具有稳健性”等笼统判断代替具体结果。简洁指删去无信息的句子，不指压缩掉方法、条件、数值和比较关系。

1. **先说明图展示什么。** 给出图号、指标、样本量、变量或工具变量数量及关键参数，明确横纵坐标、方法分组和参考线的含义。共同条件首次交代后无需逐分面重复。若同一纵轴指标在不同参数下含义不同，先说明对应关系；例如真实效应为零时的经验拒绝率用于评估第一类错误率，非零效应下用于评估检验效能。参数符号及其含义沿用本文，不把因果效应参数与显著性水平混用。
2. **按分面逐一展开。** 点明 A、B、C 等分面分别对应什么条件，再报告该条件下的发现。例如无效工具变量比例、InSIDE 条件或样本量如何变化。相似分面可以合并成段，但每个分面的条件与关键结果都要有交代；不能只说“B 和 C 的趋势类似”。
3. **先报告有效性，再比较效能。** 对拒绝率图，先写哪些方法接近名义第一类错误率、哪些偏保守、哪些出现膨胀，并按图和数据给出代表性数值、范围或与参考水平的关系。再报告非零效应下的效能及随效应大小的变化。比较效能时明确哪些方法能控制第一类错误率，不把失准方法较高的拒绝率直接解释为更高效率。对其他类型的图，按实际指标组织，如先报告偏倚和覆盖率，再比较精度或区间宽度。
4. **把比较写到具体方法。** 写明谁高于谁、谁接近谁、哪些方法处于前列或末位，以及排序是否随条件变化。研究方法与主要竞争方法都应得到交代；结论不同的竞争方法分别写，相同者可合并列名。若图中有 GWAS/FGWAS 等方法组，按研究问题兼顾组间差异和组内排序，不能用“多数方法”“其他方法”掩盖关键例外。只有图上或数据中可辨认的差异才写成排序；接近时直接报告接近。
5. **用数值支撑关键差异。** 优先从原始表格或绘图数据取值，报告支持主要比较的数值、差值或范围，不必逐格复述所有坐标。只有图像时按可辨读精度使用“约”等近似表达；无法辨读时不编造小数。图上高低关系本身不构成统计显著性检验，区间重叠也不构成等效结论。
6. **写清条件变化带来的变化。** 对照前一分面说明：哪些方法开始失准、偏差或错误率如何变化、效能差距扩大还是缩小、哪些方法保持接近、是否发生排序变化。若某个方法在不同 InSIDE 条件下表现接近，明确比较对象和指标；只报告图中观察到的差异，不由图形表现反推设定被违反、家系结构导致效率损失或某种机制已经成立。用户要求解释时，另用已核实的理论、设计或分析依据支持。
7. **具体交代补充结果。** 引用实际存在的补充图，说明改变了哪些设定，如样本量或工具变量数，以及哪些具体比较保持一致、哪些发生变化。不能只用“补充结果类似”替代说明，也不能在未查看对应补充图或数据时断言一致。修改结果描述不授权改动既有图标签和引用键。
8. **区分正文与题注。** 题注交代读图所需的分面、符号、线型、误差线、参考水平、单位和条件；正文展开主要结果、方法比较及跨场景变化。按场景或分析问题分段，避免把整幅多分面图塞进一个长段，也不要机械地每句话另起一段。正常的图表比较可以充分展开，不为追求短句而遗漏发现。
9. **比较写完即可结束。** 不另加“符合预期”“验证实现正确”“为后续研究提供基础”“仅限理想条件”“其他情形需进一步模拟”等解释性或防御性收尾。以最后一个具体比较或补充结果结束。输出请求范围的论文正文；资料缺口需要说明时放在正文之外，不能用通用免责声明补成结果段。

The supplied Figure 3 passage is a model for specificity: shared settings, the meaning of rejection rates, panels A–E, named methods, comparisons within and between groups, changes from 0% to 10% to 30% invalid IVs, and supplementary settings. Its particular sample sizes, parameter values, method rankings, explanations and conclusions are not facts about another figure. Recover each claim from that figure and its sources; no single ordering of methods is a template requirement.

## Mathematical Notation And Formulas

- Follow the document's notation system and macros. Distinguish scalars, vectors, matrices, operators, indices, parameters, estimands, and nuisance quantities using the established typography.
- Keep each symbol's role stable across prose, formulas, algorithms, tables, code, and proofs. Do not reuse a symbol for a different object without an explicit definition and justification.
- Check dimensions, transposes, signs, indices, constraints, definitions, limiting conditions, and the correspondence between formulas and implementation. Compilation does not validate mathematical correctness.
- Choose inline or display presentation and equation environments according to formula complexity and local style. Group related formulas, break long expressions at meaningful operators, and control equation numbering consistently.
- Do not replace a formula with an algebraically equivalent form merely for concision. First check whether later proofs, interpretations, code, or variance calculations depend on the original form.

### Introducing New Symbols

- Preserve established symbols and prefer writing the original expression directly. Introduce a new symbol solely for writing convenience only when the expression is exceptionally long, repeated full expansion materially obstructs reading, and the shorthand improves readability after accounting for the reader's need to remember its definition. Repetition alone, modest length, or a desire for shorter formulas does not justify a new symbol. Try meaningful line breaks and grouped displays before adding shorthand.
- Keep short and moderately long expressions explicit. For example, do not introduce `g_j(u) = p'_j(u)/p_j(u)` or `r_j = \hat\beta_j - \alpha\gamma_j` merely to shorten a derivation, or rename existing exposure and outcome estimates as `x_j` and `y_j`. These aliases hide familiar meaning and force readers to look back at definitions.
- Distinguish necessary notation for a genuinely new mathematical object from optional shorthand for an existing expression. A new parameter, estimand, estimator, or selection event may need a symbol; giving an existing expression a new name does not make that alias necessary. Introduce only the notation the argument needs, and preserve meaningful distinctions such as an adjusted versus an unadjusted estimator.
- When an exceptionally long expression warrants shorthand, define it once at first use, keep its connection to the original expression clear, and avoid chains of aliases. During revision, expand convenience symbols that do not meet this standard rather than retaining them just because they have already been defined.

### Equation Numbering

- Number a display equation only when it is worth citing or carries independent meaning: the document's core models, objective functions, estimators, assumptions, test statistics, and key probability models, together with any equation referenced later by number. These keep a number even when nothing cites them yet.
- Leave intermediate algebra and transitional steps unnumbered, including steps displayed on their own lines inside a derivation or proof. A derivation is read in sequence and its steps are named by the surrounding prose (`therefore`, `it follows that`), so a number on every line adds no information and clutters the page.
- Keep inline mathematics unnumbered.
- On a statistics or mathematics manuscript, prefer selective numbering: number the equations that define the method, and leave the steps of its proofs unnumbered. Numbering every `equation` and `align` in a page of derivation is the outcome to avoid.
- An institution's thesis-format rules, or a template that numbers every `equation`, take precedence over this preference; follow them when they conflict.
- In LaTeX, `equation` and `align` number their lines while `\[ ... \]`, `equation*`, and `align*` do not. Numbering is automatic, so change the environment instead of writing a number into the text. Use `\notag` to suppress a single continuation line inside a numbered environment, and drop `\notag` where the environment is starred, since it is then redundant.
- Refer to a numbered equation through its `\label` and `\eqref`, never through a hand-written number, so that renumbering stays correct.

## Citations And References

- For a manuscript citation check or a targeted revision, review references actually cited in the manuscript. Use `.bib` entry headers to look up those keys, and inspect fields when the requested issue requires it. `\nocite` declarations alone do not extend this scope. Apply broader library checks only when the user requests them.
- Do not refer to anything that does not appear in the document itself. Do not point the reader at an external object's own numbering — a page number, section, lemma, theorem, or equation number inside a cited paper, a chapter of an unpublished thesis, or a figure the reader cannot open — as if it were the manuscript's own. Material the reader must be able to find has to exist in the document: reproduce the needed formula, statement, or value, and attribute it to the work with a citation key rather than to its internal number.
- Reference the document's own objects only through `\label`/`\eqref`/`\ref` and `\cite` (or the equivalent cross-reference macros). Every cross-reference must resolve to an in-document label or a bibliography key; never reference a formula, figure, table, section, or source by a hand-written number, a bare name, or a description such as `原文第 219 页` or `the third equation of that paper`.
- Do not add, remove, or relocate citations unless the user requests citation work or the requested revision requires it. Preserve citation keys, bibliography fields, figure paths, labels, and other identifiers.
- Apply the journal or project citation style to ordering, author names and punctuation. Verify the target of each citation after formatting.
- When literature coverage is being reviewed, separate the claim from the proposed source and verify bibliographic details before suggesting a new entry.
- For a submission check, verify reference formatting and the bibliography for each cited appendix source. Apply the journal's rules for shared or separate appendix bibliographies.
- Preserve user-designated controlled sections and template language exactly unless explicit editing authority is provided. Do not paraphrase protected text or alter unrelated sections during a broad revision.
