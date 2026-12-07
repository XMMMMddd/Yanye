# Results, Claims, Numbers, And Typography

Part of the `academic-writing` skill. The procedure lives in `../SKILL.md`; the other rule sets are the sibling files in this directory.

## Results And Claims

- Report observations, estimates, uncertainty, comparisons, and inferential results at the level supported by the source data and analysis.
- For results figures, use Figure Description Prompt in `figures-formulas-citations.md`: identify shared settings and metric meanings, describe each panel's conditions, name the methods and comparison targets, report key supported quantities or rankings, and trace changes across scenarios and supplementary settings. A restrained style preserves substantive descriptive detail; do not compress these findings into generic claims or treat them as unnecessary explanatory endings.
- State comparison targets and evaluation dimensions explicitly. When multiple performance dimensions are reported, establish validity and diagnostic adequacy before interpreting efficiency or secondary metrics.
- Choose tense according to whether the sentence describes an observed or recurring result, a completed procedure, or a current property of the method.
- Prefer direct active statements and quantified comparisons. Avoid vague claims of improvement, superiority, robustness, or generality unless the relevant evidence and comparison are stated.
- Do not characterize a result with subjective or evaluative adverbs and adjectives — such as `明显`, `显著地`, `极大`, `非常`, `相当`, `大大`, or `remarkably`, `strongly`, `substantially`, `ideal` — because they assert a magnitude or quality the reader cannot verify from the text. Replace each with the quantity that supports it (an estimate, difference, ratio, interval, or test result), or delete it. Reserve `显著` and `significant` for statistical significance backed by a test and P value; never reuse them as degree words.
- Keep interpretation local and evidence-based. Place mechanisms, practical meaning, recommendations, and broader implications in the appropriate discussion or conclusion section rather than inserting them into descriptive results without support.
- End a results paragraph or subsection when the observations, numerical comparisons and uncertainty have been reported. It needs no additional sentence or paragraph endorsing implementation correctness, declaring agreement with expectations, promising a baseline for later scenarios, reminding readers that only ideal conditions were covered, listing untested violations or calling for further simulation. A separate paragraph or a single occurrence does not make this material necessary. During revision within the requested scope, delete the unnecessary ending rather than soften it, replace it with another summary or automatically move it to Discussion. Write limitations or future work when the user requests them or the target section requires them.
- Preserve the actual setting and conditions needed to interpret the reported quantities: the estimand, selection threshold, sample or cohort, uncertainty and limits essential to a valid inference. General caution is not a reason to append new caveats. A claim about implementation correctness requires an actual validation task and evidence; ordinary simulation results do not call for such an endorsement.

### Example: stop after the threshold-8 comparison

Keep the descriptive paragraph as the ending:

> 图~\ref{fig:sim-power-c8} 给出阈值 8 下的点估计分布与检验效能。入选 SNP 从上一节的 13.6 个降到 5.66 个，两种方法的效能都降到 46\% 左右，偏倚绝对值不超过 0.0013，覆盖率保持在 94\% 以上。选择后似然与未校正模型的效能相差 0.2 个百分点，置信区间重叠。

Delete this entire appended paragraph when it only serves as an explanatory or defensive ending:

> 三组结果都与实现正确的预期一致，可作为后续场景的对照。它们只覆盖理想条件；存在水平多效性、选型婚配或队列异质性时的表现需另行模拟。

Do not replace it with `这些结果为后续研究提供参考，但推广仍需谨慎` or another softer version. The first paragraph already reports the result. This example addresses the function of the ending, not validation of the supplied numerical claims.

## Numbers, Notation, And Typography

- Numbers in running text: write whole numbers below 10 as words and 10 or above as numerals in English prose — `eight methods`, `five studies`, `six subgroups`, `10 replicates`, `13.6 SNPs`. Keep numerals for every magnitude when the number carries a unit or measurement (`5 mm`, `3 h`, `2 mg/kg`), is a statistical value or symbol (`P`, `r`, `n`, `χ²`), is a decimal, fraction, percentage, ratio, score, age, year, date or time, or numbers an object (figure, table, equation, section, page, reference, version). Use numerals when numbers of different magnitudes are compared in one sentence or list. Do not begin a sentence with a numeral; rewrite the sentence or spell the number out. Hyphenate a number inside a compound modifier: `an eight-item scale`, `a 10-item scale`. Chinese text writes cardinal quantities in Arabic numerals (`8 种方法`, `13.6 个 SNP`). A target-journal rule for number style overrides this convention; its author guidelines remain authoritative.
- Follow the project's heading-number scheme. Where the template uses a trailing period, keep forms such as `1. ×××` and `1.1. ×××` consistent.
- Follow the journal's format for point estimates and confidence intervals, including letter case, the range separator (comma or dash), and the bracket type (parenthesis or square bracket).
- Insert a space after punctuation where the journal and language require it, and add line numbers if the journal requires them.
- Unify notation variants throughout: `i.e.` / `ie`, `e.g.` / `eg`, `v.s.` / `vs`, `individual i` / `the ith individual`, and single versus double quotation marks, following the journal's style.
- Retain decimals according to the journal or reviewer requirement, checking accepted articles in that journal for the house style. For new material without an established format, the house defaults are three decimal places for statistics and P values, two for percentages or rates, and two or three for model metrics. Preserve the precision supported by the source and any digits needed to distinguish meaningful differences. A rounded small P value should not be reported as zero.
- Set line spacing, font, and alignment to the journal's requirement.
