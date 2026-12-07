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
from notation_source import MATH, notation_source

from audit_source import HARD_BREAK, argument_end, prose_source, report_payload, source_scope

# Longest form first inside one alternation; lookaheads keep `显著` out of
# `显著性` (a statistical noun) and keep `大幅度` from also matching `大幅`.
TERMS = [
    ('显著地', 'significance', r'显著地'),
    ('显著', 'significance', r'显著(?![性地度])'),
    ('明显地', 'degree', r'明显地'),
    ('明显', 'degree', r'明显(?![地性])'),
    ('极大地', 'degree', r'极大地'),
    ('极大', 'degree', r'极大(?![地值似化])'),
    ('非常', 'degree', r'非常(?!规)'),
    ('相当', 'degree', r'相当(?!于)'),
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

NUM_PATTERN = r'[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:(?:[eE][+-]?\d+)|(?:\s*[×x*]\s*10\^\{?[+-]?\d+\}?))?'
P_VALUE = re.compile(
    rf'(?<![A-Za-z])(?:'
    rf'(?:adjusted\s+)?[Pp](?:_[A-Za-z0-9]+)?(?:\s*[-–]?\s*values?|值)?'
    rf'|(?:BH[-–]?)?FDR|q(?:\s*[-–]?\s*values?)?|FWER|α|alpha'
    rf')\s*(?:<=|>=|[<>=≤≥＝])\s*{NUM_PATTERN}(?![A-Za-z0-9_]|\.\d)'
    rf'|\b(?:Bonferroni|FDR|Holm|BH)[-\s]+(?:corrected|adjusted)\s+[Pp](?:\s*[-–]?\s*values?)?\s*(?:<=|>=|[<>=≤≥＝])\s*{NUM_PATTERN}',
    re.I,
)
QUANTITY = re.compile(
    r'\d+(?:\.\d+)?\s*(?:%|％|倍|folds?|mg|kg|g|mL|L|mmol|μmol|nmol|ms|cm|mm|km|Hz|kHz|MHz|GHz|MB|GB|TB|'
    r'SD|SE|CI|IQR|SEM|分|天|小时|周|岁)'
    r'|\d+(?:\.\d+)?\s*(?:±|[-–]|to)\s*[+-]?\d'
    r'|(?:<=|>=|[=<>≤≥≈])\s*[+-]?(?:\d+(?:\.\d+)?|\.\d+)'
    r'|\b95\s*%\s*(?:CI|置信区间|可信区间)|置信区间|可信区间|标准差|标准误|四分位距|中位数|均值|比值比|风险比|相关系数'
    r'|\b(?:CI|OR|HR|RR|AUC|RMSE|MAE|MSE|F1|FDR|IQR|SEM|SD|SE|R\^2|R²)\b'
    r'|[ββαΔρτ]|检验|统计量|P\s*值')
METRIC_VALUE = re.compile(
    r'(?:准确率|精度|召回率|灵敏度|特异度|误差|偏差|系数|效应值|覆盖率|效能|功效|第一类错误|'
    r'\b(?:accuracy|precision|recall|AUC|F1|RMSE|MAE|MSE|error|bias|coverage|power|coefficient|correlation)\b)\s*'
    r'(?:为|达到|提高至|降低至|从|[=：:（(]|of\b|was\b|is\b|from\b|increased\s+to\b|decreased\s+to\b)\s*'
    r'(?:\d+(?:\.\d+)?|\.\d+)', re.I)

ABBREV = {
    'e.g', 'i.e', 'etc', 'vs', 'cf', 'fig', 'figs', 'eq', 'eqs', 'no', 'nos',
    'dr', 'prof', 'mr', 'mrs', 'ms', 'al', 'approx', 'resp', 'sect', 'sec', 'secs',
    'tab', 'tabs', 'ref', 'refs', 'ch', 'chaps', 'vol', 'vols', 'ed', 'eds',
    'app', 'thm', 'lem', 'prop', 'cor', 'def', 'alg', 'supp',
}
CJK_CHAR = re.compile(r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]')


def normalize_math_snippet(snippet: str) -> str:
    if snippet.startswith('$$') and snippet.endswith('$$'):
        inner = snippet[2:-2]
    elif snippet.startswith('$') and snippet.endswith('$'):
        inner = snippet[1:-1]
    elif (snippet.startswith('\\(') and snippet.endswith('\\)')) or (snippet.startswith('\\[') and snippet.endswith('\\]')):
        inner = snippet[2:-2]
    else:
        inner = snippet
    inner = (inner.replace(r'\%', '%').replace(r'\&', '&')
             .replace(r'\_', '_').replace(r'\#', '#').replace('~', ' '))
    for pattern, repl in (
        (r'\\(?:leqslant|leq|le)\b', ' <= '),
        (r'\\(?:geqslant|geq|ge)\b', ' >= '),
        (r'\\(?:neq|ne)\b', ' != '),
        (r'\\(?:approx|sim|simeq)\b', ' ≈ '),
        (r'\\pm\b', ' ± '),
        (r'\\(?:times|cdot)\b', ' × '),
        (r'\\lt\b', ' < '),
        (r'\\gt\b', ' > '),
        (r'\\alpha\b', 'α'),
        (r'\\beta\b', 'β'),
        (r'\\Delta\b', 'Δ'),
        (r'\\delta\b', 'δ'),
        (r'\\rho\b', 'ρ'),
        (r'\\tau\b', 'τ'),
    ):
        inner = re.sub(pattern, repl, inner)
    for _ in range(4):
        updated = re.sub(
            r'\\(?:text|mathrm|mathbf|mathit|mathsf|textbf|textit|boldsymbol|operatorname|emph)\s*\{([^{}]*)\}',
            r'\1',
            inner,
        )
        if updated == inner:
            break
        inner = updated
    inner = re.sub(r'_\{([^{}]+)\}', r'_\1', inner)
    inner = re.sub(r'\^\{([^{}]+)\}', r'^\1', inner)
    inner = re.sub(r'\\[,;:!\s]', ' ', inner)
    inner = inner.replace('{', '').replace('}', '')
    return re.sub(r'\s+', ' ', inner).strip()


def excluded_inline_spans(raw: str) -> list[tuple[int, int]]:
    spans = []
    for match in re.finditer(r'\\(?:caption|subcaption|footnote)\*?\s*(?:\[[^\]]*\]\s*)?\{', raw):
        end = argument_end(raw, match.end() - 1)
        spans.append((match.start(), end))
    return spans


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def sentence_spans(text: str) -> list[tuple[int, int]]:
    spans, start = [], 0
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if ch == HARD_BREAK or ch in '。！？!?':
            end = i + 1
            if text[start:end].strip():
                spans.append((start, end))
            start = end
            i = end
            continue
        if ch == '\n':
            j = i + 1
            while j < n and text[j] in ' \t\r':
                j += 1
            if j < n and text[j] == '\n':
                if text[start:i].strip():
                    spans.append((start, i))
                start = j + 1
                i = start
                continue
        elif ch == '.':
            j = i + 1
            if j < n and text[j] in ' \t\r\n':
                k = j
                while k < n and text[k].isspace():
                    k += 1
                tail = re.search(r'([A-Za-z][A-Za-z.]*)$', text[start:i])
                protected = False
                if tail:
                    last_word = tail.group(1).rstrip('.')
                    protected = last_word.lower() in ABBREV
                    if last_word.isupper() and last_word.lower() in {'mr', 'ms', 'dr'}:
                        protected = False
                    if last_word.lower() == 'etc' and k < n and text[k].isupper():
                        protected = False
                if not protected and (k >= n or text[k].isalnum() or text[k] in '“"([' or CJK_CHAR.match(text[k])):
                    end = i + 1
                    if text[start:end].strip():
                        spans.append((start, end))
                    start = end
                    i = end
                    continue
        i += 1
    if text[start:].strip():
        spans.append((start, len(text)))
    return spans


def audit(raw: str, path: str, min_sentence: int = 6) -> dict:
    text = prose_source(raw, path, display_boundary=True)
    notated = notation_source(raw, path)
    excluded = excluded_inline_spans(raw)
    findings = []
    examined = 0
    by_term: dict[str, int] = {}
    for start, end in sentence_spans(text):
        sentence_prose = re.sub(r'\s+', ' ', text[start:end]).strip()
        if len(sentence_prose) < min_sentence:
            continue
        # Restore inline math spans inside this sentence only, preserving offsets via raw slices.
        pieces, pos = [], start
        for m in MATH.finditer(notated, start, end):
            if m.group('env') or m[0].startswith(('$$', '\\[')):
                continue
            if any(a <= m.start() < b for a, b in excluded):
                continue
            if text[m.start():m.end()].strip():
                continue
            pieces.append(text[pos:m.start()])
            pieces.append(normalize_math_snippet(m[0]))
            pos = m.end()
        pieces.append(text[pos:end])
        sentence = re.sub(r'\s+', ' ', ''.join(pieces)).strip()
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
                    message = '句中使用了显著性措辞，但同句未检测到 P 值或检验阈值。'
                    suggestion = '若指统计显著性，补充对应检验与 P 值（或确认检验结果是否已在邻句给出）；否则改用具体差异量或中性描述。'
                else:
                    if has_quantity:
                        continue
                    flag = 'no-quantity'
                    message = f'使用了程度词「{match.group(0)}」，但同句未检测到具体数值、区间或统计检验。'
                    suggestion = '补充具体数值、差值、比值或区间以支撑程度判断，或删除主观程度修饰词。'
                by_term[label] = by_term.get(label, 0) + 1
                findings.append({
                    'kind': 'significance-unbacked' if kind == 'significance' else 'degree-word',
                    'line': line_of(text, match.start()),
                    'endLine': line_of(text, match.end()),
                    'token': match.group(0),
                    'text': sentence[:300],
                    'message': message,
                    'suggestion': suggestion,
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
