"""Source masking shared by manuscript audits. No TeX or user code is executed."""
from __future__ import annotations

import json
import re
from hashlib import sha256
from pathlib import Path

HARD_BREAK = "\u2029"

def blank(text: str) -> str:
    """Mask source syntax without moving the remaining source line numbers."""
    return re.sub(r'[^\n\r]', ' ', text)


def argument_end(text: str, start: int) -> int:
    opening = text[start]
    closing = '}' if opening == '{' else ']'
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
                return i + 1
        i += 1
    return len(text)


def arguments_end(text: str, start: int) -> int:
    i = start
    while True:
        while i < len(text) and text[i].isspace():
            i += 1
        if i < len(text) and text[i] in '{[':
            i = argument_end(text, i)
        else:
            return i


def visible_text(text: str, latex: bool = False, display_boundary: bool = False) -> str:
    """Remove identifiers, math and code; keep prose and original line numbers.

    This is a source-text check, not a TeX renderer. It does not execute macros,
    expand include files or infer typeset numbering and bibliography styles.
    """
    text = re.sub(r'(?m)(?<!\\)((?:\\\\)*)%[^\n]*', lambda m: m[1] + blank(m[0][len(m[1]):]), text) if latex else text
    for pattern in (
        r'```.*?```|~~~.*?~~~|`[^`\n]*`',
        r'\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment|thebibliography|filecontents\*?|tikzpicture|axis|algorithm\*?)\}.*?\\end\{\1\}',
        r'\\verb\*?([^\w\s]).*?\1',
        r'\\begin\{(equation\*?|align\*?|alignat\*?|gather\*?|multline\*?|displaymath|math|eqnarray\*?)\}.*?\\end\{\1\}',
        r'\\\[.*?\\\]|\\\(.*?\\\)',
        r'(?<!\\)\$\$.*?(?<!\\)\$\$',
        r'(?<!\\)\$(?:\\.|[^$])*?(?<!\\)\$',
    ):
        def mask(match):
            value = blank(match[0])
            is_display = ('equation' in pattern or pattern.startswith(r'\\\[')
                          or pattern.startswith(r'(?<!\\)\$\$'))
            return HARD_BREAK + value[1:] if display_boundary and is_display else value
        text = re.sub(pattern, mask, text, flags=re.S)
    if latex:
        start = re.search(r'\\begin\s*\{document\}', text)
        if start:
            text = blank(text[:start.end()]) + text[start.end():]
        end = re.search(r'\\end\s*\{document\}', text)
        if end:
            text = text[:end.start()] + blank(text[end.start():])
    # Markdown links retain the label but not the destination.
    text = re.sub(r'\[([^]\n]*)\]\([^)]*\)',
                  lambda m: ' ' + m[1] + blank(m[0][len(m[1]) + 1:]), text)
    text = re.sub(r'https?://[^\s{}<>]+|\bdoi:\S+', lambda m: blank(m[0]), text, flags=re.I)
    drop = set(('label ref eqref pageref autoref nameref cref Cref vref '
                'subref cpageref Cpageref crefrange Crefrange cpagerefrange Cpagerefrange '
                'vrefrange vpagerefrange refrange '
                'includegraphics includepdf input include includeonly '
                'bibliography bibliographystyle addbibresource printbibliography '
                'documentclass usepackage url path nolinkurl index glossary '
                'addcontentsline setcounter setlength hypersetup geometry newgeometry '
                'definecolor colorlet captionsetup tikzset pgfplotsset lstset lstdefinestyle tcbset '
                'pagestyle thispagestyle fancypagestyle titleformat titlespacing '
                'title author date keywords keyword keywordsCN keywordsEN Keywords KeywordsCN KeywordsEN '
                'affil affiliation altaffiliation institute address email ead corauth corauthref cortext '
                'orcid orcidlink thanks funding grant runningtitle shorttitle titlerunning authorrunning '
                'markboth markright fancyhead fancyfoot lhead rhead chead lfoot rfoot cfoot '
                'subjclass msc jel pacs ccsdesc ccsdescxml enauthor englishtitle ensupervisor supervisor '
                'department school degree received accepted published arxiv preprint '
                'editor journal volume issue pages copyrightyear pubyear pdfinfo graphicspath '
                'theoremstyle newtheorem newenvironment renewenvironment '
                'DeclarePairedDelimiter DeclareMathAlphabet DeclareSymbolFont SetSymbolFont '
                'rowcolor cellcolor '
                'newcommand renewcommand providecommand '
                'NewDocumentCommand RenewDocumentCommand DeclareMathOperator').split())
    command = re.compile(r'\\([A-Za-z@]+)\*?')
    pieces, pos = [], 0
    while match := command.search(text, pos):
        pieces.append(text[pos:match.start()])
        name, end = match[1], match.end()
        if name in drop or re.fullmatch(r'[A-Za-z]*cite[A-Za-z]*', name, re.I):
            end = arguments_end(text, end)
        elif name in {'begin', 'end', 'href', 'hyperref'}:
            i = end
            while i < len(text) and text[i].isspace():
                i += 1
            if i < len(text) and text[i] == ('[' if name == 'hyperref' else '{'):
                end = argument_end(text, i)
        else:
            # Optional labels and short captions are metadata, not extra prose.
            i = end
            while i < len(text) and text[i].isspace():
                i += 1
            if i < len(text) and text[i] == '[':
                end = argument_end(text, i)
        pieces.append(blank(text[match.start():end]))
        pos = end
    pieces.append(text[pos:])
    prose = ''.join(pieces).replace('{', ' ').replace('}', ' ')
    prose = re.sub(r'\\([%&#_])', lambda m: ' ' + m[1], prose)
    return re.sub(r'\\([,;:! /\\])', '  ', prose)



def is_latex(text: str, path: str = '') -> bool:
    return Path(path).suffix.lower() == '.tex' or bool(re.search(r'\\(?:begin\s*\{document\}|documentclass\b)', text))


def heading_spans(text: str) -> list[dict]:
    """Find TeX/Markdown headings with balanced arguments and real source lines."""
    # Ignore headings hidden in comments, code, preamble or source identifiers.
    visible = visible_text(text, is_latex(text))
    chaptered = bool(re.search(r'\\chapter\*?\s*\{', text))
    levels = {'chapter': 1, 'section': 2 if chaptered else 1,
              'subsection': 3 if chaptered else 2, 'subsubsection': 4 if chaptered else 3,
              'paragraph': 5 if chaptered else 4}
    headings = []
    for match in re.finditer(r'(?m)^[ \t]*\\(chapter|section|subsection|subsubsection|paragraph)\*?\s*(?:\[[^\]]*\]\s*)?\{', text):
        start = match.end() - 1
        end = argument_end(text, start)
        title = visible[start + 1:end - 1]
        if not title.strip():
            continue
        headings.append({'start': match.start(), 'end': end,
                         'line': text.count('\n', 0, match.start()) + 1,
                         'endLine': text.count('\n', 0, end - 1) + 1,
                         'level': levels[match[1]], 'title': re.sub(r'\s+', ' ', title).strip()})
    for match in re.finditer(r'(?m)^[ \t]*(#{1,6})[ \t]+([^\n]+)', visible):
        headings.append({'start': match.start(), 'end': match.end(),
                         'line': text.count('\n', 0, match.start()) + 1,
                         'endLine': text.count('\n', 0, match.start()) + 1,
                         'level': len(match[1]), 'title': match[2].strip().rstrip('#').strip()})
    return sorted(headings, key=lambda row: row['start'])


def prose_source(text: str, path: str = '', include_captions: bool = False,
                 display_boundary: bool = False, remove_headings: bool = True) -> str:
    """Mask non-prose environments and headings without losing line locations."""
    latex = is_latex(text, path)
    result = visible_text(text, latex, display_boundary)
    original_visible = result
    # Tables, figures, and their data are excluded; caption opt-in restores only
    # caption argument spans, not the table body or graphics source.
    for match in re.finditer(r'\\begin\{(table\*?|figure\*?|tabular\*?|longtable|array|matrix|bmatrix|pmatrix|IEEEkeywords|keyword\*?|keywords\*?|MSC|JEL)\}.*?\\end\{\1\}', text, re.S):
        replacement = blank(result[match.start():match.end()])
        if display_boundary and replacement:
            replacement = HARD_BREAK + replacement[1:]
        result = result[:match.start()] + replacement + result[match.end():]
        if include_captions:
            for caption in re.finditer(r'\\(?:caption|subcaption)\*?\s*(?:\[[^\]]*\]\s*)?\{', match[0]):
                start = match.start() + caption.end() - 1
                end = argument_end(text, start)
                result = result[:start + 1] + original_visible[start + 1:end - 1] + result[end - 1:]
    if not include_captions:
        for match in re.finditer(r'\\(?:caption|subcaption|footnote)\*?\s*(?:\[[^\]]*\]\s*)?\{', text):
            end = argument_end(text, match.end() - 1)
            result = result[:match.start()] + blank(result[match.start():end]) + result[end:]
    if remove_headings:
        for heading in heading_spans(text):
            start, end = heading['start'], heading['end']
            replacement = blank(result[start:end])
            if replacement:
                replacement = HARD_BREAK + replacement[1:]
            result = result[:start] + replacement + result[end:]
    return result.replace('~', ' ')


def procedural_source(text: str, path: str = '') -> str:
    """Visible procedural prose; tables, comments and proof bodies are excluded."""
    result = prose_source(text, path, display_boundary=True)
    result = re.sub(r'<!--.*?-->', lambda m: blank(m[0]), result, flags=re.S)
    for match in re.finditer(r'\\begin\{(proof|theorem|lemma|proposition|corollary|assumption)\*?\}.*?'
                             r'\\end\{\1\*?\}', text, re.S):
        result = result[:match.start()] + blank(result[match.start():match.end()]) + result[match.end():]
    lines = list(re.finditer(r'(?m)^.*$', result))
    for index in range(1, len(lines)):
        if ('|' not in lines[index - 1][0] or '|' not in lines[index][0]
                or not re.fullmatch(r'\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)*\|?\s*', lines[index][0])):
            continue
        end = index + 1
        while end < len(lines) and '|' in lines[end][0] and lines[end][0].strip():
            end += 1
        a, b = lines[index - 1].start(), lines[end - 1].end()
        result = result[:a] + HARD_BREAK + blank(result[a + 1:b]) + result[b:]
    return result


def source_scope(text: str) -> bool:
    return bool(re.search(r'\\(?:input|include)\b', re.sub(r'(?m)(?<!\\)%[^\n]*', '', text)))


def validate_review_segments(value):
    """Shared schema for the per-segment coverage list in AI review files.

    A segment entry is reading proof for one manuscript segment, not content:
    `id` names the segment the checker computed, `reviewId` ties it to the turn
    that read it, and `count` is that turn's candidate tally.
    """
    segments = value.get('segments')
    if not isinstance(segments, list) or len(segments) > 500:
        raise ValueError('Review segments must be an array of at most 500 entries')
    seen = set()
    for entry in segments:
        if not isinstance(entry, dict) or set(entry) - {'id', 'reviewId', 'count', 'sourceHash'}:
            raise ValueError('Each review segment supports id, reviewId, count and sourceHash only')
        if 'sourceHash' in entry and (not isinstance(entry['sourceHash'], str)
                                     or not re.fullmatch(r'[a-f0-9]{64}', entry['sourceHash'])):
            raise ValueError('Review segment sourceHash must be a SHA-256 fingerprint')
        for field in ('id', 'reviewId'):
            text = entry.get(field)
            if not isinstance(text, str) or not text.strip() or '\n' in text or '\r' in text:
                raise ValueError(f'Review segment {field} must be a nonempty single-line string')
        if 'count' in entry and (not isinstance(entry['count'], int) or isinstance(entry['count'], bool)
                                 or entry['count'] < 0):
            raise ValueError('Review segment count must be a nonnegative integer')
        if entry['id'] in seen:
            raise ValueError('Review segment ids must be unique')
        seen.add(entry['id'])
    return segments


def review_coverage(segments, document_segments):
    """Only content-verified coverage is reusable; legacy ids are not proof."""
    ids = {segment['id'] for segment in document_segments}
    current = {row['id']: row for row in document_segments}
    covered = [{'id': entry['id'], 'reviewId': entry['reviewId'], 'count': entry.get('count', 0),
                'sourceHash': entry['sourceHash']}
               for entry in segments if entry['id'] in ids and entry.get('sourceHash')
               and entry['sourceHash'] == current[entry['id']].get('sourceHash')]
    return covered, [row['id'] for row in document_segments if row['id'] not in {entry['id'] for entry in covered}]


def bind_glossary_states(segments, states):
    if not states:
        return segments
    basis = json.dumps(sorted(states, key=lambda state: state['path']), sort_keys=True)
    return [{**row, 'sourceHash': sha256((row['sourceHash'] + basis).encode()).hexdigest()}
            for row in segments]


def report_payload(path, findings, summary=None, reference=None, scope_limited=False):
    """One uniform protocol for checkers; informational rows are not candidates."""
    return {'candidateCount': sum(row.get('severity', 'review') != 'info' for row in findings),
            'findings': findings, 'reference': reference or [], 'summary': summary or {},
            'scopeLimited': scope_limited, 'file': str(path)}


def render_report(title, report):
    lines = [title, f"Candidates: {report['candidateCount']}",
             'Source-file checks only. Findings need contextual review; no automatic rewriting.']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
    if report['summary'].get('omittedCount'):
        lines.append(f"[INFO] {report['summary']['omittedCount']} additional candidates were not returned; increase --top.")
    for row in [*report['findings'], *report['reference']]:
        tag = 'INFO' if row.get('severity') == 'info' else 'CHECK'
        lines.append(f"[{tag}] {row.get('file', '') + ':' if row.get('file') else ''}L{row['line']} {row['kind']}: {row.get('token', '')}")
        lines.append('  ' + row.get('text', ''))
        if row.get('message'):
            lines.append('  ' + row['message'])
        if row.get('suggestion'):
            lines.append('  修改方向：' + row['suggestion'])
        if row.get('flags'):
            lines.append('  Signals: ' + ', '.join(row['flags']))
        if row.get('metrics'):
            lines.append('  Measures: ' + ', '.join(f'{key}={value}' for key, value in row['metrics'].items()))
        if row.get('relatedText'):
            lines.append(f"  Related L{row.get('relatedLine', 0)}: " + row['relatedText'])
        if row.get('sourceForm') or row.get('revisedForm'):
            lines.append(f"  Source: {row.get('sourceForm', '')}; revised: {row.get('revisedForm', '')}")
    if not report['candidateCount']:
        lines.append('[PASS] No review candidates within the checked scope.')
    return '\n'.join(lines)


def emit_report(title, report, as_json):
    output = render_report(title, report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if as_json else output)


def limit_report(report, top):
    if top > 0 and len(report['findings']) > top:
        report['summary']['omittedCount'] = len(report['findings']) - top
        report['findings'] = report['findings'][:top]
    return report

ABBREVIATION_TOKEN = re.compile(r"(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*(?:[-'’′][A-Za-z0-9]+)*)(?![A-Za-z0-9])")


def abbreviation_tokens(text):
    return list(dict.fromkeys(match[1] for match in ABBREVIATION_TOKEN.finditer(text)
                              if re.search(r'[A-Z]{2}', match[1])))


def definition_records(text, include_chinese=False):
    """Locate plausible parenthetical definitions, without guessing a whole sentence.

    Initials may use all or just the first part of a hyphenated word. Explicit
    bilingual definitions also establish aliases for non-initialism names; an
    English occurrence must still contain the same full phrase next to its name.
    A mixed term may carry a short Chinese suffix, as in
    `Rao–Blackwell 化（RB 化）`: the suffix is part of the term when the
    abbreviation repeats it, so the full form is kept as `Rao–Blackwell 化`.
    """
    records = {}
    cjk = r'[\u3400-\u9fff]'
    token = r'[A-Za-z][A-Za-z0-9]*(?:[-/][A-Za-z0-9]+)*'
    full = r'[A-Za-z][A-Za-z0-9\x27’/ \t\r\n\u3000‐‑–-]{1,180}'
    full_suffix = r'(?:[ \t\u3000]*(?P<full_suffix>' + cjk + r'{1,6}))?'
    abbr_suffix = r'(?:[ \t\u3000]*(?P<abbr_suffix>' + cjk + r'{1,6}))?'
    abbr = r'(?P<abbr>' + token + r')' + abbr_suffix
    trail = r'(?:\s*[,;][ \t]*(?:(?:hereafter|see\b|cf\.)[^()（）\n]{0,60})?)?'
    lead = r'(?:(?:hereafter|abbreviated(?:\s+as)?|short(?:\s+for)?)\s+)?'
    english = re.compile(r'(?P<full>' + full + r')' + full_suffix + r'\s*[（(]\s*' + lead + abbr + trail + r'\s*[）)]')
    reverse_english = re.compile(r'(?<![A-Za-z0-9])' + abbr + r'\s*[（(]\s*(?P<full>' + full + r')' + full_suffix + r'\s*[）)]')
    bilingual = re.compile(r'[（(]\s*(?P<full>' + full + r')' + full_suffix
                           + r'\s*[,，;；]\s*' + abbr + r'\s*[）)]')
    word_pattern = re.compile(r"[A-Za-z0-9][A-Za-z0-9'’]*(?:[-‐‑–]+[A-Za-z0-9'’]+)*")
    connectors = {'of', 'the', 'and', 'a', 'an', 'based', 'on', 'for', 'in', 'with', 'to'}
    number_words = {
        'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5',
        'six': '6', 'seven': '7', 'eight': '8', 'nine': '9', 'ten': '10',
        'first': '1', 'second': '2', 'third': '3',
    }
    aliases = {}

    def key(abbreviation):
        return abbreviation[:-1] if re.fullmatch(r'[A-Z][A-Z0-9]+s', abbreviation) else abbreviation

    def words_of(value):
        return [word[0].casefold().translate(str.maketrans('‐‑–', '---')) for word in word_pattern.finditer(value)]

    def add(match, expansion, full_span=None):
        entry = {'full': expansion,
                 'line': text.count('\n', 0, match.start('abbr')) + 1,
                 'start': match.start('abbr')}
        if full_span is not None:
            entry['fullStart'], entry['fullEnd'] = full_span
        records.setdefault(match['abbr'], []).append(entry)

    def keep_suffix(match, expansion):
        """Attach the Chinese suffix only when the abbreviation repeats it."""
        groups = match.groupdict()
        tail = (groups.get('full_suffix') or '').strip()
        repeated = (groups.get('abbr_suffix') or '').strip()
        return (expansion + ' ' + tail).strip() if tail and repeated else expansion

    def word_choices(word, all_caps_abbr):
        parts = [part for part in re.split(r'[-‐‑–]+', word) if part]
        choices = {word[0].casefold(), ''.join(part[0] for part in parts).casefold()}
        if word.isupper() and len(word) >= 2:
            choices.add(word.casefold())
        if len(parts) >= 2 and parts[0].casefold() in number_words:
            choices.add(number_words[parts[0].casefold()] + ''.join(p[0].casefold() for p in parts[1:]))
        elif word.casefold() in number_words:
            choices.add(number_words[word.casefold()])
        if word.casefold() in connectors:
            choices.add('')
        if not all_caps_abbr:
            first_part = parts[0] if parts else word
            choices.update(first_part[:size].casefold() for size in range(2, min(10, len(first_part)) + 1))
        return choices

    # Chinese name (English name, abbreviation) is an explicit declaration,
    # even when an established method's name is not a strict initialism.
    for match in bilingual.finditer(text):
        if (re.search(r'[A-Z]{2}', match['abbr'])
                and re.search(r'[a-z]{2}', match['full'])
                and re.search(r'[\u3400-\u9fff]{2,50}\s*$', text[max(0, match.start() - 80):match.start()])):
            expansion = keep_suffix(match, match['full'].strip())
            aliases.setdefault(key(match['abbr']), []).append(words_of(expansion))
            add(match, expansion, (match.start('full'), match.end('full')))

    for pattern, from_start in ((english, False), (bilingual, False), (reverse_english, True)):
        for match in pattern.finditer(text):
            name = match['abbr']
            if not re.search(r'[A-Z]{2}', name):
                continue
            if any(record['start'] == match.start('abbr') for record in records.get(name, [])):
                continue
            word_matches = list(word_pattern.finditer(match['full']))
            words = [word[0] for word in word_matches]
            abbr_key = key(name)
            has_digits = bool(re.search(r'\d', abbr_key))
            target = re.sub(r'[^A-Za-z0-9]' if has_digits else r'[^A-Za-z]', '', abbr_key).casefold()
            all_caps_abbr = abbr_key.isupper()
            expansion = None
            expansion_span = None
            indices = range(len(words)) if from_start else range(1, min(12, len(words)) + 1)
            for length in indices:
                if from_start:
                    span_words = words[:length + 1]
                    if len(span_words) > 12:
                        break
                    start_idx, end_idx = 0, length
                else:
                    span_words = words[-length:]
                    start_idx, end_idx = len(words) - length, len(words) - 1
                states = {''}
                for word in span_words:
                    choices = word_choices(word, all_caps_abbr)
                    states = {prefix + choice for prefix in states for choice in choices
                              if target.startswith(prefix + choice)}
                    if not states:
                        break
                known_alias = words_of(' '.join(span_words)) in aliases.get(abbr_key, [])
                if target in states or known_alias:
                    full_offset = match.start('full')
                    expansion = match['full'][word_matches[start_idx].start():word_matches[end_idx].end()].strip()
                    expansion_span = (full_offset + word_matches[start_idx].start(),
                                      full_offset + word_matches[end_idx].end())
                    break
                if from_start:
                    continue
            if expansion:
                add(match, keep_suffix(match, expansion), expansion_span)
    if include_chinese:
        for match in re.finditer(r'(?P<full>[\u3400-\u9fff]{2,50})\s*[（(]\s*(?P<abbr>' + token + r')\s*[）)]', text):
            if re.search(r'[A-Z]{2}', match['abbr']):
                records.setdefault(match['abbr'], []).append({'full': match['full'],
                    'line': text.count('\n', 0, match.start('abbr')) + 1, 'start': match.start('abbr')})
    return {token: sorted(values, key=lambda value: value['start']) for token, values in records.items()}
