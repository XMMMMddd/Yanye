# Manuscript, Sections, And Correspondence

Part of the `academic-writing` skill. The procedure lives in `../SKILL.md`; the other rule sets are the sibling files in this directory.

## Initialize A Manuscript

When the user requests a new manuscript, use the requested format and template. For Markdown, create the requested file with an H1 title. For LaTeX, use the author's selected repository. The original skill's familiar starting points are the [general LaTeX template](https://gitee.com/jiahaomai152XMMMM/latexcustom.git) and the [Southern Medical University graduate thesis template](https://github.com/XMMMMddd/SMUGraduateThesisTemplate.git). Clone a selected template directly into the intended empty directory with `git clone -- <selected-repository> .` from that directory. Preserve existing files and identify the actual root TeX file before editing.

## Manuscript Structure

- Use the section names and order specified for the article type. Check the title page, authors, affiliations, contact details and declarations against the submission materials.
- Abstract: establish the paper's stance — methodological research or applied data analysis with, for example, public-health significance — and state the contribution or innovation explicitly.
- Introduction: research background and definitions; the current state of the field; the methods used in prior work together with their strengths and limitations; how the present method improves on and extends them; and what was done, which problem it solves, and why it matters.
- Methods: state the inputs, operations, formulas, settings and execution conditions directly. End at the last operation. Do not append a defense of the step order, a risk or benefit explanation, or a repetitive claim of agreement with earlier sections; remove these extras within the requested revision scope. Preserve actual order, exclusions, thresholds, independence assumptions, definitions and needed references. Mathematical wording alone does not make an explanatory tail an execution condition. Give design rationale when requested; retain requested proofs and derivations. Introduction, discussion and review reports keep their own functions.
- In procedural descriptions, state an operation's input boundary once. After `selection uses only the offspring component`, do not enumerate parental statistics or outcome data as unused inputs to that same selection step. Follow the semantic-containment rule in `language-and-terminology.md`; an exclusion already entailed by the stated boundary is redundant, not an additional execution condition.
- Results: report the observations, numerical comparisons and uncertainty, then stop. Follow `results-numbers-notation.md`; remove unnecessary closing sentences or whole paragraphs about implementation correctness, expected behavior, later baselines, generic ideal-condition limits or future simulations within the requested revision scope. Do not add an ending for paragraph completeness or automatically relocate deleted material to Discussion. Preserve the setting and conditions needed to interpret the current result.
- Discussion: what was done and concluded; whether the conclusions agree with prior work, explaining both the agreements and the disagreements; the significance of the results (methodological, public-health, or otherwise); strengths and limitations; and future directions. Keep its subsections non-overlapping: state limitations in the limitations subsection rather than inside a results interpretation.
- Keep declarations factual. Do not move descriptive results into the discussion or interpretation into the results.

## Submission And Revision Correspondence

For a cover letter, identify the manuscript, article type, target journal and contribution. Include the declarations required for this submission using facts confirmed by the authors. For a revision, use the editor's manuscript ID and identify the changes and files actually provided.

For a point-by-point response, retain each reviewer's numbering and distinguish quoted comments from the author's answers using the requested format. Explain the change or give the reason for retaining the passage. If two reviewers raised the same issue, cross-reference the related reply and address each specific concern. Identify the manuscript version the editor expects and verify every page or line reference against it. If pagination is unavailable, use a section and short excerpt while drafting. Document substantial additional corrections and their reasons. Verify required files and markings against the [submission instructions](journal-submission-conventions.md).

Reviewing a response letter:

- Check each reviewer point separately. A complete reply identifies the issue, answers it substantively, states the manuscript change or explains why no change was made, and gives a location when text was revised. A thank-you or a bare claim that the manuscript was revised is not by itself an answer.
- When the revised manuscript is available, verify the cited page and line against that exact version and confirm that the described revision is present and addresses the comment. If the matching version is unavailable or locations cannot be checked, mark that limitation rather than treating the claim as verified.
- Check that the reply represents the manuscript accurately, keeps claims within the evidence, and uses consistent terminology, symbols, method names, equations, and figure or supplement references. Flag internal notes, placeholders, unresolved reviewer requests, and location references that appear stale or inconsistent.
- Give findings with the response-item number and a short quotation or precise location. Distinguish a substantive gap from an optional wording improvement, and use a measured, evidence-based tone.

Reviewing a peer-review report:

- Describe the paper's actual question and contribution accurately; do not attribute an established method or transformation to the authors as a new proposal unless the manuscript supports that attribution. Keep the overall assessment measured and tie each criticism to evidence in the manuscript.
- Separate major methodological concerns from minor language comments. For grammar, reference ambiguity, or hard-to-follow prose, quote specific passages with section/page/line locations and state the effect on comprehension. Do not label dense or opaque prose as a grammar error, and do not supply replacement wording when the requested task is to identify examples only.
- For ambiguous references, give multiple concrete examples only when the antecedent is genuinely unclear in context; identify the competing readings or the missing referent rather than flagging every pronoun.

Draft review by an advisor:

- Use the editor and markup the author requests. For annotated drafts, make changes traceable through comments, tracked edits or specified colors. Respond to the advisor's comments and explain material wording retained after review.
