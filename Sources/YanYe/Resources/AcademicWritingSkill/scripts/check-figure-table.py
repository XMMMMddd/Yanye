#!/usr/bin/env python3
"""Audit figure and table citations, labels and captions in a source file.

The rule set requires every figure and table to be cited in the text, cited in
order of first appearance, and labelled and captioned so the reader can find
it. This checker reports source-level candidates:

  uncited-figure / uncited-table     a labelled float that no \\ref-family
                                    command ever points to
  missing-caption                   a float with no recognized caption
  duplicate-label                   the same label defined twice
  undefined-reference               a \\ref-family target with no in-file label
  handwritten-figure-reference      prose such as `Figure 2`, `Fig. 3`, `图 2`
  handwritten-table-reference       prose such as `Table 1`, `表 2`

Automatic numbering means prose should point at floats through \\ref (or
\\autoref/\\cref), not by a number typed by hand: a hand-typed number survives
a float being moved. Hand-written references are reported only when the file
actually contains floats of that kind.

Range macros and endpoint \\ref pairs cover all intervening labels of the same
object type in source order. A printed range is kept intact as one candidate;
this checker does not infer typeset numbers from label names.

Caption wrappers are resolved from literal local class/style/TeX definitions
without executing TeX. A graphic-only figure immediately followed by its
caption-only figure, optionally across a page break, is one logical figure.

Comments, code, math and labels' arguments are masked, so they cannot create
findings. Literal `\\input`/`\\include` chapters are not expanded: when the
selected file includes other files, labels and references defined there cannot
be resolved, and the report says so. Every finding is a review candidate.

Usage: check-figure-table.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

from audit_project import load_project

from audit_source import prose_source, report_payload, source_scope
from audit_references import collect_references, NUMBER_SEQUENCE
from audit_captions import CaptionResolver, mask_definitions

FLOAT_ENVIRONMENT = re.compile(
    r'\\begin\{(figure\*?|table\*?|longtable|sidewaysfigure|sidewaystable)\}(.*?)\\end\{\1\}', re.S)
LABEL = re.compile(r'\\label\s*\{([^{}]+)\}')
PAGE_BREAK_GAP = re.compile(r'(?:\s|\\(?:clearpage|newpage|pagebreak|FloatBarrier)\b(?:\s*\[[^\]]*\])?)*')
HANDWRITTEN_EN = re.compile(
    rf'(?<![A-Za-z])(?P<kind>Figures?|Figs?\.?|Tables?|Tabs?\.?)(?![A-Za-z])\s*(?P<number>{NUMBER_SEQUENCE})', re.I)
HANDWRITTEN_CN = re.compile(rf'(?<![代表发表量列报时价课意企试蓝草截])(?P<kind>图|表)\s*(?P<number>{NUMBER_SEQUENCE})')


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def mask_comments_and_code(text: str) -> str:
    """Blank comments and verbatim material without moving source lines."""
    def blank(match):
        return re.sub(r'[^\n\r]', ' ', match.group(0))
    text = re.sub(r'(?m)(?<!\\)((?:\\\\)*)%[^\n]*', blank, text)
    text = re.sub(r'\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment)\}.*?\\end\{\1\}',
                  blank, text, flags=re.S)
    text = re.sub(r'\\verb\*?([^\w\s]).*?\1', blank, text)
    return text


def float_kind(environment: str) -> str:
    return 'figure' if 'figure' in environment else 'table'


def audit(raw: str, path: str) -> dict:
    source = mask_comments_and_code(raw)
    captions = CaptionResolver(source, path)
    source = mask_definitions(source)
    prose = prose_source(source, path, include_captions=True, remove_headings=False)
    labels: dict[str, dict] = {}
    floats = []
    for match in FLOAT_ENVIRONMENT.finditer(source):
        environment = match.group(1)
        body = match.group(2)
        kind = float_kind(environment)
        details = captions.inspect(body, kind)
        line = line_of(source, match.start())
        end_line = line_of(source, match.end())
        label_rows = list(LABEL.finditer(source, match.start(), match.end()))
        float_labels = []
        for label in label_rows:
            name = label.group(1)
            if name not in labels:
                labels[name] = {'label': name, 'line': line_of(source, label.start()), 'kind': kind}
            float_labels.append(name)
        floats.append({
            'kind': kind,
            'line': line,
            'endLine': end_line,
            'labels': float_labels,
            **details,
            'start': match.start(), 'end': match.end(),
        })

    # A full-page graphic followed immediately by a caption-only float is one
    # logical figure, even when a page break separates the two environments.
    logical_floats = []
    for row in floats:
        previous = logical_floats[-1] if logical_floats else None
        if (previous and previous['kind'] == row['kind'] == 'figure'
                and previous['graphic'] and not previous['caption'] and not previous['labels']
                and row['caption'] and row['labels'] and not row['graphic']
                and PAGE_BREAK_GAP.fullmatch(source[previous['end']:row['start']])):
            logical_floats[-1] = {**previous, **row, 'line': previous['line'],
                                 'start': previous['start'], 'graphic': True}
        else:
            logical_floats.append(row)
    floats = logical_floats

    all_labels = {match.group(1): line_of(source, match.start()) for match in LABEL.finditer(source)}
    references = collect_references(source)

    findings = []
    occurrences: dict[str, list[int]] = {}
    for match in LABEL.finditer(source):
        occurrences.setdefault(match.group(1), []).append(line_of(source, match.start()))
    for name, lines in occurrences.items():
        if len(lines) > 1:
            findings.append({
                'kind': 'duplicate-label', 'line': lines[1], 'endLine': lines[1],
                'severity': 'review', 'token': name, 'text': name,
                'message': f'标签 `{name}` 重复定义了 {len(lines)} 次。',
                'flags': ['duplicate-label'], 'metrics': {'occurrences': len(lines)},
            })
    for float_row in floats:
        if not float_row['caption']:
            findings.append({
                'kind': 'missing-caption', 'line': float_row['line'], 'endLine': float_row['endLine'],
                'severity': 'review', 'token': float_row['kind'],
                'text': ', '.join(float_row['labels']) or '',
                'message': '浮动体环境缺少可识别的 \\caption 标题。',
                'flags': ['no-caption'],
                'metrics': {'floatKind': float_row['kind']},
            })
        for label in float_row['labels']:
            if references.get(label, {}).get('count', 0) == 0:
                findings.append({
                    'kind': f'uncited-{float_row["kind"]}',
                    'line': float_row['line'], 'endLine': float_row['endLine'],
                    'severity': 'review', 'token': label, 'text': float_row['text'],
                    'message': f'标签 `{label}` 在正文中未被 \\ref 系列命令引用。',
                    'flags': ['no-reference'],
                    'metrics': {'label': label, 'floatKind': float_row['kind']},
                })

    for target, record in references.items():
        if target not in all_labels:
            findings.append({
                'kind': 'undefined-reference', 'line': record['line'], 'endLine': record['line'],
                'severity': 'review', 'token': target, 'text': target,
                'message': f'引用目标 `{target}` 在当前检查范围内未找到对应 \\label。',
                'flags': ['undefined-target'], 'metrics': {'target': target},
            })

    has_figures = any(row['kind'] == 'figure' for row in floats)
    has_tables = any(row['kind'] == 'table' for row in floats)
    seen_handwritten = set()
    for pattern, localized in ((HANDWRITTEN_EN, False), (HANDWRITTEN_CN, True)):
        for match in pattern.finditer(prose):
            prefix = match.group('kind')
            if not re.fullmatch(r'[\s~]*', source[match.end('kind'):match.start('number')]):
                continue
            kind = 'table' if prefix.lower().startswith('tab') or prefix == '表' else 'figure'
            if (kind == 'figure' and not has_figures) or (kind == 'table' and not has_tables):
                continue
            number = match.group('number')
            key = (match.start(), kind, number)
            if key in seen_handwritten:
                continue
            seen_handwritten.add(key)
            line = line_of(prose, match.start())
            snippet = re.sub(r'\s+', ' ', prose[max(0, match.start() - 30):match.end() + 30]).strip()
            findings.append({
                'kind': f'handwritten-{kind}-reference', 'line': line, 'endLine': line,
                'severity': 'review', 'token': match.group(0).strip(),
                'text': snippet[:160],
                'message': f'检测到手写编号「{match.group(0).strip()}」，建议改用 \\ref / \\autoref 自动引用。',
                'flags': ['handwritten-number'],
                'metrics': {'number': number, 'floatKind': kind, 'localized': localized},
            })

    findings.sort(key=lambda row: (row['line'], row['kind'], row['token']))
    report = report_payload(path, findings, {
        'figures': sum(row['kind'] == 'figure' for row in floats),
        'tables': sum(row['kind'] == 'table' for row in floats),
        'labels': len(all_labels),
        'references': sum(record['count'] for record in references.values()),
    }, [], source_scope(source))
    report['kind'] = 'figure-table'
    return report


LABELS = {
    'missing-caption': 'float has no caption',
    'duplicate-label': 'label is defined more than once',
    'undefined-reference': 'reference target has no in-file label',
    'uncited-figure': 'figure is never referenced in the text',
    'uncited-table': 'table is never referenced in the text',
    'handwritten-figure-reference': 'figure number typed by hand instead of \\ref',
    'handwritten-table-reference': 'table number typed by hand instead of \\ref',
}


def render(report: dict, path: str) -> str:
    summary = report['summary']
    lines = [f'Figure/table audit: {path}',
             f"Floats: {summary['figures']} figures, {summary['tables']} tables; "
             f"labels: {summary['labels']}; references: {summary['references']}.",
             'Scope: loaded source text; reference ranges include intermediate labels of the same type in source order. Literal chapters are expanded by the CLI.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Includes were not expanded; labels or references in other files cannot be resolved.')
        lines.append('')
    for row in report['findings']:
        lines.append(f"[CHECK] L{row['line']} {row['kind']}: {LABELS[row['kind']]}")
        if row.get('text'):
            lines.append('  ' + row['text'][:150])
    if not report['candidateCount']:
        lines.append('[PASS] No figure/table citation, label or caption candidates.')
    lines.append('Cite floats through \\ref-family commands; confirm hand-written numbers and unmatched labels in context.')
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
