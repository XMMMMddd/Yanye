#!/usr/bin/env python3
"""Check that a full term precedes its abbreviation in reading order.

The rule is document-wide, not per section: a reader meets the title, the
abstract, the keywords, the table of contents (built from the headings) and
then the body. An abbreviation used in the title, a keyword or an abstract
before its full form is therefore a candidate even when the body defines it
later. In a Chinese document the definition must carry the Chinese full name,
the English full form and the abbreviation together, so
`单核苷酸多态性（SNP）` is flagged while
`单核苷酸多态性（single nucleotide polymorphism, SNP）` is not.

A declared full form written again after its abbreviation was defined is also a
candidate: from the definition onward the abbreviation is the normal form, and
headings are the only place the full term belongs. Occurrences inside another
abbreviation's definition, and occurrences in headings or captions (excluded
from the prose text), do not count as re-expansion.

A definition that arrives only after the full form was already used repeatedly
in the main text is also a candidate: the abbreviation belongs at the first
body use of the full form, so two or more full-form lines before the
definition are reported (abstract and keyword uses do not count, since each
domain defines its own abbreviations).

Full forms and abbreviations written separately (including Chinese names and
English initials such as 随机对照试验 / RCT) are candidates even for a single
abbreviation occurrence. Built-in research terms and linked official zh/en
banks provide possible pairs, not definitions or proof of semantic identity.

Headings are handled by check-heading-abbreviations.py, which reports the
heading's own abbreviation together with the line where the body first defines
it; this checker does not repeat those rows. Captions, tables, figures, math,
citation keys, labels, paths and code are excluded. Literal `\\input` /
`\\include` files are not expanded, so the report says when the selected file
is only part of the manuscript.

Every finding is a review candidate, not an automatic error: an established
method or dataset name may stand as it is, and a field-standard abbreviation
may be acceptable in a keyword. Pass those names with --exempt.

Usage: check-abbreviation-first-use.py SOURCE [--exempt "GWAS,SNP"] [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

from audit_project import load_project
from abbreviation_terms import full_form_index, load_banks

from audit_source import (
    ABBREVIATION_TOKEN,
    argument_end,
    definition_records,
    heading_spans,
    prose_source,
    report_payload,
    source_scope,
)

DEFAULT_EXEMPT = [
    "BIC", "BIC'", "AIC", "AICC", "RMSE", "MSE", "MAE", "ROC", "AUC",
    "ANOVA", "MANOVA", "ANCOVA", "MR-Egger",
    "KB", "MB", "GB", "TB", "PB", "Hz", "kHz", "MHz", "GHz", "THz",
    "kPa", "MPa", "GPa", "kW", "MW", "GW",
    "DNA", "RNA", "cDNA", "mRNA", "tRNA", "rRNA", "siRNA", "miRNA", "lncRNA", "shRNA",
    "DOI", "URL", "PDF", "HTML", "XML", "JSON", "CSV", "TSV", "UTF", "ASCII",
    "ORCID", "ISBN", "ISSN", "UK", "US", "USA", "EU", "UN", "MSc", "BSc", "MD", "IID",
]
ROMAN_NUMERALS = {"II", "III", "VI", "VII", "VIII", "IX", "XI", "XII"}
ROMAN_IV_CONTEXT = re.compile(
    r'(?:type|phase|stage|case|scenario|table|fig\.?|figure|section|sec\.?|'
    r'chapter|appendix|part|step|model|study|panel|cohort|class|group|grade|'
    r'tier|level|wave|visit|chromosome|arm|factor|criterion|method)\s+$',
    re.I,
)
ROMAN_IV_LIST = re.compile(r'(?:^|\b(?:I|II|III|V|VI)\s*(?:,|and|or|to|[-–—]+)\s*)$')

TITLE_COMMAND = re.compile(r'\\title\s*(?:\[[^\]]*\]\s*)?\{')
KEYWORD_COMMAND = re.compile(
    r'\\(?:keywords|keyword|keywordsCN|keywordsEN|Keywords|KeywordsCN|KeywordsEN)'
    r'\s*(?:\[[^\]]*\]\s*)?\{')
KEYWORD_ENVIRONMENT = re.compile(
    r'\\begin\s*\{(IEEEkeywords|keyword\*?|keywords\*?)\}(.*?)\\end\s*\{\1\}', re.S)
KEYWORD_LINE = re.compile(
    r'(?m)^[ \t]*(?:\\(?:textbf|emph|paragraph\*?|textit)\s*\{)?'
    r'(?:Keywords?|KEYWORDS|关键词|关键字)\s*[:：]?\s*\}?[:：]?\s*([^\n]+)')
ABSTRACT_ENVIRONMENT = re.compile(
    r'\\begin\s*\{(abstract\*?|abstracts|summary|cnabstract|cabstract|abstractCN|enabstract|eabstract|abstractEN)\}'
    r'.*?\\end\s*\{\1\}', re.S)
ABSTRACT_COMMAND = re.compile(r'\\abstract\s*\{')
ABSTRACT_HEAD = re.compile(r'\\makeabstract(?:CN|EN)head\b')
ABSTRACT_TITLES = {'摘要', '中文摘要', '英文摘要', 'abstract'}
BOUNDARY = re.compile(
    r'\\makeabstract(?:CN|EN)head\b|\\mainmatter\b|\\tableofcontents\b|'
    r'\\begin\s*\{thebibliography\}|\\chapter\b|\\section\b|\\(?:end\s*\{document\})')

PROBLEMS = {
    'title-abbreviation': 'abbreviation in title',
    'keyword-abbreviation': 'abbreviation in keywords',
    'abstract-undefined': 'used in abstract without a full form there',
    'abstract-before-definition': 'used in abstract before its full form',
    'body-before-definition': 'used in main text before its full form',
    'body-undefined': 'used at least three times in main text without a full form',
    'chinese-definition-missing-english': 'Chinese definition lacks the English full form',
    'definition-reexpanded': 'the full form is written again after its abbreviation was defined',
    'definition-late': 'the abbreviation is defined only after the full form was used repeatedly',
    'full-form-unlinked': 'a possible full form and abbreviation coexist without a definition in this domain',
}
PROBLEMS_ZH = {
    'title-abbreviation': '标题中出现了未展开的缩写',
    'keyword-abbreviation': '关键词中出现了未展开的缩写',
    'abstract-undefined': '摘要中使用了该缩写，但未在摘要内给出全称定义',
    'abstract-before-definition': '摘要中先使用了缩写，后文才给出定义',
    'body-before-definition': '正文中先使用了缩写，后文才给出定义',
    'body-undefined': '正文中出现 3 次以上但未找到全称定义',
    'chinese-definition-missing-english': '中文定义缺少英文全称',
    'definition-reexpanded': '定义缩写后后文再次写出了全称',
    'definition-late': '全称已多次出现后才在后文定义缩写',
    'full-form-unlinked': '同域内并存全称与缩写，但未建立括号定义关联',
}


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def normalize(token: str) -> str:
    token = token.replace('’', "'").replace('′', "'")
    # Ordinary modifiers are not new abbreviations (FGWAS-based, cis-SNP).
    # Keep distinct established method names such as MR-Egger intact.
    token = '-'.join(part for part in token.split('-') if not part.islower())
    if token.endswith('s') and re.fullmatch(r'[A-Z][A-Z0-9]+s', token):
        token = token[:-1]
    return token


def plain(text: str) -> str:
    """Visible words of a caption-like argument; line mapping is not used."""
    text = re.sub(r'\\[A-Za-z]+\*?', ' ', text)
    text = re.sub(r'\\.', ' ', text)
    return text.replace('{', ' ').replace('}', ' ')


def argument_spans(raw: str, pattern: re.Pattern) -> list[tuple[int, int]]:
    spans = []
    for match in pattern.finditer(raw):
        opening = match.end() - 1
        end = argument_end(raw, opening)
        spans.append((opening + 1, max(opening + 1, end - 1)))
    return spans


def heading_title(raw: str, heading: dict) -> str:
    return plain(raw[heading['start']:heading['end']])


def abstract_spans(raw: str) -> list[tuple[int, int]]:
    """Every abstract environment, head macro region and abstract heading."""
    spans = [(match.start(), match.end()) for match in ABSTRACT_ENVIRONMENT.finditer(raw)]
    spans.extend(argument_spans(raw, ABSTRACT_COMMAND))
    for match in ABSTRACT_HEAD.finditer(raw):
        boundary = BOUNDARY.search(raw, match.end())
        spans.append((match.end(), boundary.start() if boundary else len(raw)))
    headings = heading_spans(raw)
    for index, heading in enumerate(headings):
        title = re.sub(r'\s+|\\[A-Za-z]+|[#*:：]', '', heading_title(raw, heading)).lower()
        if title not in ABSTRACT_TITLES:
            continue
        end = len(raw)
        for later in headings[index + 1:]:
            if later['level'] <= heading['level']:
                end = later['start']
                break
        else:
            boundary = BOUNDARY.search(raw, heading['end'])
            if boundary:
                end = min(end, boundary.start())
        spans.append((heading['end'], end))
    merged: list[tuple[int, int]] = []
    for start, end in sorted(span for span in spans if span[1] > span[0]):
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def chinese_definition_without_english(text: str, abbr_start: int, abbreviation: str) -> bool:
    """True for `中文全称（缩写）` and other Chinese definitions missing English."""
    opening = max(text.rfind('（', 0, abbr_start), text.rfind('(', 0, abbr_start))
    if opening < 0:
        return False
    closing = [value for value in (text.find('）', abbr_start), text.find(')', abbr_start)) if value >= 0]
    if not closing:
        return False
    close = min(closing)
    if close <= opening:
        return False
    if not re.search(r'[\u3400-\u9fff]', text[max(0, opening - 14):opening]):
        return False
    content = re.sub(re.escape(abbreviation) + r's?', ' ', text[opening + 1:close])
    return not re.search(r'[A-Za-z]{3,}', content)


DASHES = '‐‑–—'


def cjk(char: str) -> bool:
    return bool(char) and '\u3400' <= char <= '\u9fff'


def full_form_pattern(full: str, *, plural=False, ignore_case=False) -> re.Pattern:
    """Match the declared full form, tolerating dash and CJK spacing variants.

    A mixed term such as `Rao–Blackwell 化` is written with and without the
    space around its Chinese suffix, and with different dash characters, so the
    pattern accepts both instead of demanding one literal spelling.
    """
    dash = '[-' + DASHES + ']+'
    parts: list[str] = []
    for index, char in enumerate(full):
        if char == '-' or char in DASHES:
            if not parts or parts[-1] != dash:
                parts.append(dash)
        elif char in ' \t\u3000':
            previous = full[index - 1] if index else ''
            following = full[index + 1] if index + 1 < len(full) else ''
            piece = r'[ \t\u3000]*' if cjk(previous) or cjk(following) else r'[ \t\u3000]+'
            if not parts or parts[-1] != piece:
                parts.append(piece)
        else:
            parts.append(re.escape(char))
    return re.compile(r'(?<![A-Za-z])' + ''.join(parts) + (r's?' if plural else '')
                      + r'(?![A-Za-z])', re.I if ignore_case else 0)


def definition_spans(text: str, definitions: dict[str, list[dict]]) -> list[tuple[int, int]]:
    """Spans of every declared full form, so a definition is not a re-expansion."""
    spans = []
    for records in definitions.values():
        for record in records:
            if 'fullStart' in record and 'fullEnd' in record:
                spans.append((record['fullStart'], record['fullEnd']))
                continue
            end = record['start']
            window = max(0, end - len(record['full']) - 24)
            found = list(full_form_pattern(record['full']).finditer(text, window, end))
            if found:
                match = found[-1]
                spans.append((match.start(), match.end()))
    return spans


def reexpanded_lines(text: str, record: dict, spans: list[tuple[int, int]]) -> list[int]:
    """Lines where the full form is written after this definition.

    The occurrence that introduces the definition is not a re-expansion, and an
    occurrence inside another abbreviation's definition names that other term.
    """
    pattern = full_form_pattern(record['full'])
    found = {line_of(text, match.start()) for match in pattern.finditer(text)
             if match.start() > record['start']
             and not any(start <= match.start() < end for start, end in spans)}
    return sorted(found)


def is_roman_numeral_iv(text: str, start: int, end: int) -> bool:
    before = text[max(0, start - 32):start]
    if ROMAN_IV_CONTEXT.search(before) or ROMAN_IV_LIST.search(before):
        return True
    after = text[end:min(len(text), end + 20)]
    return bool(re.match(r'\s*(?:,|and|or|[-–—]+)\s*(?:I|II|III|V|VI)\b', after))


def token_positions(text: str, start: int = 0, end: int | None = None,
                    defined_tokens: set[str] | None = None) -> dict[str, list[int]]:
    positions = {}
    for match in ABBREVIATION_TOKEN.finditer(text, start, len(text) if end is None else end):
        raw_token = match[1]
        if not re.search(r'[A-Z]{2}', raw_token):
            continue
        norm = normalize(raw_token)
        if norm in ROMAN_NUMERALS and (not defined_tokens or norm not in defined_tokens):
            continue
        if norm == 'IV' and (not defined_tokens or norm not in defined_tokens) and is_roman_numeral_iv(text, match.start(), match.end()):
            continue
        positions.setdefault(norm, []).append(match.start())
    return positions


def compound_parts_defined(token: str, defined: set[str], exempt: set[str]) -> bool:
    """True if a hyphenated token combines only defined/exempt acronyms and ordinary words."""
    if '-' not in token:
        return False
    parts = [part for part in token.split('-') if part]
    if len(parts) < 2:
        return False
    has_defined = False
    for part in parts:
        if not re.search(r'[A-Z]{2}', part):
            continue
        norm = normalize(part)
        if norm in defined:
            has_defined = True
        elif norm in exempt:
            continue
        else:
            return False
    return has_defined


def line_excerpt(raw: str, line: int, token: str) -> str:
    if line <= 0:
        return token
    lines = raw.splitlines()
    if line > len(lines):
        return token
    snippet = re.sub(r'\s+', ' ', lines[line - 1]).strip()
    return f'{token}: {snippet[:140]}' if snippet else token


def audit(raw: str, path: str, exempt: set[str], glossary=()) -> dict:
    body = prose_source(raw, path)
    zones: list[tuple[int, int, str]] = []
    title_spans = argument_spans(raw, TITLE_COMMAND)
    keyword_spans = argument_spans(raw, KEYWORD_COMMAND)
    keyword_spans += [(match.start(2), match.end(2)) for match in KEYWORD_ENVIRONMENT.finditer(raw)]
    if not title_spans:
        for heading in heading_spans(raw):
            if heading['level'] == 1:
                title_spans = [(heading['start'], heading['end'])]
                break
    keyword_spans += [(match.start(1), match.end(1)) for match in KEYWORD_LINE.finditer(raw)]
    abstracts = abstract_spans(raw)
    for start, end in title_spans:
        zones.append((start, end, 'title'))
    for start, end in keyword_spans:
        zones.append((start, end, 'keywords'))
    for start, end in abstracts:
        zones.append((start, end, 'abstract'))

    def zone_at(position: int) -> str:
        for start, end, name in zones:
            if start <= position < end:
                return name
        return 'body'

    def in_spans(position: int, spans: list[tuple[int, int]]) -> bool:
        return any(start <= position < end for start, end in spans)

    definitions: dict[str, list[dict]] = {}
    for abbreviation, records in definition_records(body, include_chinese=True).items():
        key = normalize(abbreviation)
        definitions.setdefault(key, []).extend(records)
    for records in definitions.values():
        records.sort(key=lambda record: record['start'])
    defined_tokens = set(definitions)

    body_tokens = token_positions(body, defined_tokens=defined_tokens)
    title_tokens, keyword_tokens = {}, {}
    for spans, target in ((title_spans, title_tokens), (keyword_spans, keyword_tokens)):
        for start, end in spans:
            for token, positions in token_positions(raw, start, end, defined_tokens=defined_tokens).items():
                target.setdefault(token, []).extend(positions)

    spans = definition_spans(body, definitions)

    tokens = set(body_tokens) | set(title_tokens) | set(keyword_tokens)
    tokens |= set(definitions)
    tokens -= exempt
    possible_forms = full_form_index(tokens, glossary)

    abstract_defined_tokens = {
        tok for tok, recs in definitions.items()
        if any(zone_at(r['start']) == 'abstract' for r in recs)
    }
    body_defined_tokens = {
        tok for tok, recs in definitions.items()
        if any(zone_at(r['start']) == 'body' for r in recs)
    }

    findings, reference = [], []
    for token in sorted(tokens):
        positions = body_tokens.get(token, [])
        title_positions = title_tokens.get(token, [])
        keyword_positions = keyword_tokens.get(token, [])
        token_definitions = definitions.get(token, [])
        problems: list[str] = []
        if title_positions:
            problems.append('title-abbreviation')
        if keyword_positions:
            problems.append('keyword-abbreviation')

        for start, end in abstracts:
            inside = [position for position in positions
                      if start <= position < end
                      and not in_spans(position, title_spans)
                      and not in_spans(position, keyword_spans)]
            if not inside:
                continue
            defined = [record for record in token_definitions
                       if start <= record['start'] < end
                       and not in_spans(record['start'], title_spans)
                       and not in_spans(record['start'], keyword_spans)]
            if not defined:
                if not compound_parts_defined(token, abstract_defined_tokens, exempt):
                    if 'abstract-undefined' not in problems:
                        problems.append('abstract-undefined')
            elif min(inside) < min(record['start'] for record in defined):
                if 'abstract-before-definition' not in problems:
                    problems.append('abstract-before-definition')

        body_positions = [position for position in positions if zone_at(position) == 'body']
        body_definitions = [record for record in token_definitions if zone_at(record['start']) == 'body']
        # A dictionary match is evidence for a review candidate, never a
        # fabricated definition. Even one RCT matters when 随机对照试验 is
        # written elsewhere in this same domain without linking the names.
        forms = []
        if body_positions and not body_definitions and not compound_parts_defined(token, body_defined_tokens, exempt):
            candidates = possible_forms.get(token, []) + [record['full'] for record in token_definitions]
            possible_matches = []
            for full in dict.fromkeys(candidates):
                pattern = full_form_pattern(full, plural=not re.search(r'[\u3400-\u9fff]', full),
                                            ignore_case=True)
                matches = [match for match in pattern.finditer(body) if zone_at(match.start()) == 'body'
                           and not in_spans(match.start(), spans)]
                for match in matches:
                    possible_matches.append((match.start(), match.end(), full, match[0]))
            # Prefer the longest name at an overlapping position, e.g.
            # 孟德尔随机化研究 must not also count as 孟德尔随机化.
            grouped, last_end = {}, -1
            for start, end, full, observed in sorted(possible_matches, key=lambda item: (item[0], -item[1])):
                if start < last_end:
                    continue
                last_end = end
                grouped.setdefault(full, []).append({'line': line_of(body, start), 'text': observed})
            for full, occurrences in grouped.items():
                forms.append({'form': full, 'line': occurrences[0]['line'],
                              'count': len(occurrences), 'occurrences': occurrences})
            if forms:
                forms.sort(key=lambda form: form['line'])
                problems.append('full-form-unlinked')
        early_full: list[int] = []
        later_full: list[int] = []
        if body_definitions:
            first = body_definitions[0]
            early_full = sorted({line_of(body, match.start())
                                 for match in full_form_pattern(first['full']).finditer(body)
                                 if match.start() < first['start']
                                 and zone_at(match.start()) == 'body'
                                 and not in_spans(match.start(), spans)})
            if len(early_full) >= 2:
                problems.append('definition-late')
            later_full = reexpanded_lines(body, first, spans)
            if later_full:
                problems.append('definition-reexpanded')
        if body_positions and body_definitions:
            if min(body_positions) < min(record['start'] for record in body_definitions):
                problems.append('body-before-definition')
        elif body_positions and not body_definitions:
            if len(body_positions) >= 3 and not forms and not compound_parts_defined(token, body_defined_tokens, exempt):
                problems.append('body-undefined')

        chinese = [record for record in token_definitions
                   if not re.search(r'[A-Za-z]', record['full'])
                   and chinese_definition_without_english(body, record['start'], token)]
        if chinese:
            problems.append('chinese-definition-missing-english')

        all_positions = positions + title_positions + keyword_positions
        first = min(all_positions) if all_positions else None
        first_line = line_of(raw, first) if first is not None else 0
        definition = token_definitions[0] if token_definitions else None
        status = 'review' if problems else ('undefined' if not token_definitions else 'ok')
        summary_text = definition['full'] if definition else ' / '.join(form['form'] for form in forms)
        if not summary_text:
            summary_text = line_excerpt(raw, first_line, token)
        message = '；'.join(PROBLEMS_ZH[flag] for flag in problems) if problems else ''
        row = {
            'kind': 'abbreviation-first-use',
            'line': first_line,
            'endLine': first_line,
            'token': token,
            'text': summary_text,
            'message': message,
            'flags': problems,
            'status': status,
            'severity': 'review' if status == 'review' else 'info',
            'metrics': {
                'firstUseZone': zone_at(first) if first is not None else 'body',
                'firstUseLine': first_line,
                'definitionLine': definition['line'] if definition else 0,
                'definitionFull': definition['full'] if definition else '',
                'occurrences': len(all_positions),
                'bodyCount': len(body_positions),
                'priorFullFormLines': early_full,
                'reexpansionLines': later_full,
                'forms': forms,
            },
        }
        (findings if status == 'review' else reference).append(row)

    report = report_payload(path, findings, {
        'abbreviations': len(tokens),
        'defined': sum(1 for row in findings + reference if row['metrics']['definitionLine']),
        'title': sum(1 for row in findings if 'title-abbreviation' in row['flags']),
        'keywords': sum(1 for row in findings if 'keyword-abbreviation' in row['flags']),
        'abstract': sum(1 for row in findings if any(flag.startswith('abstract-') for flag in row['flags'])),
        'undefined': sum(1 for row in reference if row['status'] == 'undefined'),
        'reexpanded': sum(1 for row in findings if 'definition-reexpanded' in row['flags']),
        'lateDefinitions': sum(1 for row in findings if 'definition-late' in row['flags']),
        'unlinkedFullForms': sum(1 for row in findings if 'full-form-unlinked' in row['flags']),
    }, reference, source_scope(raw))
    report['kind'] = 'abbreviation-first-use'
    report['thresholds'] = {'exempt': sorted(exempt)}
    return report


def render(report: dict, path: str) -> str:
    lines = [f'Abbreviation first-use audit: {path}',
             f"Abbreviations checked: {report['summary']['abbreviations']} (defined: {report['summary']['defined']}).",
             'Scope: title, keywords, abstract domains and main text; headings and captions are separate checks.',
             'Reading order: title -> abstract -> keywords -> table of contents -> body.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
        lines.append('')
    rows = [row for row in report['findings'] if row['status'] == 'review']
    if rows:
        lines.append('[CHECK] First-use or definition-order candidates:')
        for row in rows:
            labels = '; '.join(PROBLEMS[flag] for flag in row['flags'])
            detail = f"  {row['token']:<14} L{row['metrics']['firstUseLine']} ({row['metrics']['firstUseZone']})"
            if row['metrics']['definitionLine']:
                detail += f"  defined L{row['metrics']['definitionLine']}"
            if row['metrics'].get('priorFullFormLines'):
                detail += ('  full form already used L'
                           + ', L'.join(str(line) for line in row['metrics']['priorFullFormLines']))
            if row['metrics'].get('reexpansionLines'):
                detail += ('  full form re-expanded L'
                           + ', L'.join(str(line) for line in row['metrics']['reexpansionLines']))
            for form in row['metrics'].get('forms', []):
                detail += f"  possible full form L{form['line']}: {form['form']}"
            lines.append(f'{detail}  <- {labels}')
        lines.append('')
    undefined = [row for row in report['reference'] if row['status'] == 'undefined']
    if undefined:
        lines.append('[Info] No full-form definition found (may be an established name):')
        lines.append('  ' + ', '.join(f"{row['token']} ({row['metrics']['occurrences']})" for row in undefined))
        lines.append('')
    if not report['candidateCount']:
        lines.append('[PASS] No first-use or definition-order candidates.')
    lines.append('A full form must appear before the abbreviation in reading order, in every domain, '
                 'and the definition belongs at the first body use of the full form; '
                 'field-standard names may be exempt.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--exempt', default='')
    parser.add_argument('--no-default-exempt', action='store_true')
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--glossary', help='Official Chinese/English terminology bank')
    parser.add_argument('--linked-glossary', action='append', default=[])
    parser.add_argument('--skip-project-glossary', action='store_true')
    args = parser.parse_args()
    exempt = set() if args.no_default_exempt else set(DEFAULT_EXEMPT)
    exempt.update(value.strip() for value in args.exempt.split(',') if value.strip())
    try:
        document = load_project(args.file)
        raw = document.text
        sidecar = Path(args.file).absolute().parent / '.academic-writing-terms.json'
        paths = ([sidecar] if sidecar.exists() and not args.skip_project_glossary else [])
        paths += [path for path in [args.glossary, *args.linked_glossary] if path]
        glossary, states = load_banks(paths)
        report = audit(raw, args.file, exempt, glossary)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    document.sources.extend(states)
    document.map_report(report)
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
