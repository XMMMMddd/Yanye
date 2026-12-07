#!/usr/bin/env python3
"""Review connective recurrence in actual source paragraphs.

Reports recurrence within a paragraph and across immediately adjacent eligible
paragraphs in the same section. Source line wraps do not create paragraphs;
short paragraphs and headings remain boundaries. Explicit proof/derivation
environments are informational. A formula or math density alone is not proof.
English ordinals require discourse punctuation, and hyphenated words such as
first-order are not matched as connectives. Recurrence is a contextual review
candidate, never an instruction to rotate synonyms.

Usage: check-connective-repetition.py SOURCE [--json] [--min-chars 40]
       [--extra marker1,marker2] [--top N]
Exit 0 means the audit completed; unusable input exits 2.
"""

import argparse
import re
import sys
from pathlib import Path
from audit_project import load_project
from ai_detection import apply_ai_detection

from audit_source import prose_source, source_scope, report_payload, emit_report, HARD_BREAK, limit_report
from collections import Counter

# Connectives that name a discourse relation. Matched longest-first, so a longer
# variant is consumed before any shorter entry it contains (综上所述 before 综上,
# 与此同时 before 同时).
#
# One-character coordinating conjunctions are deliberately absent: 但, 而, 也 and
# 且 behave like English `and` and `but`, whose repetition is ordinary syntax
# rather than a discourse-form tic, and flagging them buries the real findings.
# Add one with --extra when a project wants it checked.
CONNECTIVES = [
    # cause, consequence, inference
    "正因如此", "正因为如此", "正由于此", "因此", "所以", "由于", "因而", "故而",
    "故此", "从而", "进而", "由此可见", "有鉴于此", "鉴于此", "基于此", "可以说",
    # contrast, concession
    "然而", "但是", "不过", "反之", "相反", "相比之下",
    # addition, enumeration
    "此外", "另外", "同时", "与此同时", "首先", "其次", "再次", "最后", "最终",
    # exemplification, restatement, summary
    "例如", "比如", "具体而言", "具体来说", "换言之", "也就是说", "综上", "综上所述",
    "总的来说", "总体而言",
    # English
    "In addition", "In contrast", "On the other hand", "Similarly", "Moreover",
    "Furthermore", "Additionally", "Consequently", "Therefore", "Thus", "Hence",
    "However", "Nevertheless", "Overall", "Notably", "Importantly", "Finally",
    "First", "Second", "Third", "Meanwhile", "Yet",
]

# Variants of one connector collapse to one key, so a page that alternates the
# two forms of the same word is still reported.
ALIASES = {
    "正因为如此": "正因如此",
    "正由于此": "正因如此",
    "综上所述": "综上",
    "与此同时": "同时",
    "In addition": "Additionally",
}

# Latin entries are matched case-insensitively, so their casing is normalised
# back to the listed form before counting.
LATIN_KEYS = {entry.lower(): entry for entry in CONNECTIVES if entry.isascii()}

# Ordinals and adverbial modifiers are markers only in the corresponding position.
PUNCTUATED = {'first', 'second', 'third', 'overall', 'finally', 'meanwhile',
              'notably', 'importantly', 'similarly', 'in addition', 'in contrast'}


def connective_pattern(extra=()):
    parts = []
    for entry in sorted(set(CONNECTIVES) | set(extra), key=len, reverse=True):
        if entry.isascii():
            part = r'(?<![A-Za-z-])' + re.escape(entry) + r'(?![A-Za-z-])'
            if entry.lower() in PUNCTUATED:
                part += r'(?=\s*[,;:，：])'
            parts.append(part)
        else:
            parts.append(re.escape(entry))
    return re.compile('|'.join(parts), re.I)


def canonical(match):
    value = match.group(0)
    key = LATIN_KEYS.get(value.lower(), value)
    return ALIASES.get(key, key)


def find_connectives(text, pattern):
    counts = Counter()
    for match in pattern.finditer(text):
        if match[0].lower() == 'yet' and text[:match.start()].strip() and not re.search(r'[.!?。！？]\s*$', text[:match.start()]):
            continue
        counts[canonical(match)] += 1
    return counts


def opens_with(text, token, pattern):
    match = pattern.match(text.lstrip())
    return bool(match and canonical(match) == token)


def paragraph_units(raw, path):
    clean = prose_source(raw, path)
    units, current, section = [], [], 0
    original = raw.split('\n')
    def flush():
        if current:
            units.append({'line': current[0][0], 'endLine': current[-1][0],
                          'text': re.sub(r'\s+', ' ', ' '.join(value for _, value in current)).strip(),
                          'section': section})
            current.clear()
    for number, line in enumerate(clean.split('\n'), 1):
        if HARD_BREAK in line:
            flush()
            section += 1
            continue
        if re.search(r'\\(?:begin|end)\{(?:proof|derivation)\}', original[number - 1]):
            flush()
        if not original[number - 1].strip():
            flush()
        elif line.strip():
            current.append((number, line))
    flush()
    return units


def audit(raw, path, min_chars=40, extra=()):
    pattern = connective_pattern(extra)
    units = paragraph_units(raw, path)
    proofs = [(raw.count('\n', 0, match.start()) + 1, raw.count('\n', 0, match.end()) + 1)
              for match in re.finditer(r'\\begin\{(proof|derivation)\}.*?\\end\{\1\}', raw, re.S)]
    analysis, reference, frequency = [], [], Counter()
    for unit in units:
        counts = find_connectives(unit['text'], pattern)
        in_proof = any(start <= unit['line'] <= end for start, end in proofs)
        eligible = len(unit['text']) >= min_chars
        analysis.append((unit, counts, in_proof, eligible))
        if eligible:
            frequency.update(counts)
        if in_proof and any(value >= 2 for value in counts.values()):
            reference.append({'kind': 'proof-context', 'line': unit['line'], 'endLine': unit['endLine'],
                              'severity': 'info', 'text': unit['text'], 'metrics': dict(counts)})
    findings = []
    for index, (unit, counts, proof, eligible) in enumerate(analysis):
        if proof or not eligible:
            continue
        for token, count in sorted(counts.items()):
            if count >= 2:
                findings.append({'kind': 'connector-within', 'line': unit['line'], 'endLine': unit['endLine'],
                                 'severity': 'review', 'token': token, 'text': unit['text'],
                                 'metrics': {'count': count}})
        if index + 1 >= len(analysis):
            continue
        nxt, next_counts, next_proof, next_eligible = analysis[index + 1]
        # Short paragraphs and headings remain barriers; there is no inferred
        # paragraph split based on punctuation at a source line wrap.
        if next_proof or not next_eligible or nxt['section'] != unit['section']:
            continue
        for token in sorted(set(counts) & set(next_counts)):
            kind = 'connector-openers' if opens_with(unit['text'], token, pattern) and opens_with(nxt['text'], token, pattern) else 'connector-adjacent'
            findings.append({'kind': kind, 'line': unit['line'], 'endLine': unit['endLine'],
                             'relatedLine': nxt['line'], 'relatedEndLine': nxt['endLine'],
                             'severity': 'review', 'token': token, 'text': unit['text'], 'relatedText': nxt['text'],
                             'metrics': {'count': counts[token], 'relatedCount': next_counts[token]}})
    return report_payload(path, findings, {'paragraphs': len(units),
                          'examined': sum(eligible and not proof for _, _, proof, eligible in analysis),
                          'proofParagraphs': sum(proof for _, _, proof, _ in analysis),
                          'minChars': min_chars,
                          'frequency': [{'token': key, 'count': value} for key, value in frequency.most_common()]},
                          reference, source_scope(raw))


def main(argv):
    parser = argparse.ArgumentParser(description='Inspect connective recurrence in actual source paragraphs.')
    parser.add_argument('source')
    parser.add_argument('--min-chars', type=int, default=40)
    parser.add_argument('--threshold', type=float, default=0.50, help='legacy option; math density alone no longer exempts prose')
    parser.add_argument('--extra', default='')
    parser.add_argument('--list-derivations', action='store_true')
    parser.add_argument('--top', type=int, default=0, help='limit returned candidates; the total remains explicit (default all)')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args(argv[1:])
    if args.min_chars < 1:
        parser.error('--min-chars must be positive')
    try:
        document = load_project(args.source)
        raw = document.text
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot read {args.source}: {error}', file=sys.stderr)
        return 2
    report = audit(raw, args.source, args.min_chars, [value.strip() for value in args.extra.split(',') if value.strip()])
    try:
        apply_ai_detection(document, report, 'connective-repetition')
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot read AI detection results: {error}', file=sys.stderr)
        return 2
    document.map_report(report)
    emit_report('Connective repetition audit: ' + args.source, limit_report(report, args.top), args.json)
    return 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv))
