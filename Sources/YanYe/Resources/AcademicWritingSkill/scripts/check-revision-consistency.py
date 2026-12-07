#!/usr/bin/env python3
"""Compare two passages for observable form and protected-content changes.

The passages should cover the same scope. Additions, deletions and intentional
re-expansion of abbreviations is informational. Numbers, units, citations,
labels, negation and formula changes require review even when intentional.
This audit does not establish semantic or mathematical equivalence.
--strict exits 1 only for review candidates.
"""
from __future__ import annotations
import argparse
from pathlib import Path
import re
import sys
from audit_integrity import integrity_findings
from audit_source import (prose_source, definition_records, abbreviation_tokens,
                          report_payload, emit_report, source_scope)


def occurrences(text, phrase, ignore_case=False):
    body = r'\s+'.join(re.escape(part) for part in phrase.split())
    return list(re.finditer(r'(?<![A-Za-z0-9])' + body + r'(?![A-Za-z0-9])', text, re.I if ignore_case else 0))


def audit(source, revised, source_path, revised_path):
    original = prose_source(source, str(source_path), remove_headings=False)
    edited = prose_source(revised, str(revised_path), remove_headings=False)
    source_definitions = definition_records(original)
    revised_definitions = definition_records(edited)
    source_tokens, revised_tokens = set(abbreviation_tokens(original)), set(abbreviation_tokens(edited))
    findings, reference, seen = [], [], set()

    def add(kind, old, new, severity='review', metrics=None):
        matches = occurrences(edited, new) if new else []
        if not matches:
            matches = occurrences(edited, new, True) if new else []
        position = matches[0].start() if matches else 0
        line = edited.count('\n', 0, position) + 1 if matches else 0
        source_match = occurrences(original, old)
        related_line = original.count('\n', 0, source_match[0].start()) + 1 if source_match else 0
        lines = edited.split('\n')
        context = re.sub(r'\s+', ' ', lines[line - 1]).strip() if line else ''
        key = (kind, old, new, line)
        if key in seen:
            return
        seen.add(key)
        row = {'kind': kind, 'line': line, 'endLine': line, 'relatedLine': related_line,
               'text': context, 'token': old, 'sourceForm': old, 'revisedForm': new,
               'severity': severity, 'metrics': metrics or {}}
        (findings if severity == 'review' else reference).append(row)

    for token, records in source_definitions.items():
        established = {value['full'].casefold() for value in records}
        for record in revised_definitions.get(token, []):
            if record['full'].casefold() not in established:
                add('revision-expansion', records[0]['full'], record['full'])
        for full in dict.fromkeys(value['full'] for value in records):
            before = len(occurrences(original, full, True))
            after = len(occurrences(edited, full, True))
            if after > before:
                add('revision-reexpansion', full, full, 'info', {'before': before, 'after': after})
        if token in source_tokens and token not in revised_tokens:
            full = records[0]['full']
            if occurrences(edited, full, True) and not occurrences(edited, token, True):
                add('revision-abbreviation-removed', token, full, 'info')

    for token in sorted(source_tokens):
        old_variants = {match[0] for match in occurrences(original, token, True)}
        new_variants = {match[0] for match in occurrences(edited, token, True)}
        for variant in sorted(new_variants - old_variants):
            if variant != token:
                add('revision-capitalization', token, variant)

    hyphenated = set(re.findall(r'(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)+)(?![A-Za-z0-9])', original))
    for token in sorted(hyphenated):
        changed = token.replace('-', ' ')
        if occurrences(edited, changed) and not occurrences(edited, token):
            add('revision-hyphenation', token, changed)
    findings.extend(integrity_findings(source, revised, str(source_path), str(revised_path)))
    report = report_payload(revised_path, findings,
                            {'sourceDefinitions': len(source_definitions), 'sourceTokens': len(source_tokens),
                             'referenceCount': len(reference)}, reference,
                            source_scope(source) or source_scope(revised))
    report['summary']['sourceFile'] = str(source_path)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--revised', required=True, type=Path)
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--strict', action='store_true')
    args = parser.parse_args()
    try:
        source = args.source.read_text(encoding='utf-8-sig')
        revised = args.revised.read_text(encoding='utf-8-sig')
    except (OSError, UnicodeError) as error:
        print(f'Cannot read comparison passages: {error}', file=sys.stderr)
        return 2
    report = audit(source, revised, args.source, args.revised)
    emit_report(f'Revision consistency audit: {args.source} -> {args.revised}', report, args.json)
    return 1 if args.strict and report['candidateCount'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
