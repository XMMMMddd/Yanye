#!/usr/bin/env python3
"""Report one concept written in more than one surface form.

The rule is one canonical expression per concept. This checker compares
hyphenated and spaced forms of the same compound (`single-cell` / `single
cell`), capitalization variants of that compound (`RNA-seq` / `RNA-Seq`), and
the notation variants the rule set names explicitly (`i.e.` / `ie`,
`e.g.` / `eg`, `v.s.` / `vs.`). A method, dataset, estimator or software name
written two ways is a candidate even when both spellings look natural.

A full form and its parenthetically declared abbreviation (`Rao--Blackwell
（RB）化`) are one deliberate naming, not a variant: declared abbreviations are
removed from a group whose other forms carry their full form, and a group left
with fewer than two forms is dropped.

Generic concept groups require forms that actually coexist. Official spelling
and Chinese near-match candidates can be reported even when only the observed
nonstandard form occurs. Math, tables, figure bodies, source syntax,
citation keys, labels, paths and code are excluded; captions and headings are
included because the same rule governs them. Coexisting expressions in built-in
concept families or explicit project/AI variant groups are also candidates.
These groups do not establish semantic equivalence. Arbitrary paraphrases need
a full-document AI review; its groups can be saved beside the main file as
.academic-writing-terms.json and are verified against current visible text.

Usage: check-terminology-consistency.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
from hashlib import sha256
import re
import sys

from audit_project import load_project

from audit_source import (bind_glossary_states, definition_records, prose_source, report_payload, source_scope,
                          review_coverage, validate_review_segments)
from semantic_terms import context, matches, semantic_findings
from official_terms import (validate_entries, official_findings, reference_candidates, reviewed_alias_findings,
                            glossary_lookup_key, key as official_key)

HYPHENATED = re.compile(
    r'(?<![A-Za-z0-9-])([A-Za-z][A-Za-z0-9]*(?:[-–][A-Za-z0-9]+)+)(?![A-Za-z0-9-])')

NOTATION = [
    ('i.e.', ['i.e.', 'i.e', 'i. e.', 'ie']),
    ('e.g.', ['e.g.', 'e.g', 'e. g.', 'eg']),
    ('v.s.', ['v.s.', 'v.s', 'vs.', 'vs']),
]

PROBLEMS = {
    'official-spelling': 'spelling differs from the official expression',
    'official-near-match': 'Chinese spelling is close to an official term; confirm meaning in context before changing it',
    'glossary': 'form forbidden by the explicit project glossary',
    'hyphenation': 'hyphenated and spaced forms coexist',
    'capitalization': 'capitalization differs between forms',
    'notation': 'notation variants coexist',
    'possible-same-concept': 'different expressions may name the same concept; confirm in context',
    'unlisted-term': 'possible technical term missing from the glossary; confirm its meaning and whether it needs a name',
}


def family_pattern(form: str) -> re.Pattern:
    parts = [part for part in re.split(r'[-–]', form) if part]
    body = r'(?:[-–]|[ \t]+)'.join(re.escape(part) for part in parts)
    return re.compile(r'(?<![A-Za-z0-9])(?:' + body + r')(?![A-Za-z0-9])', re.I)


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def form_pattern(form: str) -> re.Pattern:
    # Dots are part of the notation form: `i.e` must not match inside `i.e.`.
    body = re.escape(form).replace(r'\ ', r'[ \t]+')
    return re.compile(r'(?<![A-Za-z0-9.])' + body + r'(?![A-Za-z0-9.])')


def collect(text: str, forms: list[str]) -> dict[str, dict]:
    found = {}
    for form in forms:
        matches = list(form_pattern(form).finditer(text))
        if not matches:
            continue
        found[form] = {'form': form, 'count': len(matches), 'line': line_of(text, matches[0].start())}
    return found


def problem_types(forms: list[str]) -> list[str]:
    problems = []
    lowered = {form.lower() for form in forms}
    if len(forms) > len(lowered):
        problems.append('capitalization')
    if len({re.sub(r'[-–\s]', '', form).lower() for form in forms}) == 1:
        if any('-' in form or '–' in form for form in forms) and any(
                '-' not in form and '–' not in form for form in forms):
            problems.append('hyphenation')
    return problems


def form_key(form: str) -> str:
    """Comparable spelling of a surface form; a trailing CJK suffix is dropped."""
    key = re.sub(r'[\s\u2010-\u2015–—-]+', '-', form).casefold()
    stripped = re.sub(r'[\u3400-\u9fff-]+$', '', key)
    return stripped if re.search(r'[a-z0-9]', stripped) else key


def declared_abbreviation_pairs(text: str) -> set[tuple[str, str]]:
    """Normalized (full form, abbreviation) pairs declared in parentheses."""
    pairs = set()
    for abbreviation, records in definition_records(text, include_chinese=True).items():
        abbr = form_key(abbreviation)
        for record in records:
            full = form_key(record['full'])
            if abbr and full and abbr != full:
                pairs.add((full, abbr))
    return pairs


def full_form_present(full: str, keys: list[str]) -> bool:
    """Whether a group form carries this declared full form.

    The Chinese definition record greedily includes preceding characters
    (`该选择偏倚（SB）` records `该选择偏倚`), so a CJK full form also matches
    when a group form is its tail; English fulls compare exactly.
    """
    return any(full == key or (re.search(r'[\u3400-\u9fff]', full)
                               and len(key) >= 2 and full.endswith(key)) for key in keys)


def remove_declared_abbreviations(findings: list[dict], text: str) -> list[dict]:
    """Drop group members that are declared abbreviations of another member.

    `Rao--Blackwell 化` and its declared abbreviation `RB 化` name one concept
    by design, so their coexistence is not a consistency candidate. Only the
    abbreviation member is removed; the remaining forms keep reporting real
    spelling variants between themselves.
    """
    pairs = declared_abbreviation_pairs(text)
    if not pairs:
        return findings
    kept = []
    for row in findings:
        forms = row.get('metrics', {}).get('forms') or []
        if len(forms) < 2:
            kept.append(row)
            continue
        keys = [form_key(form['form']) for form in forms]
        reduced = [form for form, key in zip(forms, keys)
                   if not any(abbr == key and full_form_present(full, keys)
                              for full, abbr in pairs)]
        if len(reduced) == len(forms):
            kept.append(row)
            continue
        if len(reduced) < 2:
            continue
        problems = problem_types([form['form'] for form in reduced])
        if row['kind'] == 'terminology-variant' and not problems:
            continue
        metrics = {**row['metrics'], 'forms': reduced,
                   'total': sum(form['count'] for form in reduced),
                   'text': '; '.join(f"{form['form']} ({form['count']})" for form in reduced)}
        if 'problemTypes' in row['metrics']:
            metrics['problemTypes'] = problems if row['kind'] == 'terminology-variant' else row['metrics']['problemTypes']
        kept.append({**row, 'flags': problems if row['kind'] == 'terminology-variant' else row['flags'],
                     'metrics': metrics})
    return kept


def validate_glossary(value, *, review=False):
    segmented = review or isinstance(value, dict) and 'reviewId' in value
    if (not isinstance(value, dict) or set(value) - ({'terms', 'reviewId', 'segments'} if segmented else {'terms', 'reviewId'})
            or not isinstance(value.get('terms'), list)):
        raise ValueError('Glossary must be an object with a terms array')
    if 'reviewId' in value and (not isinstance(value['reviewId'], str) or not value['reviewId'].strip()):
        raise ValueError('Glossary reviewId must be a nonempty string')
    if 'segments' in value:
        # Segment coverage is reading proof for AI review rounds, never content.
        validate_review_segments(value)
    if len(value['terms']) > 5000:
        raise ValueError('Glossary supports at most 5000 terms')
    review = segmented
    validate_entries([entry for entry in value['terms'] if isinstance(entry, dict) and ('zh' in entry or 'en' in entry)])
    # Official expressions and review/rule forms have different roles. A review
    # is expected to reference an official name; that is not a second concept.
    used = set()
    for entry in value['terms']:
        if isinstance(entry, dict) and ('zh' in entry or 'en' in entry):
            continue
        if isinstance(entry, dict) and entry.get('kind') == 'unlisted':
            if (not review or 'reviewId' not in value
                    or set(entry) - {'kind', 'canonical', 'variants', 'reason', 'suggestion', 'segment'}
                    or entry.get('variants', []) != []):
                raise ValueError('Unlisted terms belong in a standalone AI terminology review')
            for field, limit in [('canonical', 200), ('reason', 600), ('suggestion', 600), ('segment', 200)]:
                if field not in entry and field in {'suggestion', 'segment'}:
                    continue
                text = entry.get(field)
                if not isinstance(text, str) or not text.strip() or len(text) > limit or re.search(r'[\r\n\0]', text):
                    raise ValueError(f'Invalid unlisted term {field}')
            if 'segments' in value and entry.get('segment') not in {row['id'] for row in value['segments']}:
                raise ValueError('An unlisted term must belong to a reviewed segment')
            continue
        if not isinstance(entry, dict) or set(entry) - {'canonical', 'allowed', 'forbidden', 'variants', 'reason', 'officialZh', 'officialEn', 'segment'}:
            raise ValueError('Each glossary entry supports canonical, allowed, forbidden, variants and reason only')
        canonical = entry.get('canonical')
        if 'segment' in entry and (not isinstance(entry['segment'], str) or not entry['segment'].strip()):
            raise ValueError('Term review segment must be a nonempty string')
        if not isinstance(canonical, str) or not canonical.strip():
            raise ValueError('Glossary canonical must be a nonempty string')
        if 'reason' in entry and (not isinstance(entry['reason'], str) or not entry['reason'].strip()):
            raise ValueError('Glossary reason must be a nonempty string')
        for field in ('officialZh', 'officialEn'):
            if field in entry and not isinstance(entry[field], str):
                raise ValueError('Official review references must be strings')
        for key in ('allowed', 'forbidden', 'variants'):
            forms = entry.get(key, [])
            if not isinstance(forms, list) or any(not isinstance(form, str) or not form.strip() or '\n' in form for form in forms):
                raise ValueError(f'Glossary {key} must contain nonempty single-line strings')
        forms = [canonical, *entry.get('allowed', []), *entry.get('forbidden', []), *entry.get('variants', [])]
        if (not review and any(form in used for form in forms)) or len(set(forms)) != len(forms):
            raise ValueError('Glossary forms must be unique and cannot have conflicting rules')
        used.update(forms)
    return value['terms']


def load_vocabulary(path, *, review=False):
    data = Path(path).read_bytes()
    if len(data) > 2_000_000:
        raise ValueError('Glossary exceeds 2 MB')
    value = json.loads(data.decode('utf-8-sig'))
    validate_glossary(value, review=review)
    return value, {'path': str(Path(path).absolute()), 'hash': sha256(data).hexdigest()}


def load_glossary(path):
    return load_vocabulary(path)[0]['terms'] if path else []


def merge_vocabulary(bank, rules, reviews, value, *, review=False):
    """Merge authoritative pairs separately from rules and review hypotheses."""
    target = reviews if review or 'reviewId' in value else rules
    for entry in value['terms']:
        if 'zh' not in entry and 'en' not in entry:
            if entry not in target:
                target.append(entry)
            continue
        for existing in bank:
            if any(entry.get(field) and existing.get(field) and entry[field] == existing[field]
                   for field in ('zh', 'en')):
                if any(entry.get(field) and existing.get(field) and entry[field] != existing[field]
                       for field in ('zh', 'en')):
                    raise ValueError('Conflicting official Chinese/English pairs')
                existing.update({field: form for field, form in entry.items() if form})
                break
        else:
            bank.append(dict(entry))


def glossary_pattern(form):
    body = r'\s+'.join(re.escape(part) for part in form.split())
    return re.compile((r'(?<![A-Za-z0-9])' if re.match(r'[A-Za-z0-9]', form) else '')
                      + body + (r'(?![A-Za-z0-9])' if re.search(r'[A-Za-z0-9]$', form) else ''))


def unlisted_findings(raw, text, bank, entries, document, review_segments, decided_terms):
    known = {glossary_lookup_key(term) for pair in bank for term in (pair.get('zh'), pair.get('en')) if term}
    decided = {official_key(term) for term in decided_terms}
    segments = {row['id']: row for row in review_segments}
    findings = []
    seen = set()
    for entry in entries:
        term = entry['canonical']
        segment_id = entry.get('segment', '')
        identity = (official_key(term), segment_id)
        if identity in seen or identity[0] in decided or glossary_lookup_key(term) in known:
            continue
        segment = segments.get(segment_id)
        if segment_id and (not document or not segment):
            continue
        occurrences = []
        for match in matches(text, raw, term):
            line = line_of(text, match.start())
            end_line = line_of(text, match.end() - 1)
            if segment:
                file, first = document.location(line, term)
                end_file, last = document.location(end_line)
                if (file != segment['file'] or end_file != file
                        or not segment['line'] <= first <= last <= segment['endLine']):
                    continue
            occurrences.append({'line': line, 'endLine': end_line,
                                'text': context(text, match.start(), match.end())})
        if not occurrences:
            continue
        seen.add(identity)
        first = occurrences[0]
        forms = [{'form': term, 'line': first['line'], 'count': len(occurrences), 'occurrences': occurrences}]
        findings.append({'kind': 'terminology-unlisted', 'token': term, 'severity': 'review', **first,
                         'flags': ['unlisted-term'], 'suggestion': entry.get('suggestion', ''),
                         'metrics': {'canonical': term, 'forms': forms, 'total': len(occurrences),
                                     'reason': entry['reason'], 'origin': 'ai-review', 'segment': segment_id}})
    return findings


def audit(raw: str, path: str, min_form_length: int = 4, glossary=None, *,
          document=None, review_segments=(), decided_terms=()) -> dict:
    text = prose_source(raw, path, include_captions=True, remove_headings=False)
    if str(path).lower().endswith(('.md', '.markdown')):
        # Pandoc citation keys are identifiers, not visible term expressions.
        text = re.sub(r'\[[^\]\n]*@\w[^\]\n]*\]|(?<!\w)@\w[\w:./-]*',
                      lambda match: ' ' * len(match[0]), text)
    bank = [entry for entry in glossary or [] if 'zh' in entry or 'en' in entry]
    unlisted = [entry for entry in glossary or [] if entry.get('kind') == 'unlisted']
    glossary = [entry for entry in glossary or [] if 'canonical' in entry and entry.get('kind') != 'unlisted']
    families: dict[str, list[str]] = {}
    for match in HYPHENATED.finditer(text):
        form = match.group(1)
        key = re.sub(r'[-–]', '-', form).lower()
        families.setdefault(key, form)

    findings = []
    seen: set[tuple[str, ...]] = set()
    for seed in families.values():
        pattern = family_pattern(seed)
        counts: dict[str, dict] = {}
        for match in pattern.finditer(text):
            form = match.group(0)
            if len(form) < min_form_length:
                continue
            if form not in counts:
                counts[form] = {'form': form, 'count': 0,
                                'line': line_of(text, match.start())}
            counts[form]['count'] += 1
        if len(counts) < 2:
            continue
        forms = [counts[form] for form in sorted(counts, key=lambda value: (-counts[value]['count'], value))]
        identity = tuple(sorted(entry['form'].lower() for entry in forms))
        if identity in seen:
            continue
        seen.add(identity)
        canonical = forms[0]['form']
        problems = problem_types([entry['form'] for entry in forms])
        if not problems:
            continue
        line = min(entry['line'] for entry in forms)
        findings.append({
            'kind': 'terminology-variant',
            'line': line,
            'endLine': line,
            'token': canonical,
            'text': '; '.join(f"{entry['form']} ({entry['count']})" for entry in forms),
            'flags': problems,
            'severity': 'review',
            'metrics': {
                'canonical': canonical,
                'forms': forms,
                'total': sum(entry['count'] for entry in forms),
                'problemTypes': problems,
            },
        })

    for concept, variants in NOTATION:
        found = collect(text, variants)
        if len(found) < 2:
            continue
        forms = sorted(found.values(), key=lambda entry: (-entry['count'], entry['form']))
        identity = tuple(sorted(entry['form'].lower() for entry in forms))
        if identity in seen:
            continue
        seen.add(identity)
        line = min(entry['line'] for entry in forms)
        findings.append({
            'kind': 'terminology-variant',
            'line': line,
            'endLine': line,
            'token': concept,
            'text': '; '.join(f"{entry['form']} ({entry['count']})" for entry in forms),
            'flags': ['notation'],
            'severity': 'review',
            'metrics': {
                'canonical': forms[0]['form'],
                'forms': forms,
                'total': sum(entry['count'] for entry in forms),
                'problemTypes': ['notation'],
            },
        })

    # Explicit project vocabulary overrides inferred spelling families.
    for entry in glossary or []:
        valid = {entry['canonical'], *entry.get('allowed', [])}
        governed = valid | set(entry.get('forbidden', [])) | set(entry.get('variants', []))
        findings = [row for row in findings
                    if not {form['form'] for form in row['metrics']['forms']} <= governed]
        for forbidden in entry.get('forbidden', []):
            for match in glossary_pattern(forbidden).finditer(text):
                line = line_of(text, match.start())
                findings.append({'kind': 'terminology-forbidden', 'line': line, 'endLine': line,
                                 'severity': 'review', 'token': match[0],
                                 'text': f"{match[0]} → {entry['canonical']}",
                                 'flags': ['glossary'], 'metrics': {
                                     'canonical': entry['canonical'], 'total': 1,
                                     'forms': [{'form': match[0], 'count': 1, 'line': line}],
                                     'problemTypes': ['glossary']}})

    semantic = semantic_findings(raw, text, glossary or [])
    semantic.extend(reviewed_alias_findings(raw, text, bank, glossary or []))
    reviewed = reference_candidates(semantic, bank, glossary or [])
    findings.extend(reviewed)
    official = official_findings(raw, text, bank)
    # Prefer the contextual AI evidence over an identical local family seed.
    official = [row for row in official if not any(
        item['metrics'].get('origin') == 'project'
        and item['metrics'].get('canonical') == row['metrics'].get('canonical')
        and {form['form'] for form in item['metrics']['forms']} == {form['form'] for form in row['metrics']['forms']}
        for item in reviewed)]
    for row in official:
        governed = {form['form'] for form in row['metrics']['forms']}
        findings = [item for item in findings if item['kind'] != 'terminology-variant' or not {form['form'] for form in item['metrics']['forms']} <= governed]
    findings.extend(official)
    findings.extend(unlisted_findings(raw, text, bank, unlisted, document, review_segments, decided_terms))
    findings = remove_declared_abbreviations(findings, text)
    findings.sort(key=lambda row: (-row['metrics']['total'], row['line'], row['token']))
    report = report_payload(path, findings, {
        'groups': len(findings),
        'forms': sum(len(row['metrics']['forms']) for row in findings),
        'hyphenatedTerms': len(families), 'glossaryTerms': len(glossary or []) + len(bank),
        'semanticGroups': sum(row['kind'] == 'terminology-semantic' for row in findings),
        'semanticCoverage': 'official-spelling-and-chinese-near-matches; builtin-and-project-concept-groups; arbitrary paraphrases require AI review',
    }, [], source_scope(raw))
    report['kind'] = 'terminology-consistency'
    return report


def render(report: dict, path: str) -> str:
    lines = [f'Terminology consistency audit: {path}',
             f"Hyphenated/spaced terms examined: {report['summary']['hyphenatedTerms']}.",
             'Scope: visible prose, captions and headings; math, code, citation keys and labels excluded.',
             'Concept groups list possible same-meaning expressions, not proven synonyms or automatic replacements.',
             'Coverage: official spelling, Chinese near matches (4–24 Han characters), built-in/project groups. Arbitrary paraphrases require full-document AI review.',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
        lines.append('')
    for row in report['findings']:
        labels = '; '.join(PROBLEMS[flag] for flag in row['flags'])
        forms = ', '.join(f"{entry['form']}={entry['count']}" for entry in row['metrics']['forms'])
        lines.append(f"[CHECK] L{row['line']} {forms}")
        if row['metrics'].get('officialZh') or row['metrics'].get('officialEn'):
            lines.append(f"  Official Chinese: {row['metrics'].get('officialZh', '')}; official English: {row['metrics'].get('officialEn', '')}")
        lines.append(f'  <- {labels}; confirm concept and scope before choosing a canonical form')
        if row['kind'] in {'terminology-semantic', 'terminology-unlisted'}:
            lines.append('  Reason: ' + row['metrics']['reason'])
            if row.get('suggestion'):
                lines.append('  Suggestion: ' + row['suggestion'])
            for form in row['metrics']['forms']:
                for occurrence in form.get('occurrences', []):
                    lines.append(f"  {occurrence.get('file', '')}:L{occurrence['line']} {form['form']}: {occurrence['text']}")
    if not report['candidateCount']:
        lines.append('[PASS] No terminology-form variants within the checked scope.')
    if report['summary'].get('uncoveredSegments'):
        lines.append("[INFO] Full-document semantic review has not covered segments: "
                     + ', '.join(report['summary']['uncoveredSegments']) + '.')
    lines.append('Findings are textual-form candidates; inspect whether the forms name the same concept.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--min-form-length', type=int, default=4,
                        help='ignore surface forms shorter than this many characters')
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--glossary', help='Explicit project vocabulary JSON')
    parser.add_argument('--linked-glossary', action='append', default=[], help='Linked project vocabulary JSON (repeatable)')
    parser.add_argument('--term-decisions', help='Project term decisions used to suppress confirmed ordinary wording')
    parser.add_argument('--skip-project-glossary', action='store_true', help='Skip an untouched template snapshot superseded by a linked maintained bank')
    args = parser.parse_args()
    if args.min_form_length < 1:
        parser.error('--min-form-length must be positive')
    try:
        document = load_project(args.file)
        raw = document.text
        bank, rules, reviews, states = [], [], [], []
        review_segments = document.review_segments()
        coverage, uncovered = [], [row['id'] for row in review_segments]
        sidecar = Path(args.file).absolute().parent / '.academic-writing-terms.json'
        semantic_review_id = ''
        review_value = None
        if sidecar.exists() and not args.skip_project_glossary:
            vocabulary, state = load_vocabulary(sidecar)
            merge_vocabulary(bank, rules, reviews, vocabulary)
            states.append(state)
            semantic_review_id = vocabulary.get('reviewId', '')
        review_file = Path(args.file).absolute().parent / '.academic-writing-review.json'
        if review_file.exists():
            vocabulary, state = load_vocabulary(review_file, review=True)
            review_value = vocabulary
            states.append(state)
            semantic_review_id = vocabulary.get('reviewId', '')
        seen_paths = {state['path'] for state in states}
        for glossary_path in [args.glossary, *args.linked_glossary]:
            if not glossary_path or str(Path(glossary_path).absolute()) in seen_paths:
                continue
            vocabulary, state = load_vocabulary(glossary_path)
            merge_vocabulary(bank, rules, reviews, vocabulary)
            states.append(state)
            seen_paths.add(str(Path(glossary_path).absolute()))
        # Official-bank changes affect every terminology judgment. Result-file
        # writes themselves must not invalidate reusable manuscript coverage.
        bank_states = [state for state in states if state['path'] != str(review_file)]
        review_segments = bind_glossary_states(review_segments, bank_states)
        if review_value is not None:
            coverage, uncovered = review_coverage(review_value.get('segments', []), review_segments)
            covered = {row['id'] for row in coverage}
            active = {**review_value, 'terms': [row for row in review_value['terms']
                      if 'segments' not in review_value or row.get('segment') in covered]}
            merge_vocabulary(bank, rules, reviews, active, review=True)
        # Real conflicts across linked banks/rules still fail. Review hypotheses
        # have already been validated and may reuse those official/rule names.
        validate_glossary({'terms': [*bank, *rules]})
        glossary = [*bank, *rules, *(entry for entry in reviews if entry not in rules)]
        decided_terms = []
        if args.term_decisions:
            try:
                decisions = json.loads(Path(args.term_decisions).read_text(encoding='utf-8'))
                decided_terms = [item['term'] for item in decisions['items']
                                 if item.get('status') in {'not-a-term', 'rejected'}]
            except FileNotFoundError:
                pass
        report = audit(raw, args.file, args.min_form_length, glossary, document=document,
                       review_segments=review_segments, decided_terms=decided_terms)
        report['summary']['semanticReviewId'] = semantic_review_id
        report['summary']['semanticCoverage'] = coverage
        report['summary']['uncoveredSegments'] = uncovered
        report['summary']['reviewSegments'] = review_segments
        report['summary']['semanticSidecar'] = str(review_file) if review_file.exists() else (str(sidecar) if sidecar.exists() and not args.skip_project_glossary else '')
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
