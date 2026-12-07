#!/usr/bin/env python3
"""Audit abbreviation frequency per abstract/body domain; findings need review.

Usage: check-abbreviation-frequency.py SOURCE [--min 3] [--json]
       [--exempt "BIC,BIC',AIC,RMSE"] [--no-default-exempt]
Literal .tex input/include files are read in document order. No TeX is executed.
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
from collections import Counter

DEFAULT_EXEMPT = [
    "BIC", "BIC'", "AIC", "AICC", "RMSE", "MSE", "MAE", "ROC", "AUC",
    "ANOVA", "MANOVA", "ANCOVA", "MR-Egger",
    "KB", "MB", "GB", "TB", "PB", "Hz", "kHz", "MHz", "GHz", "THz",
    "kPa", "MPa", "GPa", "kW", "MW", "GW",
    "DNA", "RNA", "cDNA", "mRNA", "tRNA", "rRNA", "siRNA", "miRNA", "lncRNA", "shRNA",
    "DOI", "URL", "PDF", "HTML", "XML", "JSON", "CSV", "TSV", "UTF", "ASCII",
    "ORCID", "ISBN", "ISSN", "UK", "US", "USA", "EU", "UN", "MSc", "BSc", "MD", "IID",
    "II", "III", "VI", "VII", "VIII", "IX", "XI", "XII",
]
TOKEN_RE = re.compile(r"(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*(?:[-'’′][A-Za-z0-9]+)*['’′]?)(?![A-Za-z0-9])")
COMMAND_RE = re.compile(r"\\([A-Za-z@]+)\*?")
LITERAL_RE = re.compile(
    r"\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment|thebibliography|filecontents\*?)\}.*?\\end\{\1\}", re.S)
ABSTRACT_KINDS = {
    'abstract': 'abstract', 'abstract*': 'abstract',
    'cnabstract': 'abstract-cn', 'cabstract': 'abstract-cn', 'abstractCN': 'abstract-cn',
    'enabstract': 'abstract-en', 'eabstract': 'abstract-en', 'abstractEN': 'abstract-en',
}
LABELS = {'abstract': 'Abstract', 'abstract-cn': 'Chinese abstract',
          'abstract-en': 'English abstract', 'main': 'Main text'}
# Identifier and metadata arguments must not become manuscript tokens.
DROP_COMMANDS = set(('label ref eqref pageref autoref nameref cref Cref vref '
                     'includegraphics includepdf usepackage documentclass input include '
                     'bibliography bibliographystyle addbibresource nocite bibitem '
                     'url path nolinkurl index glossary addcontentsline '
                     'title author date englishtitle enauthor ensupervisor '
                     'affil affiliation altaffiliation institute address email ead '
                     'corauth corauthref cortext orcid orcidlink thanks funding grant '
                     'runningtitle shorttitle titlerunning authorrunning ccsdesc '
                     'keywords keywordsCN keywordsEN setcounter setlength '
                     'newcommand renewcommand providecommand NewDocumentCommand RenewDocumentCommand '
                     'DeclareMathOperator hypersetup').split())


def strip_comments(text: str) -> str:
    # An even number of backslashes does not escape %, e.g. a LaTeX row break.
    return re.sub(r"(?m)(?<!\\)((?:\\\\)*)%[^\n]*", r"\1", text)


def group(text: str, start: int, opening='{', closing='}') -> tuple[str, int]:
    """Read a balanced argument, skipping escaped braces."""
    depth, i = 1, start + 1
    while i < len(text):
        if text[i] == '\\':
            i += 2
            continue
        if text[i] == opening:
            depth += 1
        elif text[i] == closing:
            depth -= 1
            if depth == 0:
                return text[start + 1:i], i + 1
        i += 1
    return text[start + 1:], len(text)


def skip_arguments(text: str, start: int) -> int:
    i = start
    while True:
        while i < len(text) and text[i].isspace():
            i += 1
        if i < len(text) and text[i] in '{[':
            _, i = group(text, i, text[i], '}' if text[i] == '{' else ']')
        else:
            return i


def mask_literals(text: str) -> str:
    text = LITERAL_RE.sub(' ', text)
    text = re.sub(r"\\verb\*?([^\w\s]).*?\1", ' ', text)
    text = re.sub(r'```.*?```|~~~.*?~~~|`[^`\n]*`', ' ', text, flags=re.S)
    return text


def load_source(path: Path, stack=(), budget=None, project_root=None) -> str:
    from audit_project import load_project
    return mask_literals(strip_comments(load_project(path).text))


def normalize_token(token: str) -> str | None:
    token = token.replace('’', "'").replace('′', "'")
    # Ordinary capitalized names (Hardy-Weinberg, Genome-Wide) are not acronyms.
    if not re.search(r'[A-Z]{2}', token):
        return None
    parts = token.split('-')
    if len(parts) > 1:
        # SNP-based and cis-SNP count the acronym; preserve names such as MR-Egger.
        parts = [part for part in parts if not part.islower()]
        token = '-'.join(parts)
    if token.endswith('s') and re.fullmatch(r'[A-Z][A-Z0-9]+s', token):
        token = token[:-1]
    return token or None


def clean(text: str, aliases=None) -> str:
    """Keep visible text, including formatting arguments; drop identifier arguments."""
    text = mask_literals(strip_comments(text))
    # Markdown links keep labels, not their URLs. Code and URLs are not prose.
    text = re.sub(r'```.*?```|`[^`\n]*`', ' ', text, flags=re.S)
    text = re.sub(r'\[([^]\n]+)\]\([^)]*\)', r'\1', text)
    text = re.sub(r'https?://[^\s{}<>]+', ' ', text)
    out, pos = [], 0
    while match := COMMAND_RE.search(text, pos):
        out.append(text[pos:match.start()])
        cmd = match.group(1)
        end = match.end()
        if cmd in DROP_COMMANDS or re.fullmatch(r'(?:[A-Za-z]*cite[A-Za-z]*|[A-Za-z]*cites)', cmd, re.I):
            end = skip_arguments(text, end)
            out.append(' ')
        elif cmd in {'href', 'hyperref'}:
            # href's first argument is a URL; hyperref's optional argument is a key.
            i = end
            while i < len(text) and text[i].isspace():
                i += 1
            if i < len(text) and text[i] == ('{' if cmd == 'href' else '['):
                _, end = group(text, i, text[i], '}' if text[i] == '{' else ']')
            out.append(' ')
        elif aliases and cmd in aliases:
            out.append(' ' + aliases[cmd] + ' ')
        else:
            # Do not count environment names such as abstractCN or TikZ identifiers.
            if cmd in {'begin', 'end'}:
                end = skip_arguments(text, end)
            out.append(' ')
        pos = end
    out.append(text[pos:])
    return ''.join(out).replace('{', ' ').replace('}', ' ')


def candidates(text: str) -> Counter:
    counts = Counter()
    for match in TOKEN_RE.finditer(text):
        if token := normalize_token(match.group(1)):
            counts[token] += 1
    return counts


def find_aliases(text: str) -> dict:
    aliases = {}
    pattern = re.compile(r'\\(?:newcommand|renewcommand|providecommand|DeclareMathOperator)\*?\s*\{\\([A-Za-z]+)\}\s*\{')
    for match in pattern.finditer(text):
        body, _ = group(text, match.end() - 1)
        visible = clean(body).strip()
        if TOKEN_RE.fullmatch(visible) and normalize_token(visible):
            aliases[match.group(1)] = normalize_token(visible)
    return aliases


def split_domains(text: str) -> list[dict]:
    """Separate every abstract, including thesis headings, from the main text."""
    text = mask_literals(strip_comments(text))
    start = re.search(r'\\begin\s*\{document\}', text)
    if start:
        text = text[start.end():]
    text = re.split(r'\\(?:end\s*\{document\}|backmatter\b)', text, maxsplit=1)[0]
    has_mainmatter = bool(re.search(r'\\mainmatter\b', text))
    domains, occurrences = [], Counter()
    current = None if has_mainmatter else 'main'
    main_started = not has_mainmatter
    buffers = {'main': []}
    metadata = {'main': {'id': 'main', 'kind': 'main', 'label': LABELS['main']}}
    abstract_level = None
    abstract_environment = False

    def begin(kind):
        nonlocal current
        occurrences[kind] += 1
        ident = kind if occurrences[kind] == 1 else f'{kind}-{occurrences[kind]}'
        label = LABELS[kind] + (f' {occurrences[kind]}' if occurrences[kind] > 1 else '')
        metadata[ident] = {'id': ident, 'kind': kind, 'label': label}
        buffers[ident] = []
        domains.append(ident)
        current = ident

    event_re = re.compile(
        r'\\(?P<envaction>begin|end)\s*\{(?P<env>abstract\*?|cnabstract|enabstract|cabstract|eabstract|abstractCN|abstractEN)\}'
        r'|\\makeabstract(?P<language>CN|EN)head\b'
        r'|\\(?P<boundary>mainmatter|tableofcontents|keywordsCN|keywordsEN|keywords)\b'
        r'|\\(?:chapter|section)\*?\s*\{(?P<heading>[^{}]*)\}'
        r'|(?m:^[ \t]*(?P<hashes>#{1,6})[ \t]+(?P<mdheading>[^\n]+))')
    pos = 0
    for match in event_re.finditer(text):
        if match.start() < pos:
            continue
        if current is not None:
            buffers[current].append(text[pos:match.start()])
        heading = match.group('heading') or match.group('mdheading')
        if match.group('envaction') == 'begin':
            begin(ABSTRACT_KINDS[match.group('env')])
            abstract_environment = True
        elif match.group('envaction') == 'end':
            current = 'main' if main_started else None
            abstract_environment = False
        elif match.group('language'):
            begin('abstract-cn' if match.group('language') == 'CN' else 'abstract-en')
        elif heading is not None:
            title = re.sub(r'\\[A-Za-z]+|\s|[#*:：]', '', heading).lower()
            if title in {'摘要', '中文摘要', 'abstract', '英文摘要'}:
                begin('abstract-cn' if title in {'摘要', '中文摘要'} else 'abstract-en')
                abstract_level = len(match.group('hashes')) if match.group('hashes') else None
            elif not abstract_environment and (abstract_level is None or match.group('hashes') is None or len(match.group('hashes')) <= abstract_level):
                current = 'main' if main_started else None
                abstract_level = None
            if current == 'main':
                buffers[current].append(match.group(0))
        else:
            boundary = match.group('boundary')
            if boundary == 'mainmatter':
                main_started = True
            if boundary in {'mainmatter', 'tableofcontents'}:
                current = 'main' if main_started else None
            # Keyword arguments are removed by clean; the following structural
            # whitespace is not part of the abstract.
        pos = match.end()
        if match.group('boundary') in {'keywordsCN', 'keywordsEN', 'keywords'}:
            pos = skip_arguments(text, pos)
    if current is not None:
        buffers[current].append(text[pos:])
    return [{**metadata[ident], 'text': '\n'.join(buffers[ident])} for ident in [*domains, 'main']]


def audit(raw: str, minimum=3, exempt=None) -> dict:
    if exempt is None:
        exempt = set(DEFAULT_EXEMPT)
    aliases = find_aliases(raw)
    domains = split_domains(raw)
    counts = {domain['id']: candidates(clean(domain['text'], aliases)) for domain in domains}
    tokens = set().union(*(set(value) for value in counts.values()))
    entries = []
    for token in sorted(tokens, key=lambda t: (-sum(c[t] for c in counts.values()), t)):
        by_domain = {ident: value[token] for ident, value in counts.items()}
        problems = [ident for ident, count in by_domain.items() if 0 < count < minimum]
        status = 'exempt' if token in exempt else 'review' if problems else 'retained'
        entries.append({'token': token, 'counts': by_domain, 'status': status,
                        'problems': problems if status == 'review' else []})
    return {'threshold': minimum, 'domains': [{k: v for k, v in d.items() if k != 'text'} for d in domains],
            'entries': entries, 'candidateCount': sum(e['status'] == 'review' for e in entries)}


def render(report: dict, path: str, exempt: set) -> str:
    lines = [f'Abbreviation frequency audit: {path}',
             f"Threshold: at least {report['threshold']} occurrences per domain (each abstract and main text separately).",
             'Scope: document body; comments, preamble, citation keys, paths and bibliography excluded.',
             'Counts include abbreviation definitions; simple singular/plural forms are combined.',
             f"Exempt (established names / standard symbols): {', '.join(sorted(exempt)) or '(none)'}",
             f"Candidates: {report['candidateCount']}", '']
    labels = {d['id']: d['label'] for d in report['domains']}
    for status, heading in [('review', '[CHECK] Below threshold; review whether to write the term in full:'),
                            ('retained', '[Retained] Meets the frequency threshold in every domain where used:'),
                            ('exempt', '[Exempt] Established names / standard symbols:')]:
        rows = [entry for entry in report['entries'] if entry['status'] == status]
        if not rows:
            continue
        lines.append(heading)
        for entry in rows:
            counts = '  '.join(f'{ident}={n}' for ident, n in entry['counts'].items())
            why = ', '.join(labels[ident] for ident in entry['problems'])
            lines.append(f"  {entry['token']:<16} {counts}" + (f'  <- {why}' if why else ''))
        lines.append('')
    if not report['candidateCount']:
        lines.append('[PASS] No abbreviation-frequency review candidates.')
    lines.append('Findings are lexical review candidates, not automatic errors. Established names may be exempt; first definitions require a separate review.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--min', type=int, default=3)
    parser.add_argument('--exempt')
    parser.add_argument('--no-default-exempt', action='store_true')
    parser.add_argument('--json', action='store_true', help='machine-readable report plus human-readable output')
    args = parser.parse_args()
    if args.min < 1:
        parser.error('--min must be at least 1')
    exempt = set() if args.no_default_exempt else set(DEFAULT_EXEMPT)
    if args.exempt:
        exempt.update(value.strip() for value in args.exempt.split(',') if value.strip())
    try:
        from audit_project import load_project
        document = load_project(args.file)
        raw = mask_literals(strip_comments(document.text))
        report = audit(raw, args.min, exempt)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    output = render(report, args.file, exempt)
    print(json.dumps({'output': output, 'frequency': report, 'sources': document.sources}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
