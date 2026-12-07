#!/usr/bin/env python3
"""Audit in-text citations against the bibliography and numeric order.

Checks are source-level:

  missing-bibliography-entry   a cite key has no .bib entry or \\bibitem
  duplicate-bibliography-entry a cited key appears twice in the bibliography
  numeric-citation-order       bracketed numeric citations first appear out of
                               ascending order (only for numeric styles)

A .bib file named by \\bibliography or \\addbibresource is indexed by entry
header only, retaining keys actually cited in the source. Unused entries and
bibliography fields are not audited. \\nocite is not an in-text citation.
\\bibitem entries in the source are checked on the same basis. When
no bibliography can be found, missing-key findings are suppressed and the
report says so instead of claiming the citations are clean.

Citation support, author-year form and reference style remain contextual: this
checker does not decide whether a citation supports its sentence, and numeric
ordering is journal-dependent. Included chapters are not expanded, so a key
defined there can look missing here; the report marks that scope limit.

Usage: check-citation-consistency.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

from audit_project import load_project

from audit_source import is_latex, prose_source, report_payload, source_scope

CITE = re.compile(
    r'\\(?:cite|citep|citet|citealp|citealt|citeauthor|citeyear|citeyearpar|'
    r'Citep|Citet|Citealp|Citealt|Citeauthor|autocite|Autocite|parencite|Parencite|'
    r'textcite|Textcite|footcite|Footcite|supercite|smartcite|nocite|Nocite)\*?'
    r'(?:\s*\[[^\]]*\])*\s*((?:\{[^{}]+\}\s*)+)')
CITE_KEY = re.compile(r'\{([^{}]+)\}')
BIBITEM = re.compile(r'\\bibitem\s*(?:\[[^\]]*\])?\s*\{([^{}]+)\}')
BIB_RESOURCE = re.compile(r'\\(?:bibliography|addbibresource)\s*(?:\[[^\]]*\]\s*)?\{([^{}]+)\}')
BIB_ENTRY = re.compile(
    r'(?m)^[ \t]*@(?!(?:string|comment|preamble)\b)([A-Za-z]+)\s*[{(]\s*([^,\s{}]+)\s*,')
NUMERIC = re.compile(r'\[(\d+(?:\s*[,，–-]\s*\d+)*)\]')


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


def bib_paths(source: str, path: str) -> list[Path]:
    base = Path(path).resolve().parent
    paths = []
    for match in BIB_RESOURCE.finditer(source):
        for value in (item.strip() for item in match.group(1).split(',')):
            if not value:
                continue
            candidate = Path(value)
            if candidate.suffix == '':
                candidate = candidate.with_suffix('.bib')
            target = candidate if candidate.is_absolute() else base / candidate
            paths.append(target)
    return paths


def parse_bib(path: Path, cited_keys: set[str]) -> tuple[dict[str, dict], list[str]]:
    entries = {}
    try:
        with path.open(encoding='utf-8-sig') as stream:
            pending, header_line = '', 0
            for line, text in enumerate(stream, 1):
                if re.match(r'^\s*@', text):
                    pending, header_line = text, line
                elif pending:
                    pending += text
                else:
                    continue
                match = BIB_ENTRY.match(pending)
                if match is None and ',' not in pending and len(pending) < 4096:
                    continue
                pending = ''
                if match is None or match.group(2) not in cited_keys:
                    continue
                key, entry_type = match.group(2), match.group(1)
                if key in entries:
                    entries[key]['duplicate'] = True
                    continue
                entries[key] = {'key': key, 'type': entry_type,
                                'file': path.name, 'line': header_line}
    except (OSError, UnicodeError):
        return {}, [str(path)]
    return entries, []


def numeric_sequences(prose: str, max_range: int = 50) -> list[dict]:
    rows = []
    for match in NUMERIC.finditer(prose):
        values = []
        for part in re.split(r'[,，]', match.group(1)):
            bounds = [value for value in re.split(r'[–-]', part) if value.strip()]
            if len(bounds) == 2 and bounds[0].strip().isdigit() and bounds[1].strip().isdigit():
                start, end = int(bounds[0]), int(bounds[1])
                if 0 < end - start <= max_range:
                    values.extend(range(start, end + 1))
                    continue
            for value in bounds:
                if value.strip().isdigit():
                    values.append(int(value))
        if values and min(values) >= 1:
            rows.append({'line': line_of(prose, match.start()), 'raw': match.group(0),
                         'values': values})
    return rows


def audit(raw: str, path: str, max_range: int = 50) -> dict:
    source = mask_comments_and_code(raw)
    # Mask citation commands first so a following printed [1-6] is not mistaken
    # for an optional command argument by the general prose extractor.
    citation_free = CITE.sub(lambda match: re.sub(r'[^\n\r]', ' ', match.group(0)), source)
    prose = prose_source(citation_free, path, include_captions=True, remove_headings=False)
    cited: list[str] = []
    cited_lines = {}
    for match in CITE.finditer(source):
        if re.match(r'\\[Nn]ocite\b', match.group(0)):
            continue
        for group in CITE_KEY.findall(match.group(1)):
            for key in (value.strip() for value in group.split(',')):
                if not key:
                    continue
                if key == '*':
                    continue
                cited.append(key)
                cited_lines.setdefault(key, line_of(source, match.start()))

    cited_set = set(cited)
    bib_items = {}
    bibliography_available = False
    for match in BIBITEM.finditer(source):
        bibliography_available = True
        key = match.group(1)
        if key not in cited_set:
            continue
        if key in bib_items:
            bib_items[key]['duplicate'] = True
        bib_items.setdefault(key, {'key': key, 'type': 'bibitem', 'file': Path(path).name,
                                   'line': line_of(source, match.start())})

    entries: dict[str, dict] = {}
    missing_files = []
    for bib in dict.fromkeys(bib_paths(source, path)) if cited_set else []:
        parsed, failures = parse_bib(bib, cited_set)
        missing_files.extend(failures)
        bibliography_available |= not failures
        for key, record in parsed.items():
            if key in entries:
                entries[key]['duplicate'] = True
                continue
            entries[key] = record

    bibliography = dict(bib_items)
    for key, record in entries.items():
        if key in bibliography:
            bibliography[key]['duplicate'] = True
        else:
            bibliography[key] = record
    findings = []
    if bibliography_available:
        for key in dict.fromkeys(cited):
            if key not in bibliography and not missing_files:
                findings.append({
                    'kind': 'missing-bibliography-entry', 'line': cited_lines[key], 'endLine': cited_lines[key],
                    'severity': 'review', 'token': key, 'text': key,
                    'message': f'引用键 `{key}` 在 .bib 或 \\bibitem 中未找到对应条目。',
                    'flags': ['missing-entry'], 'metrics': {},
                })
        for key, record in bibliography.items():
            if record.get('duplicate'):
                findings.append({
                    'kind': 'duplicate-bibliography-entry', 'line': cited_lines[key], 'endLine': cited_lines[key],
                    'severity': 'review', 'token': key,
                    'text': f"{key} ({record['file']}:{record['line']})",
                    'message': f'文献键 `{key}` 在参考文献库中重复定义。',
                    'flags': ['duplicate-entry'],
                    'metrics': {'bibFile': record['file'], 'bibLine': record['line']},
                })
    # Bracketed numbers are only treated as citations when the document uses literal
    # numeric brackets rather than LaTeX \cite{...} macros; otherwise intervals
    # such as `[1, 3]` in a \cite-based LaTeX paper would be flagged falsely.
    if (cited or bibliography) and not (is_latex(raw, path) and cited):
        highest = 0
        seen = set()
        for row in numeric_sequences(prose, max_range):
            new_values = list(dict.fromkeys(value for value in row['values'] if value not in seen))
            if new_values and (min(new_values) < highest or new_values != sorted(new_values)):
                findings.append({
                    'kind': 'numeric-citation-order', 'line': row['line'], 'endLine': row['line'],
                    'severity': 'review', 'token': row['raw'], 'text': row['raw'],
                    'message': f'数字引用 `{row["raw"]}` 首次出现顺序非升序，请核对排序或期刊格式。',
                    'flags': ['out-of-order'],
                    'metrics': {'citation': row['raw']},
                })
            highest = max(highest, max(row['values']))
            seen.update(row['values'])

    reference = []
    if cited_set and not bibliography_available:
        reference.append({
            'kind': 'bibliography-not-found', 'line': 0, 'endLine': 0, 'severity': 'info',
            'text': 'No .bib file or \\bibitem found; citation keys were not checked against a bibliography.',
            'metrics': {},
        })
    for missing in missing_files:
        reference.append({
            'kind': 'bibliography-file-missing', 'line': 0, 'endLine': 0, 'severity': 'info',
            'token': missing, 'text': missing, 'metrics': {},
        })

    findings.sort(key=lambda row: (row['line'], row['kind'], row['token']))
    report = report_payload(path, findings, {
        'citedKeys': len(cited), 'uniqueCited': len(cited_set),
        'bibEntries': len(bibliography),
        'duplicateEntries': sum(1 for record in bibliography.values() if record.get('duplicate')),
        'bibFiles': len({record['file'] for record in bibliography.values()}),
    }, reference, source_scope(source))
    report['kind'] = 'citation-consistency'
    return report


LABELS = {
    'missing-bibliography-entry': 'cite key has no bibliography entry',
    'duplicate-bibliography-entry': 'bibliography key is defined twice',
    'numeric-citation-order': 'numeric citations appear out of ascending order',
}


def render(report: dict, path: str) -> str:
    summary = report['summary']
    lines = [f'Citation consistency audit: {path}',
             f"Cited keys: {summary['citedKeys']} ({summary['uniqueCited']} unique); "
             f"matched cited entries: {summary['bibEntries']}.",
             'Scope: in-text citations only; bibliography headers are indexed for cited keys, not unused entries or fields. Literal chapters are expanded by the CLI.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Includes were not expanded; keys defined in other files can look missing.')
        lines.append('')
    for row in report['findings']:
        lines.append(f"[CHECK] {('L' + str(row['line'])) if row['line'] else '[bib]'} "
                     f"{row['kind']}: {LABELS[row['kind']]}")
        if row.get('text'):
            lines.append('  ' + row['text'])
    for row in report['reference']:
        lines.append(f"[Info] {row['kind']}: {row['text']}")
    if not report['candidateCount']:
        lines.append('[PASS] No citation-order or bibliography-consistency candidates.')
    lines.append('Citations must still be checked against the claim they support and the journal style.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--max-range', type=int, default=50,
                        help='expand a numeric citation range only when it spans at most this many entries')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    if args.max_range < 1:
        parser.error('--max-range must be positive')
    try:
        document = load_project(args.file)
        raw = document.text
        report = audit(raw, args.file, args.max_range)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    document.map_report(report)
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
