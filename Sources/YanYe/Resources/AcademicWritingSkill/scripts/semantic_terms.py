"""Evidence-backed concept groups, not a general semantic equivalence model.

Built-in families seed review candidates. Project/AI groups extend coverage to
arbitrary paraphrases; multi-expression groups must coexist in visible prose.
Single observed aliases against a verified official bank are resolved separately.
"""
from __future__ import annotations

import re


FAMILIES = [
    ('simulation repetition', [
        ['simulation replicate', 'simulation replicates'],
        ['simulation replication', 'simulation replications'],
        ['simulation repetition', 'simulation repetitions'],
        ['simulation run', 'simulation runs'],
        ['模拟重复', '模拟重复次数'], ['模拟次数'], ['模拟运行次数'],
    ]),
    ('real-data analysis', [
        ['real-data analysis', 'real-data analyses', 'real data analysis', 'real data analyses'],
        ['analysis of real data', 'analyses of real data'],
    ]),
    ('missing-data handling', [
        ['missing-data handling', 'missing data handling'],
        ['handling of missing data'], ['treatment of missing data'],
        ['缺失值处理'], ['缺失数据处理'],
    ]),
    ('sample size', [['样本量'], ['样本大小'], ['样本数量']]),
    ('effect size', [['效应量'], ['效应大小']]),
    ('statistical power', [['检验效能'], ['统计功效'], ['检验功效'], ['功效']]),
]


def normalized(value):
    return re.sub(r'\s+', ' ', value).strip().casefold()


def matches(text, raw, form):
    body = r'\s+'.join(re.escape(part) for part in form.split())
    pattern = re.compile((r'(?<![A-Za-z0-9_-])' if re.match(r'[A-Za-z0-9]', form) else '')
                         + body + (r'(?![A-Za-z0-9_-])' if re.search(r'[A-Za-z0-9]$', form) else ''), re.I)
    for match in pattern.finditer(text):
        if re.search(r'\n[ \t\r]*\n', match[0]):
            continue
        # Formatting may separate words, but masked formulas/keys must not join
        # fragments into an expression that never appeared in the manuscript.
        original = re.sub(r'\\(?:textbf|textit|textrm|textsf|emph|underline)\*?\s*\{', '', raw[match.start():match.end()])
        if normalized(original.translate(str.maketrans('', '', '{}'))) != normalized(match[0]):
            continue
        yield match


def context(text, start, end):
    left = max(text.rfind('\n\n', 0, start), text.rfind('。', 0, start)) + 1
    right = re.search(r'[。！？!?]|\n\s*\n', text[end:])
    stop = end + right.end() if right else len(text)
    return re.sub(r'\s+', ' ', text[max(left, start - 100):min(stop, end + 140)]).strip()


def concept_finding(raw, text, concept, variants, reason, origin, min_variants=2):
    """Each inner list is one spelling/inflection family, not a new meaning."""
    forms, present, occupied = {}, set(), []
    candidates = []
    for variant_id, spellings in enumerate(variants):
        for spelling in spellings:
            for match in matches(text, raw, spelling):
                candidates.append((variant_id, match))
    for variant_id, match in sorted(candidates, key=lambda item: (-(item[1].end() - item[1].start()), item[1].start())):
        if any(match.start() < end and start < match.end() for start, end in occupied):
            continue
        occupied.append((match.start(), match.end()))
        present.add(variant_id)
        form = re.sub(r'\s+', ' ', match[0]).strip()
        key = normalized(form)
        line = text.count('\n', 0, match.start()) + 1
        occurrence = {'line': line, 'endLine': text.count('\n', 0, match.end() - 1) + 1,
                      'text': context(text, match.start(), match.end())}
        entry = forms.setdefault(key, {'form': form, 'count': 0, 'line': line, 'occurrences': []})
        entry['line'] = min(entry['line'], line)
        entry['count'] += 1
        entry['occurrences'].append(occurrence)
    if len(present) < min_variants:
        return None
    entries = sorted(forms.values(), key=lambda entry: (entry['line'], entry['form']))
    for entry in entries:
        entry['occurrences'].sort(key=lambda item: item['line'])
    first = min(entries, key=lambda entry: entry['line'])
    other = next((entry for entry in entries if entry is not first), first)
    return {'kind': 'terminology-semantic', 'line': first['line'], 'endLine': first['line'],
            'relatedLine': other['line'], 'relatedEndLine': other['line'],
            'relatedText': other['occurrences'][0]['text'],
            'token': first['form'], 'severity': 'review', 'flags': ['possible-same-concept'],
            'text': '; '.join(f"{entry['form']} ({entry['count']})" for entry in entries),
            'metrics': {'concept': concept, 'canonical': '', 'forms': entries,
                        'total': sum(entry['count'] for entry in entries),
                        'problemTypes': ['possible-same-concept'], 'origin': origin,
                        'reason': reason}}


def semantic_findings(raw, text, glossary):
    findings = []
    for concept, variants in FAMILIES:
        row = concept_finding(raw, text, concept, variants,
            'These expressions may refer to the same concept. Check their objects, scope and context; do not unify distinct meanings.',
            'builtin')
        if row:
            findings.append(row)
    for entry in glossary:
        governed = {normalized(form) for form in [entry['canonical'], *entry.get('allowed', []),
                    *entry.get('variants', []), *entry.get('forbidden', [])]}
        # An explicit project decision takes precedence over built-in suspicion.
        findings = [row for row in findings
                    if not {normalized(form['form']) for form in row['metrics']['forms']} <= governed]
        if entry.get('variants'):
            row = concept_finding(raw, text, entry['canonical'],
                [[entry['canonical'], *entry.get('allowed', [])],
                 *[[form] for form in entry['variants']]],
                entry.get('reason') or 'Project/AI concept group: confirm the expressions name the same thing in context.',
                'project')
            if row:
                findings.append(row)
    return findings
