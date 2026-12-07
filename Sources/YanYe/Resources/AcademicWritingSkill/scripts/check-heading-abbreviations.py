#!/usr/bin/env python3
"""Review actual abbreviations in TeX or Markdown headings, with source evidence.

A body occurrence and a parenthetical definition are separate observations.
Field-dependent top-level heading preferences are information, not extra errors.
No document rendering, included-file expansion, or semantic full-form validation
is attempted. --exempt accepts explicitly approved heading terms.
"""
import argparse
from pathlib import Path
import re
import sys
from audit_project import load_project

from audit_source import (heading_spans, prose_source, abbreviation_tokens,
                          definition_records, report_payload, emit_report, source_scope, blank)


DEFAULT_EXEMPT = {
    'BIC', "BIC'", 'AIC', 'AICC', 'RMSE', 'MSE', 'MAE', 'ROC', 'AUC',
    'ANOVA', 'MANOVA', 'ANCOVA', 'MR-Egger', 'DNA', 'RNA', 'UK', 'US', 'USA',
    'II', 'III', 'VI', 'VII', 'VIII', 'IX', 'XI', 'XII',
}


def audit(raw, path, exempt=()):
    exempt = set(exempt) | DEFAULT_EXEMPT
    headings = heading_spans(raw)
    body = prose_source(raw, path)
    main = re.search(r'(?m)^[ \t]*\\mainmatter\b', raw)
    if main:
        body = blank(body[:main.end()]) + body[main.end():]
    for abstract in re.finditer(r'\\begin\{(abstract\*?|cnabstract|enabstract|cabstract|eabstract)\}.*?\\end\{\1\}', raw, re.S):
        body = body[:abstract.start()] + blank(body[abstract.start():abstract.end()]) + body[abstract.end():]
    definitions = definition_records(body, include_chinese=True)
    findings, reference = [], []
    for heading in headings:
        for token in abbreviation_tokens(heading['title']):
            if token == 'IV' and token not in definitions and re.search(
                    r'(?:type|phase|stage|case|scenario|table|fig\.?|figure|section|sec\.?|'
                    r'chapter|appendix|part|step|model|study|panel|cohort|class|group|grade)\s+IV\b',
                    heading['title'], re.I):
                continue
            pattern = re.compile(r'(?<![A-Za-z0-9])' + re.escape(token) + (r's?' if token.isupper() else '') + r'(?![A-Za-z0-9])')
            first = pattern.search(body)
            first_line = body.count('\n', 0, first.start()) + 1 if first else 0
            definition = definitions.get(token, [None])[0]
            definition_line = definition['line'] if definition else 0
            reasons = []
            if not first or first_line >= heading['line']:
                reasons.append('heading-first-use')
            if not definition:
                reasons.append('heading-definition-unmatched')
            elif definition_line >= heading['line']:
                reasons.append('heading-definition-late')
            # An unmatched definition is an observation, not proof of an error:
            # established method names and non-initialisms need contextual review.
            review = any(reason in reasons for reason in ('heading-first-use', 'heading-definition-late')) and token not in exempt
            row = {'kind': 'heading-abbreviation', 'line': heading['line'], 'endLine': heading['endLine'],
                   'text': heading['title'], 'token': token, 'flags': reasons,
                   'message': f'标题中的缩写 `{token}` 在正文首次出现或定义晚于该标题。' if review else '',
                   'severity': 'review' if review else 'info',
                   'metrics': {'level': heading['level'], 'firstUsageLine': first_line,
                               'definitionLine': definition_line, 'exempt': token in exempt},
                   'relatedText': definition['full'] if definition else ''}
            if review:
                findings.append(row)
            else:
                # Retain evidence without counting a second "top-level" finding.
                reference.append(row)
    return report_payload(path, findings, {'headings': len(headings),
                          'abbreviations': len(findings) + len(reference),
                          'matchedDefinitions': sum(bool(row['metrics']['definitionLine']) for row in findings + reference)},
                          reference, source_scope(raw))


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source')
    parser.add_argument('--exempt', default='')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args(argv[1:])
    try:
        document = load_project(args.source)
        raw = document.text
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot read {args.source}: {error}', file=sys.stderr)
        return 2
    report = audit(raw, args.source, {value.strip() for value in args.exempt.split(',') if value.strip()})
    document.map_report(report)
    emit_report('Heading abbreviation audit: ' + args.source, report, args.json)
    return 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv))
