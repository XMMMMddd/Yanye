#!/usr/bin/env python3
"""Regression tests for AcademicWritingSkill audit scripts (false-positive & true-positive checks)."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import tempfile

SCRIPTS_DIR = Path(__file__).resolve().parent.parent / 'Sources/YanYe/Resources/AcademicWritingSkill/scripts'
sys.path.insert(0, str(SCRIPTS_DIR))


def load_module(filename: str, module_name: str):
    spec = importlib.util.spec_from_file_location(module_name, SCRIPTS_DIR / filename)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


claim_strength = load_module('check-claim-strength.py', 'check_claim_strength')
abbr_first_use = load_module('check-abbreviation-first-use.py', 'check_abbreviation_first_use')
figure_table = load_module('check-figure-table.py', 'check_figure_table')
cross_ref = load_module('check-cross-reference.py', 'check_cross_reference')
citation_cons = load_module('check-citation-consistency.py', 'check_citation_consistency')
plain_lang = load_module('check-plain-language.py', 'check_plain_language')
heading_abbr = load_module('check-heading-abbreviations.py', 'check_heading_abbreviations')


def test_claim_strength_inline_math_and_chinese():
    tex = r"""\documentclass{article}
\begin{document}
To place the significant findings in context, we compared 32 ordered exposure--outcome pairs reaching $p$-value $< 5 \times 10^{-8}$ with MRcML-Family-MA.
Two associations remained nominally significant under $P < 0.05$: diastolic BP with morningness ($p$ value $= 0.012$) and hourly income ($P_{\text{FDR}} < 0.05$).
Among the 32 significant ordered pairs reaching $p$ value $< 0.05$ with MRcML-Family-MA under $\text{FDR} < 0.05$ that were compared with prior studies \cite{Smith2020}, power improved.
As shown in Fig. 1, the effect was significantly stronger ($p = 0.002$).
该方法具有非常规的稳健性，相当于样本量扩大一倍。
结果明显优于基线方法，准确率达到 $92.5\%$（$95\%$ CI: $0.88$--$0.96$）。
这一改进显著提升了预测性能。
该方法明显更好。
\end{document}
"""
    report = claim_strength.audit(tex, 'main.tex')
    findings = report['findings']
    tokens = [(row['kind'], row['token']) for row in findings]
    assert ('significance-unbacked', '显著') in tokens, f'Expected unbacked 显著, got {tokens}'
    assert ('degree-word', '明显') in tokens, f'Expected unbacked 明显, got {tokens}'
    assert len(findings) == 2, f'Expected only 2 true-positive findings, got {findings}'


def test_abbreviation_first_use_false_positives():
    tex = r"""\documentclass{article}
\title{Mendelian Randomization Analysis}
\author{Jane Doe}
\affil{School of Public Health, NIH and UCLA, UK}
\thanks{Supported by NSFC Grant 12345.}
\begin{abstract}
We study Mendelian randomization (MR) and inverse-variance weighted (IVW; \cite{Burgess2013}) methods using UK Biobank (UKB) data and RNA sequencing (RNA-seq) under Scenario II and Type IV error checks.
We apply MR-Egger and two-stage least squares (2SLS) across 10 MB of summary statistics.
\end{abstract}
\begin{IEEEkeywords}
Mendelian randomization; causal inference
\end{IEEEkeywords}
\section{Introduction}
In main text, we introduce Mendelian randomization (MR), inverse-variance weighted (IVW), and constrained maximum likelihood (cML) with model averaging (MA).
We evaluate MR-Egger, cML-MA, UK Biobank (UKB), Scenario II, Stage III, Type IV error, and DNA methylation across 50 GB.
In contrast, XYZ is used repeatedly: XYZ performs well, XYZ scales, and XYZ converges.
\end{document}
"""
    report = abbr_first_use.audit(tex, 'main.tex', set(abbr_first_use.DEFAULT_EXEMPT))
    flagged = {row['token']: row['flags'] for row in report['findings']}
    assert 'XYZ' in flagged and 'body-undefined' in flagged['XYZ'], f'Expected XYZ body-undefined, got {flagged}'
    for fp in ('NIH', 'UCLA', 'NSFC', 'IVW', 'UKB', 'RNA-seq', '2SLS', 'MR-Egger', 'cML-MA', 'UK', 'II', 'III', 'IV', 'MB', 'GB', 'DNA'):
        assert fp not in flagged, f'False positive abbreviation finding for {fp}: {flagged.get(fp)}'
    assert flagged['XYZ'] and report['findings'][0]['message'], 'Expected populated message in finding'


def test_figure_table_and_cross_ref_chinese_and_refs():
    tex = r"""\documentclass{article}
\begin{document}
\section{Methods}
\label{sec:methods}
我们参考了代表 3 个队列的数据，并发表 2 篇论文；在条件\ref{sec:methods}下表现出稳定趋势，上述文献已说明。
Formal checks show 正式 10 个案例与公式如下：
\begin{equation}
x = y \label{eq:one}
\end{equation}
See Eq.~\eqref{eq:one} (1) and Figure~\ref{fig:one} (1) in Section~\ref{sec:methods}.
\begin{figure}
\caption{A figure}
\label{fig:one}
\end{figure}
如图 2 所示，上表总结了所有结果。
\end{document}
"""
    ft_report = figure_table.audit(tex, 'main.tex')
    ft_tokens = [row['token'] for row in ft_report['findings']]
    assert '图 2' in ft_tokens, f'Expected handwritten 图 2, got {ft_tokens}'
    assert not any('表 3' in t or '表 2' in t or 'Figure' in t for t in ft_tokens), f'Unexpected figure/table FP: {ft_tokens}'

    cr_report = cross_ref.audit(tex, 'main.tex')
    cr_tokens = [row['token'] for row in cr_report['findings']]
    assert '上表' in cr_tokens, f'Expected positional 上表, got {cr_tokens}'
    assert not any('下表' in t or '上述文' in t or '式 10' in t or 'Eq.' in t for t in cr_tokens), f'Unexpected cross-ref FP: {cr_tokens}'


def test_citation_consistency_latex_brackets():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        (tmp / 'refs.bib').write_text('@article{Smith2020, author={Smith}, year={2020}}\n', encoding='utf-8')
        tex_path = tmp / 'main.tex'
        tex = r"""\documentclass{article}
\begin{document}
As shown in \cite{Smith2020}, the parameter lies in [2, 5] and later in [1, 3].
\bibliography{refs}
\end{document}
"""
        tex_path.write_text(tex, encoding='utf-8')
        report = citation_cons.audit(tex, str(tex_path))
        assert report['findings'] == [], f'Expected no numeric-citation-order FP in \\cite LaTeX doc, got {report["findings"]}'


def test_plain_language_math_not_equal():
    tex = r"""\documentclass{article}
\begin{document}
当 $\theta$ 不等于 $0$ 且样本均值不等于 0 时，检验成立。
这一结果并不代表因果关系。
\end{document}
"""
    report = plain_lang.audit(tex, 'main.tex')
    tokens = [row['token'] for row in report['findings']]
    assert '不等于' not in tokens, f'Unexpected math 不等于 FP: {report["findings"]}'
    assert '并不代表' in tokens, f'Expected 并不代表 true positive, got {tokens}'


def test_heading_abbreviations():
    tex = r"""\documentclass{article}
\begin{document}
\section{Phase II and MR-Egger Analysis}
We describe Phase II and MR-Egger here.
\end{document}
"""
    report = heading_abbr.audit(tex, 'main.tex')
    assert report['findings'] == [], f'Expected no heading FP for Roman numeral/MR-Egger, got {report["findings"]}'


if __name__ == '__main__':
    test_claim_strength_inline_math_and_chinese()
    test_abbreviation_first_use_false_positives()
    test_figure_table_and_cross_ref_chinese_and_refs()
    test_citation_consistency_latex_brackets()
    test_plain_language_math_not_equal()
    test_heading_abbreviations()
    print('All academic checker regression tests passed!')
