"""Two-field official vocabulary and evidence-backed manuscript comparisons."""
import re
import unicodedata
from collections import defaultdict
from semantic_terms import context, concept_finding, FAMILIES


def key(value):
    return re.sub(r'\s+', ' ', unicodedata.normalize('NFKC', value)).strip().casefold()


def glossary_lookup_key(value):
    """Ignore spacing at a Han–Latin/digit boundary for glossary recognition."""
    return re.sub(r'(?<=[a-z0-9]) (?=[\u3400-\u9fff])|(?<=[\u3400-\u9fff]) (?=[a-z0-9])', '', key(value))


def validate_entries(entries):
    used = {}
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict) or set(entry) - {'zh', 'en'}:
            raise ValueError('Official entries support only zh and en')
        for field in ('zh', 'en'):
            form = entry.get(field, '')
            if not isinstance(form, str) or '\n' in form or '\r' in form:
                raise ValueError('Official expressions must be single-line strings')
            normalized = key(form)
            if not normalized:
                continue
            if normalized in used and used[normalized] != index:
                raise ValueError('Official expressions must be unique across concepts')
            used[normalized] = index
        if not any(entry.get(field, '').strip() for field in ('zh', 'en')):
            raise ValueError('At least one official Chinese or English expression is required')


def spelling_key(value):
    return re.sub(r'[-‐‑–—\s]+', ' ', key(value))


def equivalent(form, official):
    a, b = spelling_key(form), spelling_key(official)
    return a == b or (a.endswith('s') and a[:-1] == b) or (b.endswith('s') and b[:-1] == a)


HAN_TERM = re.compile(r'[\u3400-\u9fff]+')
# A window ending in a conjunction/particle, or beginning in a preposition,
# often cuts a sentence at an arbitrary boundary rather than naming a term.
BOUNDARY_PARTICLES = frozenset('的地得了着过与及和或而但把被由在于为将从向对以也都就又则其该此各个这那之并等')


def chinese_near_findings(raw, text, bank):
    """Indexed one-character substitutions/transpositions, never proven synonyms.

    Position-aware deletion signatures avoid comparing every prose window with
    every bank entry. Restrict fuzzy matching to 4–24 Han characters: short
    words and word-boundary fragments are too ambiguous without segmentation.
    Exact official names are protected, including other near-looking concepts.
    """
    signatures, transpositions = defaultdict(set), defaultdict(set)
    known, terms, lengths = set(), {}, set()
    for index, term in enumerate(bank):
        standard = term.get('zh', '').strip()
        if not HAN_TERM.fullmatch(standard):
            continue
        known.add(standard)
        if not 4 <= len(standard) <= 24:
            continue
        terms[index] = term
        lengths.add(len(standard))
        for position in range(len(standard)):
            # A method may be mentioned without the generic suffix 法. Matching
            # the next prose character against that suffix creates fragments
            # such as “逆方差加权的” and “逆方差加权估”.
            if position == len(standard) - 1 and standard.endswith('法'):
                continue
            signature = standard[:position] + standard[position + 1:]
            signatures[len(standard), position, signature].add(index)
        for position in range(len(standard) - 1):
            if standard[position] != standard[position + 1]:
                swapped = (standard[:position] + standard[position + 1] + standard[position]
                           + standard[position + 2:])
                transpositions[swapped].add(index)
    if not terms:
        return []

    # Track the longest exact official span containing each character. This
    # protects longer names and a complete shorter noun inside a fuzzy window
    # (e.g. “工具变量” inside “由工具变量”, near “弱工具变量”).
    protected_start = list(range(len(text)))
    protected_end = [0] * len(text)
    for standard in known:
        if len(standard) < min(lengths) - 1:
            continue
        for match in re.finditer(re.escape(standard), text):
            for position in range(match.start(), match.end()):
                if match.end() - match.start() > protected_end[position] - protected_start[position]:
                    protected_start[position], protected_end[position] = match.start(), match.end()

    found = defaultdict(dict)
    for run in HAN_TERM.finditer(text):
        for length in sorted(lengths):
            for start in range(run.start(), run.end() - length + 1):
                end = start + length
                form = text[start:end]
                if form in known:
                    continue
                candidates = set(transpositions.get(form, ()))
                for position in range(length):
                    signature = form[:position] + form[position + 1:]
                    candidates.update(signatures.get((length, position, signature), ()))
                # Multiple equally close official concepts need semantic review;
                # do not pick a canonical name by row order.
                if len(candidates) != 1:
                    continue
                if any(min(end, protected_end[position]) - max(start, protected_start[position]) >= length - 1
                       for position in range(start, end)):
                    continue
                if raw[start:end] != form:
                    continue
                index, = candidates
                standard = terms[index]['zh'].strip()
                if ((form[0] != standard[0] and form[0] in BOUNDARY_PARTICLES)
                        or (form[-1] != standard[-1] and form[-1] in BOUNDARY_PARTICLES)):
                    continue
                line = text.count('\n', 0, start) + 1
                occurrence = {'line': line, 'endLine': line, 'text': context(text, start, end)}
                row = found[index].setdefault(form, {'form': form, 'count': 0, 'line': line, 'occurrences': []})
                row['count'] += 1
                row['occurrences'].append(occurrence)

    findings = []
    for index, forms in found.items():
        term = terms[index]
        entries = sorted(forms.values(), key=lambda row: (row['line'], row['form']))
        first = entries[0]
        findings.append({'kind': 'terminology-near-match', 'line': first['line'], 'endLine': first['line'],
                         'token': first['form'], 'severity': 'review', 'flags': ['official-near-match'],
                         'text': '; '.join(f"{row['form']} ({row['count']})" for row in entries),
                         'metrics': {'canonical': term['zh'].strip(), 'officialZh': term['zh'].strip(),
                                     'officialEn': term.get('en', ''), 'forms': entries,
                                     'total': sum(row['count'] for row in entries),
                                     'problemTypes': ['official-near-match'], 'origin': 'official-near-match'}})
    return findings


def official_findings(raw, text, bank):
    findings = chinese_near_findings(raw, text, bank)
    # Known concept families can seed a cheap suspicion even if only one
    # nonofficial expression is present. Semantic equivalence still needs AI.
    for concept, variants in FAMILIES:
        names = [concept, *(form for spellings in variants for form in spellings)]
        targets = [term for term in bank if any(equivalent(name, official)
                   for name in names for official in (term.get('zh', ''), term.get('en', '')) if official)]
        if len(targets) != 1:
            continue
        row = concept_finding(raw, text, concept, variants,
            'A known concept family suggests a possible official counterpart; confirm the meaning in context.',
            'builtin', min_variants=1)
        if not row or len(row['metrics']['forms']) != 1:
            continue
        term = targets[0]
        form = row['metrics']['forms'][0]['form']
        if any(equivalent(form, official) for official in (term.get('zh', ''), term.get('en', '')) if official):
            continue
        row['metrics'].update({'canonical': term.get('zh') or term.get('en', ''),
                               'officialZh': term.get('zh', ''), 'officialEn': term.get('en', '')})
        findings.append(row)
    for term in bank:
        standard = term.get('en', '').strip()
        if not standard:
            continue
        words = re.split(r'[-‐‑–—\s]+', standard)
        pattern = re.compile(r'(?<![A-Za-z0-9_])' + r'[-‐‑–—\s]+'.join(map(re.escape, words)) + r'(?![A-Za-z0-9_])', re.I)
        forms, incorrect = {}, set()
        for match in pattern.finditer(text):
            if re.search(r'\n\s*\n', match[0]):
                continue
            original = raw[match.start():match.end()]
            original = re.sub(r'\\(?:textbf|textit|textrm|textsf|emph|underline)\*?\s*\{', '', original).translate(str.maketrans('', '', '{}'))
            if key(original) != key(match[0]):
                continue
            form = re.sub(r'\s+', ' ', match[0])
            # Sentence-initial capitalization of ordinary terms is grammatical.
            prefix = text[:match.start()].rstrip()
            initial_cap = standard[:1].islower() and form == standard[:1].upper() + standard[1:] and (
                not prefix or prefix[-1:] in '.!?。！？#' or text[text.rfind('\n', 0, match.start()) + 1:match.start()].strip() == '')
            if form != standard and not initial_cap:
                incorrect.add(form)
            line = text.count('\n', 0, match.start()) + 1
            occurrence = {'line': line, 'endLine': text.count('\n', 0, match.end() - 1) + 1,
                          'text': context(text, match.start(), match.end())}
            row = forms.setdefault(form, {'form': form, 'count': 0, 'line': line, 'occurrences': []})
            row['count'] += 1
            row['occurrences'].append(occurrence)
        if not incorrect:
            continue
        entries = list(forms.values())
        first = min((entry for entry in entries if entry['form'] in incorrect), key=lambda row: row['line'])
        findings.append({'kind': 'terminology-official', 'line': first['line'], 'endLine': first['line'],
                         'token': first['form'], 'severity': 'review', 'flags': ['official-spelling'],
                         'text': '; '.join(f"{row['form']} ({row['count']})" for row in entries),
                         'metrics': {'canonical': standard, 'officialZh': term.get('zh', ''), 'officialEn': standard,
                                     'forms': entries, 'total': sum(row['count'] for row in entries),
                                     'problemTypes': ['official-spelling'], 'origin': 'official'}})
    return findings


def reviewed_alias_findings(raw, text, bank, candidates):
    """One observed alias needs contextual evidence AND a real official row.

    The bank remains two-field data; this only consumes the separate AI report.
    Multi-expression groups continue through semantic_findings as before.
    """
    output = []
    for candidate in candidates:
        hints = [(field, candidate.get('official' + field.title(), '').strip()) for field in ('zh', 'en')]
        hints = [(field, form) for field, form in hints if form]
        terms = [term for term in bank if hints and all(key(term.get(field, '')) == key(form) for field, form in hints)]
        if len(terms) != 1 or not candidate.get('reason', '').strip():
            continue
        row = concept_finding(raw, text, candidate['canonical'],
            [[candidate['canonical'], *candidate.get('allowed', [])],
             *[[form] for form in candidate.get('variants', [])]],
            candidate['reason'], 'project', min_variants=1)
        if not row or len(row['metrics']['forms']) != 1:
            continue
        form = row['metrics']['forms'][0]['form']
        if any(equivalent(form, official) for official in (terms[0].get('zh', ''), terms[0].get('en', '')) if official):
            continue
        output.append(row)
    return output


def reference_candidates(findings, bank, candidates):
    """Resolve review groups against real official pairs, never invented labels."""
    output = []
    for row in findings:
        forms = [entry['form'] for entry in row['metrics']['forms']]
        hints = next((candidate for candidate in candidates
                      if candidate.get('canonical') == row['metrics'].get('concept')), {})
        hinted = [(field, hints.get('official' + field.title(), '').strip()) for field in ('zh', 'en')]
        hinted = [(field, form) for field, form in hinted if form]
        matches = [term for term in bank if hinted and all(key(term.get(field, '')) == key(form) for field, form in hinted)]
        if not matches:
            family_names = [name for concept, variants in FAMILIES if concept == row['metrics'].get('concept')
                            for spellings in variants for name in spellings]
            matches = [term for term in bank if any(equivalent(form, official)
                       for form in [*forms, *family_names, row['metrics'].get('concept', '')]
                       for official in [term.get('zh', ''), term.get('en', '')] if form and official)]
        # Different official concepts are not collapsed into a single replacement.
        if len(matches) != 1:
            all_official = all(any(equivalent(form, official) for term in bank
                               for official in [term.get('zh', ''), term.get('en', '')] if official) for form in forms)
            if len(matches) > 1 and all_official:
                continue
            output.append(row)
            continue
        term = matches[0]
        # Both official languages, as well as grammatical number, may coexist.
        if all(any(equivalent(form, official) for official in [term.get('zh', ''), term.get('en', '')] if official) for form in forms):
            continue
        chinese = any(re.search(r'[\u3400-\u9fff]', form) for form in forms)
        row['metrics'].update({'canonical': term.get('zh' if chinese else 'en') or term.get('en' if chinese else 'zh', ''),
                               'officialZh': term.get('zh', ''), 'officialEn': term.get('en', '')})
        output.append(row)
    return output
