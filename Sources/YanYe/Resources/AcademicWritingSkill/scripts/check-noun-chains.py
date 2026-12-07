#!/usr/bin/env python3
"""Flag English noun collocations and chains for contextual review.

Uses a small academic noun lexicon and conservative noun suffixes, not a POS
tagger. Unknown vocabulary and Chinese word segmentation are outside its scope.
Two noun units are enough: `number of simulation replicates` contains the
two-unit candidate `simulation replicates`, despite the preceding `of`.
Established terms count as one unit. Candidates are not grammatical errors;
check the collocation and intended meaning before deciding whether to retain it.
No text is rewritten.
"""
from __future__ import annotations

import argparse
import re
import sys

from audit_project import load_project
from ai_detection import apply_ai_detection
from audit_source import emit_report, prose_source, report_payload, source_scope


NOUNS = set('''accuracy algorithm analysis application approach association assumption
author baseline bias biobank biology bootstrap boundary cancer case cell chain
characteristic chromosome cohort component computation condition confidence
constraint control correlation count covariance criterion data database dataset
definition design development diagnosis difference dimension discovery disease
distribution domain donor dose effect efficiency end endpoint environment error
estimate estimation estimator evaluation evidence example experiment exposure
expression factor family feature figure file filter flow form framework frequency
function gene genome genotype group growth guideline hazard health hypothesis
identification impact implementation improvement index individual inference
information input instrument interaction interval intervention introduction item
journal label likelihood limit line linkage location loss machine material matrix
maximum mean measure measurement mechanism mediation member method methodology
model mortality mutation name network noise null number objective observation
outcome output package page panel parameter participant patient pattern phenotype
pleiotropy point population power precision prediction predictor prevalence
probability problem procedure process profile project proportion protein protocol
publication quality quantile questionnaire randomization range rate ratio record
recruitment reference regression relationship replicate replication report research
residual response result review reviewer risk sample sampling scale scenario score
screening section selection sensitivity sequence set signal simulation size software
source species specificity standard statistic statistics strategy structure study
subject summary supplement survival system table target technique test testing
text theory threshold time tissue trait training treatment trial type uncertainty
unit validation value variable variance variant vector version weight window'''.split())

# Multiword terms are units, including when followed by further noun modifiers.
TERMS = (
    'genome-wide association study', 'genome-wide association studies',
    'genome wide association study', 'genome wide association studies',
    'Mendelian randomization', 'maximum likelihood', 'standard error',
    'maximum likelihood estimator', 'maximum likelihood estimators',
    'standard errors', 'standard deviation', 'standard deviations',
    'confidence interval', 'confidence intervals', 'gene expression',
    'type I error', 'type II error', 'odds ratio', 'hazard ratio',
    'risk ratio', 'sample size', 'sample sizes', 'summary statistics',
    'machine learning', 'UK Biobank',
)
WORD = re.compile(r"(?<![A-Za-z0-9_])[A-Za-z]+(?:[-‐‑][A-Za-z]+)*(?![A-Za-z0-9_])")
SUFFIX = re.compile(r'(?:tion|sion|ment|ness|ity|ance|ence|ism|ship)$')
NON_NOUNS = set('''we they you he she it our their your its this that these those
is are was were be been being have has had do does did can could may might must
will would should shall use uses used using show shows showed shown assume
significant important different current recent efficient sufficient consistent
dependent independent present represent prevent frequent apparent excellent
patiently clearly strongly only also however therefore and or of for in on with
without from to by at as than which who whose when where while if not no'''.split())


def noun(word: str) -> bool:
    word = word.casefold()
    if word in NON_NOUNS:
        return False
    if word in NOUNS or (len(word) > 5 and SUFFIX.search(word)):
        return True
    # Regular plural inflections, plus a few frequent academic irregulars.
    singular = {'analyses': 'analysis', 'hypotheses': 'hypothesis',
                'matrices': 'matrix', 'indices': 'index', 'criteria': 'criterion'}
    forms = [singular.get(word, ''), word[:-1] if word.endswith('s') else '',
             word[:-3] + 'y' if word.endswith('ies') else '',
             word[:-2] if word.endswith('es') else '']
    return any(form not in NON_NOUNS and
               (form in NOUNS or (len(form) > 5 and SUFFIX.search(form))) for form in forms)


def adjacent(raw: str) -> bool:
    # Formatting can split a phrase; citations, math, comments, punctuation,
    # paragraph boundaries and other masked metadata must break it.
    if re.search(r'\n[ \t\r]*\n', raw):
        return False
    raw = re.sub(r'\\(?:textbf|textit|textrm|textsf|emph|underline)\*?\s*\{', '', raw)
    return not raw.translate(str.maketrans('', '', '{}')).strip()


def audit(raw: str, path: str, min_nouns: int = 2, exempt: str = '') -> dict:
    text = prose_source(raw, path, include_captions=True, display_boundary=True,
                        remove_headings=False)
    terms = [*TERMS, *(value.strip() for value in re.split(r'[,;\n]', exempt) if value.strip())]
    # Match terms longest-first, then ordinary words. Preserve source offsets.
    term_patterns = ['\\s+'.join(re.escape(part) for part in term.split())
                     for term in sorted(set(terms), key=len, reverse=True)]
    pattern = re.compile(r'(?<![A-Za-z0-9_])(?:' + '|'.join(term_patterns)
                         + r')(?![A-Za-z0-9_])|' + WORD.pattern, re.I)
    term_keys = {re.sub(r'\s+', ' ', term).casefold() for term in terms}
    findings, run = [], []
    examined = 0

    def flush():
        if len(run) < min_nouns:
            return
        start, end = run[0].start(), run[-1].end()
        token = re.sub(r'\s+', ' ', text[start:end]).strip()
        left = max(text.rfind('\n\n', 0, start), text.rfind('.', 0, start),
                   text.rfind('。', 0, start)) + 1
        right = re.search(r'[.!?。！？]|\n\s*\n', text[end:])
        stop = end + right.end() if right else len(text)
        # Keep the full token and nearby context even in very long paragraphs.
        context = re.sub(r'\s+', ' ', text[max(left, start - 120):min(stop, end + 180)]).strip()
        pair = len(run) == 2
        findings.append({'kind': 'noun-collocation' if pair else 'noun-chain',
                         'line': text.count('\n', 0, start) + 1,
                         'endLine': text.count('\n', 0, end - 1) + 1,
                         'token': token, 'text': context, 'severity': 'review',
                         'flags': ['lexical-noun-collocation' if pair else 'lexical-noun-chain'],
                         'metrics': {'count': len(run), 'minNouns': min_nouns},
                         'message': ('Review the two-noun collocation and its intended meaning in context; '
                                     'retain appropriate established usage. A preceding of/for does not exempt this pair.'
                                     if pair else 'Confirm the noun relations in context; consider of/for or a clause while preserving established terms.')})

    for match in pattern.finditer(text):
        examined += 1
        value = re.sub(r'\s+', ' ', match[0]).casefold()
        is_term = value in term_keys
        # Do not let a multiword exemption span paragraph boundaries.
        valid = (is_term and not re.search(r'\n[ \t\r]*\n', match[0])) or noun(match[0])
        if run and (not valid or not adjacent(raw[run[-1].end():match.start()])):
            flush()
            run = []
        if valid:
            run.append(match)
    flush()
    report = report_payload(path, findings, {'examined': examined, 'minNouns': min_nouns,
        'method': 'lexical-heuristic', 'language': 'English'}, scope_limited=source_scope(raw))
    report['kind'] = 'noun-chains'
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--min-nouns', type=int, default=2)
    parser.add_argument('--exempt', default='', help='comma/semicolon-separated terms counted as single units')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    if args.min_nouns < 2:
        parser.error('--min-nouns must be at least 2')
    try:
        document = load_project(args.file)
        report = audit(document.text, args.file, args.min_nouns, args.exempt)
        apply_ai_detection(document, report, 'noun-chains')
        document.map_report(report)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    emit_report(f'Noun chain audit: {args.file}\nEnglish lexical candidates only; established terms count as one unit. '
                'Unknown vocabulary and Chinese noun chains require manual review.', report, args.json)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
