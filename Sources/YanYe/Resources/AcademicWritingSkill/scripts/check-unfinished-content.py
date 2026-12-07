#!/usr/bin/env python3
"""Find explicit drafting markers and empty captions, without inventing content."""
from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys

from audit_project import directive_text, load_project
from audit_source import argument_end, visible_text, prose_source, report_payload, emit_report, is_latex


MARKER = re.compile(r'(?<![A-Za-z])(?:TODO|TBD|FIXME)(?![A-Za-z])'
                    r'|待补充|待完善|待核实|此处填写|请在此填写'
                    r'|(?:图|表|公式|章节|Figure|Fig\.|Table|Section|Eq\.)\s*(?:[Xx]{2,}|[?？]{2,})(?![A-Za-z])')


def audit(raw, path):
    text = prose_source(raw, path, include_captions=True, remove_headings=False)
    findings = []

    def add(kind, match, source):
        line = source.count('\n', 0, match.start()) + 1
        begin, end = source.rfind('\n', 0, match.start()) + 1, source.find('\n', match.end())
        findings.append({'kind': kind, 'line': line, 'endLine': source.count('\n', 0, match.end()) + 1,
                         'severity': 'review', 'token': match[0],
                         'text': source[begin:end if end >= 0 else len(source)].strip(), 'flags': [kind]})

    for match in MARKER.finditer(text):
        add('draft-placeholder', match, text)
    if is_latex(raw, path):
        source = directive_text(raw)
        for match in re.finditer(r'\\todo\b', source):
            add('todo-command', match, source)
        for match in re.finditer(r'\\(?:caption|subcaption|captionof)\*?\s*(?:\[[^\]]*\]\s*)?\{', source):
            start = match.end() - 1
            end = argument_end(source, start)
            if match[0].startswith('\\captionof'):
                following = re.match(r'\s*\{', source[end:])
                if not following:
                    continue
                start = end + following.end() - 1
                end = argument_end(source, start)
            if not visible_text(source[start + 1:end - 1], latex=True).strip():
                add('empty-caption', match, source)
    findings.sort(key=lambda row: (row['line'], row['kind']))
    report = report_payload(path, findings)
    report['kind'] = 'unfinished-content'
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file', type=Path)
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        report = document.map_report(audit(document.text, str(args.file)))
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    emit_report('Unfinished content audit: ' + str(args.file), report, args.json)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
