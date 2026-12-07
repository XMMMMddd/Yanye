#!/usr/bin/env python3
"""Audit P-value, confidence-interval and spacing conventions in prose.

The rule set requires P values to be reported honestly (never `P = 0.000`),
one decimal and interval convention per document, and consistent spacing
around percentages and the plus-minus sign. This checker reports:

  p-out-of-range          probability value or bound outside [0, 1]
  ci-reversed             lower interval limit exceeds upper limit
  p-zero                  zero reported without a defensible precision/bound
  p-case-mixed            both `P` and `p` label the same quantity
  p-leading-zero-mixed    `P = .05` and `P = 0.05` coexist
  p-spacing-mixed         `P=0.05` and `P = 0.05` coexist
  ci-format-mixed         confidence intervals mix bracket or separator styles
  ci-space-mixed          `95%CI` and `95% CI` coexist
  percent-space-mixed     `12%` and `12 %` coexist
  pm-space-mixed          `±0.1` and `± 0.1` coexist

These are textual conventions, not statistical correctness: whether the
reported quantity is appropriate and whether the decimals match the journal
remain contextual. Tables, figures, captions, math and source syntax are
excluded; a journal profile is still the authority for a required precision.

Usage: check-number-reporting.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
from decimal import Decimal
import json
from pathlib import Path
import re
import sys

from audit_project import load_project

from audit_source import prose_source, report_payload, source_scope

NUMBER = r'[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?'
P_VALUE = re.compile(
    rf'(?<![A-Za-z])(?P<label>[Pp])(?P<around>\s*(?P<operator><=|>=|[=≈<>≤≥])\s*)'
    rf'(?P<value>{NUMBER})(?![A-Za-z0-9_]|\.\d)')
CI = re.compile(
    r'(?:95\s*%\s*(?:CI|置信区间|可信区间)|(?:CI|置信区间|可信区间))\s*[:：=]?\s*'
    rf'(?P<open>[\(\[])\s*(?P<low>{NUMBER})\s*(?P<sep>[,，–-])\s*'
    rf'(?P<high>{NUMBER})\s*(?P<close>[\)\]])')
CI_SPACED = re.compile(r'95\s*%\s+CI')
CI_TIGHT = re.compile(r'95%CI')
PERCENT_SPACED = re.compile(r'\d\s+%')
PERCENT_TIGHT = re.compile(r'\d%')
PM_SPACED = re.compile(r'±\s+\d')
PM_TIGHT = re.compile(r'±\d')


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def finding(kind, line, token, text, metrics=None):
    return {
        'kind': kind, 'line': line, 'endLine': line, 'severity': 'review',
        'token': token, 'text': text, 'flags': [kind], 'metrics': metrics or {},
    }


PLACEHOLDER = '\ue000'


def audit(raw: str, path: str) -> dict:
    # prose_source turns an escaped percent into a space plus `%`; keep the
    # source spacing intact so the percent and CI spacing checks see the text.
    text = prose_source(raw.replace('\\%', PLACEHOLDER), path).replace(PLACEHOLDER, '%')
    findings = []
    p_rows = []
    for match in P_VALUE.finditer(text):
        value = match.group('value')
        p_rows.append({
            'line': line_of(text, match.start()),
            'label': match.group('label'),
            'spaced': bool(re.search(r'\s', match.group('around'))),
            'value': value,
            'operator': match.group('operator'),
            'raw': match.group(0),
        })
    for row in p_rows:
        try:
            numeric = Decimal(row['value'])
        except ValueError:
            continue
        if not 0 <= numeric <= 1 or (numeric == 0 and row['operator'] == '<'):
            findings.append(finding('p-out-of-range', row['line'], row['raw'],
                                    f"{row['raw']} has an invalid probability value or bound; verify the source result.",
                                    {'value': row['value'], 'operator': row['operator']}))
        elif numeric == 0 and row['operator'] in {'=', '≈', '<=', '≤'}:
            findings.append(finding('p-zero', row['line'], row['raw'],
                                    f"{row['raw']} reports zero; verify the unrounded result and reporting precision before choosing a bound.",
                                    {'value': row['value']}))

    labels = {row['label'] for row in p_rows}
    if len(labels) > 1:
        first = next(row for row in p_rows if row['label'] == 'p')
        findings.append(finding('p-case-mixed', first['line'], 'p/P',
                                'Both `P` and `p` label a probability value.',
                                {'upper': sum(row['label'] == 'P' for row in p_rows),
                                 'lower': sum(row['label'] == 'p' for row in p_rows)}))

    without_zero = [row for row in p_rows if row['value'].startswith('.')]
    with_zero = [row for row in p_rows if row['value'].startswith('0.')]
    if without_zero and with_zero:
        first = without_zero[0]
        findings.append(finding('p-leading-zero-mixed', first['line'], first['value'],
                                'P values with and without a leading zero coexist.',
                                {'withoutZero': len(without_zero), 'withZero': len(with_zero)}))

    if any(row['spaced'] for row in p_rows) and any(not row['spaced'] for row in p_rows):
        first = next(row for row in p_rows if not row['spaced'])
        findings.append(finding('p-spacing-mixed', first['line'], first['raw'],
                                'P values with and without spaces around the operator coexist.',
                                {'spaced': sum(row['spaced'] for row in p_rows),
                                 'tight': sum(not row['spaced'] for row in p_rows)}))

    styles = {}
    for match in CI.finditer(text):
        if Decimal(match.group('low')) > Decimal(match.group('high')):
            findings.append(finding('ci-reversed', line_of(text, match.start()), match.group(0),
                                    'The lower interval limit exceeds the upper limit; verify the source result.',
                                    {'low': match.group('low'), 'high': match.group('high')}))
        style = match.group('open') + match.group('sep') + match.group('close')
        styles.setdefault(style, []).append(line_of(text, match.start()))
    if len(styles) > 1:
        line = min(line for lines in styles.values() for line in lines)
        findings.append(finding('ci-format-mixed', line, 'CI',
                                'Confidence intervals use more than one bracket/separator style.',
                                {'styles': {style: len(lines) for style, lines in styles.items()}}))

    if CI_SPACED.search(text) and CI_TIGHT.search(text):
        findings.append(finding('ci-space-mixed', line_of(text, CI_TIGHT.search(text).start()),
                                '95%CI', '`95%CI` and `95% CI` coexist.',
                                {'tight': len(CI_TIGHT.findall(text)), 'spaced': len(CI_SPACED.findall(text))}))

    if PERCENT_SPACED.search(text) and PERCENT_TIGHT.search(text):
        findings.append(finding('percent-space-mixed',
                                line_of(text, PERCENT_SPACED.search(text).start()), '%',
                                'Percentages with and without a space before `%` coexist.',
                                {'tight': len(PERCENT_TIGHT.findall(text)),
                                 'spaced': len(PERCENT_SPACED.findall(text))}))

    if PM_SPACED.search(text) and PM_TIGHT.search(text):
        findings.append(finding('pm-space-mixed', line_of(text, PM_SPACED.search(text).start()), '±',
                                'Plus-minus values with and without a space coexist.',
                                {'tight': len(PM_TIGHT.findall(text)),
                                 'spaced': len(PM_SPACED.findall(text))}))

    findings.sort(key=lambda row: (row['line'], row['kind']))
    report = report_payload(path, findings, {
        'pValues': len(p_rows), 'intervals': sum(len(lines) for lines in styles.values()),
    }, [], source_scope(raw))
    report['kind'] = 'number-reporting'
    return report


LABELS = {
    'p-out-of-range': 'P value or bound outside the probability range',
    'ci-reversed': 'confidence-interval limits are reversed',
    'p-zero': 'P value reported as an exact zero',
    'p-case-mixed': 'P and p label the same quantity',
    'p-leading-zero-mixed': 'leading-zero styles coexist',
    'p-spacing-mixed': 'spacing around the P operator differs',
    'ci-format-mixed': 'confidence-interval bracket/separator styles differ',
    'ci-space-mixed': '95%CI and 95% CI coexist',
    'percent-space-mixed': 'percent spacing differs',
    'pm-space-mixed': 'plus-minus spacing differs',
}


def render(report: dict, path: str) -> str:
    lines = [f'Number reporting audit: {path}',
             f"P values: {report['summary']['pValues']}; confidence intervals: {report['summary']['intervals']}.",
             'Scope: visible prose; tables, figures, captions, math and source syntax excluded.',
             'Precision and interval style remain governed by the journal profile.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
        lines.append('')
    for row in report['findings']:
        lines.append(f"[CHECK] L{row['line']} {row['kind']}: {LABELS[row['kind']]}")
        if row.get('text'):
            lines.append('  ' + row['text'][:150])
    if not report['candidateCount']:
        lines.append('[PASS] No P-value, interval or spacing candidates.')
    lines.append('These are reporting-convention candidates; verify the statistics themselves separately.')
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
