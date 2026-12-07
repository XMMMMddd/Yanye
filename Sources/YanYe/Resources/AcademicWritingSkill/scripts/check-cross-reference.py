#!/usr/bin/env python3
"""Audit LaTeX labels, hand-written numbers and positional references.

Floats are covered by check-figure-table.py. This checker looks at the rest of
the cross-reference system:

  unused-label                 a section, equation, theorem or appendix label
                              that no \\ref-family command points to
  handwritten-equation-reference
                              `Eq. (3)`, `公式(3)` typed by hand instead of \\eqref
  handwritten-section-reference
                              `Section 3.2`, `第 3 节` typed by hand instead of \\ref
  positional-reference         `as shown above`, `如下表`, `the above equation`,
                              which break when the layout reflows

Labels inside figure/table environments, and labels with a `fig:`/`tab:` prefix,
are left to the figure/table checker. Undefined references are also reported
there, so this checker does not duplicate them. Comments, code and math are
masked; the selected source file is not expanded through `\\input`.

Every finding is a review candidate: some templates and journals accept a
hand-written section number, and not every label needs to be referenced.
Range macros and endpoint \\ref pairs include intermediate labels of the same
object type in source order; printed ranges are kept intact for review.

Usage: check-cross-reference.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

from audit_project import load_project

from audit_source import heading_spans, prose_source, report_payload, source_scope
from audit_references import collect_references, NUMBER_SEQUENCE

LABEL = re.compile(r'\\label\s*\{([^{}]+)\}')
FLOAT_ENVIRONMENT = re.compile(
    r'\\begin\{(figure\*?|table\*?|longtable|sidewaysfigure|sidewaystable)\}.*?\\end\{\1\}', re.S)
EQUATION_ENVIRONMENT = re.compile(r'\\begin\{(equation\*?|align\*?|gather\*?|multline\*?|eqnarray\*?)\}')
HANDWRITTEN_EQUATION = re.compile(
    rf'(?<![A-Za-z])(?:Equations?|Eqs?\.?)(?![A-Za-z])\s*({NUMBER_SEQUENCE})'
    rf'|(?:公式|(?<![方形模范样正格制显隐旧新中西美欧链流])式)\s*({NUMBER_SEQUENCE})', re.I)
HANDWRITTEN_SECTION = re.compile(
    rf'(?<![A-Za-z])(?:Sections?|Secs?\.?|Chapters?|Chaps?\.?)(?![A-Za-z])\s*({NUMBER_SEQUENCE})'
    rf'|第\s*({NUMBER_SEQUENCE})\s*[节章]', re.I)
POSITIONAL = re.compile(
    r'(?i)\b(?:as (?:shown|described|discussed|defined) (?:above|below)'
    r'|the (?:above|below) (?:equation|section|figure|table|paragraph))\b'
    r'|(?:如上|如下|上述|下述)\s*(?:(?:图|表|式|节)(?![现示明达述])|文(?![献件章库化字]))'
    r'|(?<![以条情假环设框])(?:上|下)\s*(?:图|表|式|节)(?![现示明达述载省面方游午降升跌滑限界标文])')


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def mask_comments_and_code(text: str) -> str:
    def blank(match):
        return re.sub(r'[^\n\r]', ' ', match.group(0))
    text = re.sub(r'(?m)(?<!\\)((?:\\\\)*)%[^\n]*', blank, text)
    text = re.sub(r'\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment)\}.*?\\end\{\1\}',
                  blank, text, flags=re.S)
    text = re.sub(r'\\verb\*?([^\w\s]).*?\1', blank, text)
    return text


def label_type(label: str) -> str:
    prefix = label.split(':', 1)[0].lower() if ':' in label else ''
    if prefix in {'fig', 'figure', 'tab', 'table'}:
        return 'float'
    if prefix in {'eq', 'equation'}:
        return 'equation'
    if prefix in {'sec', 'section'}:
        return 'section'
    if prefix in {'ch', 'chap', 'chapter'}:
        return 'chapter'
    if prefix in {'app', 'appendix'}:
        return 'appendix'
    if prefix in {'thm', 'lem', 'def', 'prop', 'cor', 'alg'}:
        return 'theorem'
    return 'other'


def audit(raw: str, path: str) -> dict:
    source = mask_comments_and_code(raw)
    prose = prose_source(source, path, include_captions=True, remove_headings=False)
    float_spans = [(match.start(), match.end()) for match in FLOAT_ENVIRONMENT.finditer(source)]

    labels: dict[str, dict] = {}
    for match in LABEL.finditer(source):
        name = match.group(1)
        inside_float = any(start <= match.start() < end for start, end in float_spans)
        kind = 'float' if inside_float else label_type(name)
        labels.setdefault(name, {'label': name, 'line': line_of(source, match.start()), 'type': kind})

    references = collect_references(source)

    findings = []
    for name, record in labels.items():
        if record['type'] == 'float':
            continue
        if references.get(name, {}).get('count', 0) == 0:
            findings.append({
                'kind': 'unused-label', 'line': record['line'], 'endLine': record['line'],
                'severity': 'review', 'token': name, 'text': name,
                'message': f'标签 `{name}` 未在当前检查范围内被 \\ref/\\eqref 引用。',
                'flags': ['unreferenced'], 'metrics': {'labelType': record['type']},
            })

    has_equations = bool(EQUATION_ENVIRONMENT.search(source) or re.search(r'\\\[|\$\$', source))
    has_sections = bool(heading_spans(source))
    for pattern, kind, enabled in (
            (HANDWRITTEN_EQUATION, 'handwritten-equation-reference', has_equations),
            (HANDWRITTEN_SECTION, 'handwritten-section-reference', has_sections)):
        if not enabled:
            continue
        for match in pattern.finditer(prose):
            number = match.group(1) or match.group(2)
            num_start = match.start(1) if match.group(1) else match.start(2)
            if '\\' in source[match.start():num_start]:
                continue
            findings.append({
                'kind': kind, 'line': line_of(prose, match.start()), 'endLine': line_of(prose, match.start()),
                'severity': 'review', 'token': match.group(0).strip(),
                'text': re.sub(r'\s+', ' ', prose[max(0, match.start() - 30):match.end() + 30]).strip()[:160],
                'message': f'检测到手写编号「{match.group(0).strip()}」，建议改用 \\ref / \\eqref 自动交叉引用。',
                'flags': ['handwritten-number'], 'metrics': {'number': number},
            })

    for match in POSITIONAL.finditer(prose):
        findings.append({
            'kind': 'positional-reference', 'line': line_of(prose, match.start()),
            'endLine': line_of(prose, match.start()), 'severity': 'review',
            'token': match.group(0).strip(),
            'text': re.sub(r'\s+', ' ', prose[max(0, match.start() - 30):match.end() + 30]).strip()[:160],
            'message': f'检测到位置性指代「{match.group(0).strip()}」，排版变动后可能失效，建议改用标签引用。',
            'flags': ['positional'], 'metrics': {},
        })

    findings.sort(key=lambda row: (row['line'], row['kind'], row['token']))
    report = report_payload(path, findings, {
        'labels': len(labels),
        'references': sum(record['count'] for record in references.values()),
        'equations': has_equations,
        'sections': has_sections,
    }, [], source_scope(source))
    report['kind'] = 'cross-reference'
    return report


LABELS = {
    'unused-label': 'label is never referenced',
    'handwritten-equation-reference': 'equation number typed by hand instead of \\eqref',
    'handwritten-section-reference': 'section number typed by hand instead of \\ref',
    'positional-reference': 'positional reference may break when the layout reflows',
}


def render(report: dict, path: str) -> str:
    summary = report['summary']
    lines = [f'Cross-reference audit: {path}',
             f"Labels: {summary['labels']}; references: {summary['references']}.",
             'Scope: loaded source text; comments, code and math excluded; float labels belong to check-figure-table.py.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Includes were not expanded; labels or references in other files cannot be resolved.')
        lines.append('')
    for row in report['findings']:
        lines.append(f"[CHECK] L{row['line']} {row['kind']}: {LABELS[row['kind']]}")
        if row.get('text'):
            lines.append('  ' + row['text'][:150])
    if not report['candidateCount']:
        lines.append('[PASS] No cross-reference candidates within the selected file.')
    lines.append('Use \\ref/\\eqref through labels; confirm whether an unreferenced label is intentional.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        raw = document.text
        report = audit(raw, args.file)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    document.map_report(report)
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
