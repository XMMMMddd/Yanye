# Local Academic Writing Audits

Use Python 3 to run the checkers directly. Resolve `<skill-dir>` from the loaded `SKILL.md`. Use `--help` on the specific script to inspect its supported options. The regular manuscript checks take a `.tex` or `.md` source path and support `--json`. When Python or a local path is unavailable, use the relevant writing reference to check the available text manually.

```sh
python3 "<skill-dir>/scripts/check-plain-language.py" "<manuscript>" --json
python3 "<skill-dir>/scripts/check-terminology-consistency.py" "<manuscript>" --glossary "<bank.json>" --json
python3 "<skill-dir>/scripts/check-revision-consistency.py" --source "<before.txt>" --revised "<after.txt>" --json
```

Use a draft, selected text or relevant section for a bounded review. Use the project entry point for requested full-manuscript checks, and follow literal included chapters. TeX checks preserve the included files' source locations. Missing, cyclic or unsupported inputs can prevent a mechanical run. Report which sources were actually checked and review reachable text manually when useful.

## Select the checks that match the task

Paths in the table are relative to `scripts/`.

| Check | Scripts |
| --- | --- |
| Outline and unfinished text | `check-paragraph-structure.py`, `check-unfinished-content.py` |
| Claims and language | `check-claim-strength.py`, `check-connective-repetition.py`, `check-sentence-length.py`, `check-plain-language.py`, `check-method-exposition.py`, `check-noun-chains.py` |
| Terminology and abbreviations | `check-terminology-consistency.py`, `check-abbreviation-first-use.py`, `check-heading-abbreviations.py`, `check-abbreviation-frequency.py` |
| Formulas, objects, references and citations | `check-mathematical-notation.py`, `check-figure-table.py`, `check-cross-reference.py`, `check-citation-consistency.py` |
| Numeric reporting and tables | `check-number-reporting.py`, `check-table-numbers.py` |
| Journal conventions | `check-journal-conventions.py` |
| Before and after revision | `check-revision-consistency.py` |

Most JSON reports put `findings`, `reference` and `candidateCount` under `audit`, alongside a top-level human-readable `output`. Abbreviation frequency and journal conventions use their own result objects. A zero-candidate report establishes only what the mechanical checks covered. Distinguish candidates, informational rows and execution failures. Resolve candidates with nearby source, definitions and evidence. Recheck stale findings before using them.

- **Language and paragraphs.** Check Chinese character counts and English word counts separately. Use fragment runs and long sentences as prompts for reading. For a paragraph review, read the requested sections and identify each paragraph's task, supporting content and relationship to its neighbours. Skip mechanical candidates that serve clear functions such as theorem introductions, case lead-ins or figure captions. Quote the visible anchor and give the reason for each proposed split, merge or move.
- **Terminology.** Use `--glossary` for a project bank and `--linked-glossary` for additional approved banks when the terminology checker needs them. Use the user's local JSON file or supplied term list as the authority. A simple glossary has the form `{"terms":[{"zh":"样本量","en":"sample size"}]}`. Preserve verified pairs and leave an unknown translation empty. Read across the requested chapters for synonyms, paraphrases and different constructions that a literal check can miss. See [Language, Terminology, And Abbreviations](language-and-terminology.md#whole-document-same-concept-review) for the method and optional JSON report.
- **Methods and formulas.** Look for explanations that add no execution detail. Preserve steps, thresholds, assumptions, qualifications and requested rationale. In a notation review, read definitions, relevant macros and later uses. Check symbol roles, indices, dimensions, transposes, cited derivations and the actual implementation when available. A notation or style candidate by itself does not establish mathematical invalidity.
- **Citations and cross-references.** Check used keys, labels and relevant bibliography entries. In an inclusive reference range, check the intervening objects as well as the endpoints.
- **Table counts.** Check simple groups against an explicit denominator and the rounding implied by displayed precision. Use `--sum-totals` only for a complete, mutually exclusive partition. Treat complex layouts and unknown denominators as requiring manual verification.
- **Journal profile.** Use `--profile` with the target journal's JSON rules for decimal precision, numbering or citation-format requirements. With no profile, use the general spacing results as local candidates. A saved author-guideline snapshot can be supplied with `--guideline`, with `--article-type` when needed. PDF guidelines require either `pdftotext` or `pypdf`. Check article type, current source and the actual guideline before reporting compliance.
- **Revision comparison.** Use complete UTF-8 before and after passages. Keep literal numbers, units, math, citations, negations and labels in the snapshots. Inspect changes to meaning and number-to-context associations even when every numeric token is retained. `[INFO]` is informational. Review `[CHECK]` and `[REVIEW]` candidates in context. Use `--strict` only when an exit-code gate is requested.

For semantic audits, report the passages actually read and identify unresolved gaps. Save a candidate list when the user requests a file and follow the requested path and format. Keep manuscript sources untouched during a read-only review.
