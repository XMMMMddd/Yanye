#!/usr/bin/env python3
"""Report degree words and significance claims that carry no quantity.

The rule set asks for the quantity behind a degree word and reserves
`显著`/`significant` for statistical significance backed by a test and a
P value. This checker therefore reports two kinds of sentence-level candidate:

  degree-word          `明显`, `显著地`, `大大`, `substantially`, `markedly`,
                       `remarkably`, `strongly`, `clearly` and their kin in a
                       sentence that carries no number, percentage, interval,
                       test or P value
  significance-unbacked
                       `显著` or `significant` used as a degree word, without a
                       P value in the same sentence

A measurement, interval or test in the sentence can clear a degree word;
calendar dates and sample counts alone do not. A
significance claim needs a P value specifically. The checker does not decide
whether the evidence is valid, whether the sentence belongs in results or
discussion, or whether `显著` refers to a statistical result described
elsewhere. Tables, figures, captions, display math and source syntax are
excluded; each finding is a review candidate.

Usage: check-claim-strength.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

from audit_project import load_project
from ai_detection import apply_ai_detection

from audit_source import prose_source, report_payload, source_scope

# Longest form first inside one alternation; lookaheads keep `显著` out of
# `显著性` (a statistical noun) and keep `大幅度` from also matching `大幅`.
TERMS = [
    ('显著地', 'significance', r'显著地'),
    ('显著', 'significance', r'显著(?![性地度])'),
    ('明显地', 'degree', r'明显地'),
    ('明显', 'degree', r'明显(?![地性])'),
    ('极大地', 'degree', r'极大地'),
    ('极大', 'degree', r'极大(?![地值似])'),
    ('非常', 'degree', r'非常'),
    ('相当', 'degree', r'相当'),
    ('大幅度', 'degree', r'大幅度'),
    ('大幅', 'degree', r'大幅(?!度)'),
    ('大大', 'degree', r'大大'),
    ('尤为', 'degree', r'尤为'),
    ('极其', 'degree', r'极其'),
    ('极为', 'degree', r'极为'),
    ('significantly', 'significance', r'(?<![A-Za-z])significantly(?![A-Za-z])'),
    ('significant', 'significance', r'(?<![A-Za-z-])significant(?![A-Za-z]|\s+(?:figures|digits|others)\b)'),
    ('substantially', 'degree', r'(?<![A-Za-z])substantially(?![A-Za-z])'),
    ('markedly', 'degree', r'(?<![A-Za-z])markedly(?![A-Za-z])'),
    ('dramatically', 'degree', r'(?<![A-Za-z])dramatically(?![A-Za-z])'),
    ('remarkably', 'degree', r'(?<![A-Za-z])remarkably(?![A-Za-z])'),
    ('strongly', 'degree', r'(?<![A-Za-z])strongly(?![A-Za-z])'),
    ('greatly', 'degree', r'(?<![A-Za-z])greatly(?![A-Za-z])'),
    ('considerably', 'degree', r'(?<![A-Za-z])considerably(?![A-Za-z])'),
    ('clearly', 'degree', r'(?<![A-Za-z])clearly(?![A-Za-z])'),
    ('obviously', 'degree', r'(?<![A-Za-z])obviously(?![A-Za-z])'),
]
TERM_PATTERNS = [(label, kind, re.compile(pattern, re.I)) for label, kind, pattern in TERMS]

P_VALUE = re.compile(
    r'(?<![A-Za-z])[Pp]\s*(?:值\s*)?(?:<=|>=|[<>=≤≥＝])\s*'
    r'[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?(?![A-Za-z0-9_]|\.\d)')
QUANTITY = re.compile(
    r'\d+(?:\.\d+)?\s*(?:%|％|倍|mg|kg|g|mL|L|mmol|μmol|nmol|'
    r'SD|SE|CI|分|天|小时|周|岁)'
    r'|\d+(?:\.\d+)?\s*(?:±|[-–])\s*\d'
    r'|\b95\s*%\s*(?:CI|置信区间|可信区间)|置信区间|可信区间|\bCI\b|\bOR\b|\bHR\b|\bRR\b|\bβ\b'
    r'|检验|统计量|P\s*值')
METRIC_VALUE = re.compile(
    r'(?:准确率|精度|召回率|灵敏度|特异度|误差|系数|效应值|'
    r'\b(?:accuracy|precision|recall|AUC|F1|error|coefficient)\b)\s*'
    r'(?:为|达到|提高至|降低至|从|[=：:（(]|of\b|was\b|is\b|from\b|increased\s+to\b)\s*'
    r'(?:\d+(?:\.\d+)?|\.\d+)', re.I)

SENTENCE_END = re.compile(r'[。！？!?]|(?<=\.)[ \t]+(?=[A-Z0-9“"(\[])'
                         r'|(?<=[.。！？!?])[ \t]*\r?\n[ \t]*|(?:\r?\n[ \t]*){2,}')


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def sentence_spans(text: str) -> list[tuple[int, int]]:
    spans, start = [], 0
    for match in SENTENCE_END.finditer(text):
        end = match.start() + 1 if text[match.start()] == '.' else match.end()
        if text[start:end].strip():
            spans.append((start, end))
        start = end
    if text[start:].strip():
        spans.append((start, len(text)))
    return spans


def audit(raw: str, path: str, min_sentence: int = 6) -> dict:
    text = prose_source(raw, path, display_boundary=True)
    findings = []
    examined = 0
    by_term: dict[str, int] = {}
    for start, end in sentence_spans(text):
        sentence = re.sub(r'\s+', ' ', text[start:end]).strip()
        if len(sentence) < min_sentence:
            continue
        examined += 1
        has_p = bool(P_VALUE.search(sentence))
        has_quantity = has_p or bool(QUANTITY.search(sentence) or METRIC_VALUE.search(sentence))
        occupied: list[tuple[int, int]] = []
        for label, kind, pattern in TERM_PATTERNS:
            for match in pattern.finditer(text, start, end):
                if any(match.start() < b and a < match.end() for a, b in occupied):
                    continue
                occupied.append((match.start(), match.end()))
                if kind == 'significance':
                    if has_p:
                        continue
                    flag = 'no-p-value'
                else:
                    if has_quantity:
                        continue
                    flag = 'no-quantity'
                by_term[label] = by_term.get(label, 0) + 1
                findings.append({
                    'kind': 'significance-unbacked' if kind == 'significance' else 'degree-word',
                    'line': line_of(text, match.start()),
                    'endLine': line_of(text, match.end()),
                    'token': match.group(0),
                    'text': sentence[:300],
                    'flags': [flag],
                    'severity': 'review',
                    'metrics': {'hasP': has_p, 'hasQuantity': has_quantity},
                })
    findings.sort(key=lambda row: (row['line'], row['token']))
    report = report_payload(path, findings, {
        'sentences': examined,
        'byTerm': [{'token': token, 'count': count}
                   for token, count in sorted(by_term.items(), key=lambda item: (-item[1], item[0]))],
    }, [], source_scope(raw))
    report['kind'] = 'claim-strength'
    return report


def render(report: dict, path: str) -> str:
    lines = [f'Claim strength audit: {path}',
             f"Sentences examined: {report['summary']['sentences']}.",
             'Scope: visible prose; tables, figures, captions, display math and source syntax excluded.',
             'A degree word needs the quantity behind it; 显著/significant needs a P value.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
        lines.append('')
    for row in report['findings']:
        if row.get('metrics', {}).get('origin') == 'ai-detection':
            reason = row['message']
        elif row['kind'] == 'significance-unbacked':
            reason = 'no P value in the sentence'
        else:
            reason = 'no number, interval or test in the sentence'
        lines.append(f"[CHECK] L{row['line']} {row['token']}  <- {reason}")
        lines.append('  ' + row['text'][:160])
        if row.get('suggestion'):
            lines.append('  修改方向：' + row['suggestion'])
    if not report['candidateCount']:
        lines.append('[PASS] No unquantified degree words or unbacked significance claims.')
    lines.append('Findings are lexical candidates; confirm that the evidence is not stated in an adjacent sentence.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--min-sentence', type=int, default=6,
                        help='ignore sentences shorter than this many characters')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    if args.min_sentence < 1:
        parser.error('--min-sentence must be positive')
    try:
        document = load_project(args.file)
        raw = document.text
        report = audit(raw, args.file, args.min_sentence)
        apply_ai_detection(document, report, 'claim-strength')
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    document.map_report(report)
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
