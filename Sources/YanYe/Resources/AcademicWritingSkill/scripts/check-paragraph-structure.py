#!/usr/bin/env python3
"""Report paragraph boundaries that do not match the argument structure.

Five source-level paragraph candidates are reported:

  merged-paragraph     two or more complete paragraphs on consecutive lines
                       with no blank line; LaTeX and Markdown then render them
                       as one paragraph
  generic-opener       a paragraph opening with a mechanical phrase
                       (`需要说明的是`, `此外，`, `It should be noted...`) where
                       the real relation may be contrast, cause or a change of
                       function
  oversized-paragraph  more than 1500 Chinese characters in one paragraph;
                       length prompts review, not automatic splitting
  fragmented-run       four or more consecutive one- or two-sentence
                       paragraphs, the note-like rhythm the rule set warns
                       against; a paragraph that carries a display equation is
                       an exposition unit, not a fragment, and is not counted
  isolated-short-paragraph  a single very short sentence standing as its own
                       paragraph, even without a run of short paragraphs;
                       confirm its relation to neighbouring paragraphs

Each finding is a review candidate. The checker does not decide paragraph
meaning: a long paragraph can be one argument, and a short run can be a
legitimate list. Paragraph boundaries follow the original source: a blank line
or a heading ends a paragraph, while a masked display equation or table body
does not split the prose around it. Tables, figures, captions, display math,
headings, the preamble, code and list environments are excluded; line numbers
refer to the selected source file, which is not expanded through `\\input`.
One heading-level signal is reported: a flat run of many paragraphs under one
heading with no subdivision, the skill's signal to promote structure.

Whether a paragraph carries one argument unit, and whether a heading actually
covers the material beneath it, are judgments the thresholds cannot make, so a
full-document AI review may save verified judgments beside the main file as
.academic-writing-paragraph.json; every anchor must still occur inside one
current prose paragraph to become a candidate.

Usage: check-paragraph-structure.py SOURCE [--json]
Exit 0 means the audit ran, including when candidates exist; unusable input is 2.
"""
from __future__ import annotations

import argparse
from bisect import bisect_right
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from audit_project import load_project

from audit_source import (HARD_BREAK, heading_spans, prose_source, report_payload,
                          source_scope, review_coverage, validate_review_segments)
from semantic_terms import matches

STRUCTURAL = re.compile(
    r'^\s*\\(?:begin|end|item|caption|label|bibliography|printbibliography|'
    r'section|chapter|subsection|subsubsection|paragraph|toprule|midrule|'
    r'bottomrule|centering|includegraphics|input|include)\b')
GENERIC_OPENERS = [
    '需要说明的是', '需作如下说明', '需要指出的是', '值得注意的是', '值得一提的是',
    '另外，', '另外,', '此外，', '此外,',
    'it should be noted', 'it is worth noting', 'notably,', 'importantly,', 'interestingly,',
]
LIST_ENV = re.compile(r'\\begin\{(itemize|enumerate|description)\}.*?\\end\{\1\}', re.S)
DISPLAY_MATH_ENV = re.compile(
    r'\\begin\{(?:equation\*?|align\*?|alignat\*?|gather\*?|multline\*?|displaymath|eqnarray\*?)\}')
DISPLAY_MATH_DELIM = re.compile(r'(?<!\\)\\\[|(?<!\\)\$\$')

# Closed categories for the full-document paragraph review. They answer the
# skill's paragraph questions: one complete expository task per paragraph,
# every sentence contributing to it, a clear relation between tasks, no task split
# across paragraphs, and every heading covering the material beneath it.
AI_KINDS = {
    'multi-unit': '一段承载多个独立论述任务',
    'stray-sentence': '句子偏离本段中心',
    'hard-cut': '换题处缺少衔接',
    'split-unit': '完整单元被拆成多段',
    'heading-mismatch': '段落功能与所在标题不符',
    'heading-overflow': '子标题超出父标题范围',
    'flat-run': '同一标题下平铺过多段落',
    'unresolved-ending': '段尾论述未交代完整',
    'inference-gap': '结论缺少直接依据',
    'scope-mismatch': '跨节适用范围不一致',
}

# A local rule that already flags the same paragraph says the same thing the AI
# review would, so that family adds nothing beyond the rule finding.
AI_LOCAL_FAMILY = {
    'multi-unit': frozenset({'oversized-paragraph', 'merged-paragraph'}),
    'split-unit': frozenset({'fragmented-run', 'isolated-short-paragraph'}),
    'hard-cut': frozenset({'generic-opener'}),
    'stray-sentence': frozenset(),
    'heading-mismatch': frozenset(),
    'heading-overflow': frozenset(),
    'flat-run': frozenset({'flat-run'}),
    'unresolved-ending': frozenset(),
    'inference-gap': frozenset(),
    'scope-mismatch': frozenset(),
}

# Long manuscripts are reviewed segment by segment; a cap per segment keeps the
# model reporting its strongest evidence instead of diluting the list.
AI_PARAGRAPHS_PER_SEGMENT = 12

# A heading holding this many prose paragraphs prompts a contextual check for
# distinct tasks that need grouping; the count alone does not require headings.
FLAT_RUN_PARAGRAPHS = 8

# Narrower than the fragmented-run ceilings: one brief sentence is worth
# reviewing on its own, but a substantial one-sentence paragraph is not.
ISOLATED_SHORT_CJK = 40
ISOLATED_SHORT_WORDS = 12


def validate_paragraph_review(value):
    """Strict schema for the AI paragraph-review file; malformed input fails."""
    if (not isinstance(value, dict) or set(value) - {'paragraphs', 'reviewId', 'segments'}
            or not isinstance(value.get('paragraphs'), list)):
        raise ValueError('Paragraph review must be an object with a paragraphs array')
    if 'reviewId' in value and (not isinstance(value['reviewId'], str) or not value['reviewId'].strip()):
        raise ValueError('Paragraph reviewId must be a nonempty string')
    segments = validate_review_segments(value) if 'segments' in value else None
    if len(value['paragraphs']) > 1000:
        raise ValueError('Paragraph review supports at most 1000 paragraphs')
    covered = {}
    for entry in value['paragraphs']:
        if not isinstance(entry, dict) or set(entry) - {
                'anchor', 'kind', 'reason', 'suggestion', 'segment', 'related', 'parentHeading', 'bodyAnchor'}:
            raise ValueError('Invalid field in a paragraph review candidate')
        for field, limit in (('anchor', 500), ('reason', 600), ('suggestion', 600)):
            text = entry.get(field)
            if not isinstance(text, str) or not text.strip() or '\n' in text or '\r' in text:
                raise ValueError(f'Paragraph {field} must be a nonempty single-line string')
            if len(text) > limit:
                raise ValueError(f'Paragraph {field} exceeds {limit} characters')
        if entry['kind'] not in AI_KINDS:
            raise ValueError(f"Paragraph kind must be one of {', '.join(AI_KINDS)}")
        if entry['kind'] == 'heading-overflow':
            parent = entry.get('parentHeading')
            if not isinstance(parent, str) or not parent.strip() or len(parent) > 500 or re.search(r'[\r\n]', parent):
                raise ValueError('Heading overflow needs the visible parent heading')
            if 'bodyAnchor' in entry:
                anchor = entry['bodyAnchor']
                if not isinstance(anchor, str) or not anchor.strip() or len(anchor) > 500 or re.search(r'[\r\n]', anchor):
                    raise ValueError('Heading overflow body evidence must be a single-line source quotation')
        elif 'parentHeading' in entry or 'bodyAnchor' in entry:
            raise ValueError('Only heading overflow can specify a parent heading or associated body evidence')
        if entry['kind'] == 'scope-mismatch':
            related = entry.get('related')
            if (not isinstance(entry.get('segment'), str) or not entry['segment'].strip()
                    or not isinstance(related, dict) or set(related) != {'anchor', 'segment', 'sourceHash'}
                    or any(not isinstance(field, str) or not field.strip() for field in related.values())
                    or len(related['anchor']) > 500 or re.search(r'[\r\n]', related['anchor'])
                    or not re.fullmatch(r'[a-f0-9]{64}', related['sourceHash'])
                    or related['segment'] == entry.get('segment')):
                raise ValueError('Scope mismatch needs a related anchor and fingerprint in another review segment')
        elif 'related' in entry:
            raise ValueError('Only scope mismatch can have related evidence')
        if segments is not None:
            if not isinstance(entry.get('segment'), str) or not entry['segment'].strip():
                raise ValueError('Segmented paragraph review requires a segment id on every entry')
            if entry['segment'] not in {row['id'] for row in segments}:
                raise ValueError('Paragraph segment must name an entry in the segments array')
            covered[entry['segment']] = covered.get(entry['segment'], 0) + 1
    for segment, count in covered.items():
        if count > AI_PARAGRAPHS_PER_SEGMENT:
            raise ValueError(f'Paragraph review segment {segment} exceeds {AI_PARAGRAPHS_PER_SEGMENT} entries')
    return value['paragraphs']


def dedupe_paragraphs(entries):
    """One entry per anchor; a repeated anchor keeps its first review."""
    seen = set()
    unique = []
    for entry in entries:
        key = (entry.get('segment', ''), re.sub(r'\s+', ' ', entry['anchor']).strip().casefold())
        if entry['kind'] == 'scope-mismatch':
            related = entry['related']
            other = (related['segment'], re.sub(r'\s+', ' ', related['anchor']).strip().casefold())
            key = tuple(sorted((key, other)))
        elif entry['kind'] == 'heading-overflow':
            key = (*key, entry['parentHeading'], entry.get('bodyAnchor', ''))
        if key in seen:
            continue
        seen.add(key)
        unique.append(entry)
    return unique


def line_of(text: str, position: int) -> int:
    return text.count('\n', 0, position) + 1


def heading_pairs(headings):
    """Pair each heading with its nearest containing heading."""
    ancestors = []
    for heading in headings:
        while ancestors and ancestors[-1]['level'] >= heading['level']:
            ancestors.pop()
        if ancestors:
            yield heading, ancestors[-1]
        ancestors.append(heading)


def heading_overflow_finding(child, parent, reason, suggestion, metrics):
    return {
        'kind': 'heading-overflow', 'severity': 'review',
        'line': child['line'], 'endLine': child['endLine'],
        'token': child['title'], 'text': child['title'],
        'relatedLine': parent['line'], 'relatedEndLine': parent['endLine'], 'relatedText': parent['title'],
        'message': reason, 'suggestion': suggestion, 'metrics': metrics,
    }


def enumerated_heading_findings(pairs):
    """Screen closed Chinese lists for coordinated child topics needing review."""
    findings = []
    for child, parent in pairs:
        if not re.search(r'[、；]', parent['title']):
            continue
        topics = [part.strip() for part in re.split(r'以及|[、；及与和]', child['title'])]
        if len(topics) < 2 or any(len(re.findall(r'[\u3400-\u9fff]', part)) < 4 for part in topics):
            continue
        missing = [part for part in topics if part not in parent['title']]
        if not missing or len(missing) == len(topics):
            continue
        quotes = '、'.join(f'「{part}」' for part in missing)
        findings.append(heading_overflow_finding(child, parent,
            f'父标题明确列出若干内容，子标题另并列了{quotes}。请核对每一项能否归入父标题，尤其是另列的主题。',
            '核对两个标题及所属正文。若确有独立主题超出范围，同时处理标题和相关段落；固定栏目应请作者确认正文归属。',
            {'unmatchedTopics': missing}))
    return findings


def heading_excerpt(child, starts, body, raw, quotation):
    # Direct prose ends at the next heading, including nested ones.
    next_index = bisect_right(starts, child['start'])
    end = starts[next_index] if next_index < len(starts) else len(body)
    return next((match for match in matches(body, raw, quotation)
                 if child['end'] <= match.start() and match.end() <= end), None)


def reviewed_heading_findings(starts, pairs, entries, local_findings, body, raw, heading_in_segment):
    local_lines = {row['line'] for row in local_findings if row['kind'] == 'heading-overflow'}
    reviewed = []
    for entry in entries:
        if entry['kind'] != 'heading-overflow':
            continue
        quotation = entry.get('bodyAnchor')
        for child, parent in pairs:
            if child['title'] != entry['anchor'] or parent['title'] != entry['parentHeading']:
                continue
            if heading_in_segment and not heading_in_segment(child, entry.get('segment')):
                continue
            metrics = {'origin': 'ai-review', 'segment': entry.get('segment', '')}
            if quotation:
                excerpt = heading_excerpt(child, starts, body, raw, quotation)
                if excerpt is None:
                    continue
                metrics.update(bodyLine=line_of(body, excerpt.start()), bodyText=quotation)
            elif child['line'] in local_lines:
                continue
            reviewed.append(heading_overflow_finding(child, parent, entry['reason'], entry['suggestion'], metrics))
    return reviewed


def pending_heading_body_findings(starts, pairs, earlier, current, body, raw):
    """A title-only change can leave a previously identified passage unresolved."""
    reported = {row['line'] for row in current if row['kind'] == 'heading-overflow'}
    pending = []
    for entry in earlier:
        quotation = entry.get('bodyAnchor')
        if entry['kind'] != 'heading-overflow' or not quotation:
            continue
        under_parent = [(child, parent) for child, parent in pairs
                        if parent['title'] == entry['parentHeading']]
        if any(child['title'] == entry['anchor'] for child, _ in under_parent):
            continue
        found = [(child, parent, match) for child, parent in under_parent
                 if (match := heading_excerpt(child, starts, body, raw, quotation)) is not None]
        if len(found) != 1:
            continue
        child, parent, match = found[0]
        if child['line'] in reported:
            continue
        reported.add(child['line'])
        pending.append(heading_overflow_finding(child, parent,
            f'子标题原为「{entry["anchor"]}」。标题已更改，原候选所引用的正文仍在同一父标题下，需核对新标题与这段正文的归属。',
            '按当前标题核对相关段落。若正文仍独立展开越界主题，联动调整标题、段落和必要的衔接。',
            {'bodyLine': line_of(body, match.start()), 'bodyText': quotation, 'headingBodyPending': True}))
    return pending


def paragraph_units(body: str, raw: str) -> list[dict]:
    """Split the masked body into paragraphs at real source boundaries.

    A paragraph ends at a blank line in the original source or at a heading.
    Masked display math, table bodies and citations become blank in the body
    but must not split a paragraph: a formula inside a sentence is not a
    paragraph boundary, and LaTeX typesets the surrounding text as one unit.
    """
    masked = body.split('\n')
    original = raw.split('\n')
    units, current = [], []

    def flush():
        if current:
            first, last = current[0][0], current[-1][0]
            source = '\n'.join(original[first - 1:last])
            units.append({'line': first, 'endLine': last,
                          'text': '\n'.join(value for _, value in current),
                          'hasMath': bool(DISPLAY_MATH_ENV.search(source)
                                          or DISPLAY_MATH_DELIM.search(source))})
            current.clear()

    for number, line in enumerate(masked, 1):
        if HARD_BREAK in line or (number <= len(original) and not original[number - 1].strip()):
            flush()
            continue
        if line.strip():
            current.append((number, line))
    flush()
    # A short sentence introducing a following display equation is a lead-in,
    # not a fragment, even when the source leaves a blank line before the math.
    for index, unit in enumerate(units):
        following = units[index + 1]['line'] - 1 if index + 1 < len(units) else len(original)
        gap = '\n'.join(original[unit['endLine']:following])
        if DISPLAY_MATH_ENV.search(gap) or DISPLAY_MATH_DELIM.search(gap):
            unit['followedByMath'] = True
    for unit in units:
        unit['visible'] = re.sub(r'\s+', ' ', unit['text']).strip()
    return units


def list_lines(raw: str) -> set[int]:
    rows = set()
    for match in LIST_ENV.finditer(raw):
        first = line_of(raw, match.start())
        last = line_of(raw, match.end())
        rows.update(range(first, last + 1))
    return rows


def sentence_count(text: str) -> int:
    cjk = len(re.findall(r'[。！？!?]', text))
    english = len(re.findall(r'[.!?](?=\s+[A-Z0-9“"(\[])', text))
    return max(1, cjk + english)


def short_unit(unit: dict, short_cjk: int = 80, short_words: int = 25) -> bool:
    text = unit['visible']
    cjk = len(re.findall(r'[\u3400-\u9fff]', text))
    words = len(re.findall(r'[A-Za-z0-9]+(?:[-\'][A-Za-z0-9]+)*', text))
    return sentence_count(text) <= 2 and cjk <= short_cjk and words <= short_words


def fragment_candidate(unit: dict, short_cjk: int, short_words: int) -> bool:
    """A short paragraph is note-like only when it is not tied to a display equation.

    A lead-in sentence introducing a display equation is one exposition unit in
    the source; masking the equation leaves almost no prose, which would
    otherwise read as a fragment. This holds whether the equation sits on the
    adjacent lines or after a blank line.
    """
    if unit.get('hasMath') or unit.get('followedByMath') or unit.get('structuralShort'):
        return False
    return short_unit(unit, short_cjk, short_words)


def complete_paragraph_line(line: str) -> bool:
    stripped = line.strip()
    if len(stripped) < 40 or stripped.startswith('\\') or stripped.startswith('%'):
        return False
    if not re.search(r'[。！？.!?]$', stripped):
        return False
    if re.search(r'[。！？]', stripped):
        return True
    return len(re.findall(r'[A-Za-z0-9]+', stripped)) >= 8


CASE_START = re.compile(
    r'^(?:(?:in|under|for)\s+)?(?:case|setting|scenario)\s+(?:\d+|[ivx]+|(?-i:[A-Z]))\b'
    r'|^(?:在)?(?:情形|场景|设置|情况)[一二三四五六七八九十\d]+(?:[：:、.，,]|中|下|\s)', re.I)
RESULT_START = re.compile(
    r'^\s*(?:\\begin\{(?:theorem|lemma|proposition|corollary|definition|condition)\*?\}'
    r'|(?:\\(?:noindent|textbf|textit)\s*\{?\s*|[*_]{1,2})?'
    r'(?:theorem|lemma|proposition|corollary|definition|condition|定理|引理|命题|推论|定义|条件)'
    r'\s*(?:\d+(?:\.\d+)*|[A-Z](?![A-Za-z])|[一二三四五六七八九十]+)'
    r'(?=\s|[.:：。、，,)}*_]|$))', re.I)
STRUCTURAL_INTRO = re.compile(
    r'\b(?:state|present|introduce|consider|describe|following|as follows)\b|给出|陈述|引入|考虑|如下|以下|下列', re.I)


def mark_structural_short_units(raw, units, skipped):
    """Recognize source-level structural roles without judging paragraph meaning.

    These exclusions apply to both short-paragraph heuristics. AI review still
    evaluates whether the labelled scenarios or theorem lead-ins make sense.
    """
    exempt = set(skipped)
    for match in re.finditer(
            r'\\begin\{(abstract\*?|cnabstract|enabstract|quote|quotation|proof\*?|'
            r'theorem\*?|lemma\*?|proposition\*?|corollary\*?|assumption\*?|definition\*?)\}'
            r'.*?\\end\{\1\}', raw, re.S):
        exempt.update(range(line_of(raw, match.start()), line_of(raw, match.end()) + 1))
    headings = heading_spans(raw)
    for index, heading in enumerate(headings):
        if re.fullmatch(r'(?:abstract|摘要|中文摘要|英文摘要)', heading['title'].strip(), re.I):
            end = next((row['line'] for row in headings[index + 1:]
                        if row['level'] <= heading['level']), len(raw.splitlines()) + 1)
            exempt.update(range(heading['line'], end))
    original = raw.splitlines()
    for unit in units:
        source = '\n'.join(original[unit['line'] - 1:unit['endLine']])
        text = unit['visible'].lstrip('*_ ')
        following = next((original[index].strip() for index in range(unit['endLine'], len(original))
                          if original[index].strip() and not original[index].lstrip().startswith('%')), '')
        unit['structuralShort'] = bool(
            any(line in exempt for line in range(unit['line'], unit['endLine'] + 1))
            or re.search(r'(?m)^\s*(?:[-+*]\s|\d+[.)]\s|>|!\[|\|.*\|\s*$)', source)
            or CASE_START.match(text) or RESULT_START.match(source)
            or (STRUCTURAL_INTRO.search(text)
                and (RESULT_START.match(following) or CASE_START.match(following.lstrip('*_ ')))))


def isolated_short_findings(units, skipped, local_findings, short_cjk, short_words):
    """Screen lone short sentences after recognizing legitimate structural roles."""
    rows = []
    for unit in units:
        if unit['line'] in skipped:
            continue
        if STRUCTURAL.match(unit['text'].strip()) or not fragment_candidate(
                unit, min(short_cjk, ISOLATED_SHORT_CJK), min(short_words, ISOLATED_SHORT_WORDS)):
            continue
        text = unit['visible']
        # Count a final English period as well as internal boundaries, without
        # treating decimal points as sentence endings.
        endings = re.findall(r'[。！？!?]+|\.(?=\s+[A-Z0-9“"(\[]|[”"’\')\]]*\s*$)', text)
        if len(endings) != 1 or not re.search(r'[。！？.!?][”"’\')\]]*$', text):
            continue
        if any(row['kind'] == 'fragmented-run' and row['line'] <= unit['line'] <= row['endLine']
               for row in local_findings):
            continue
        rows.append({
            'kind': 'isolated-short-paragraph', 'line': unit['line'], 'endLine': unit['endLine'],
            'severity': 'review', 'text': text,
            'message': '一句很短的正文独立成段，需结合前后段判断它完成什么论述任务；短本身不等于悬空。',
            'suggestion': '若与相邻段完成同一论述任务，合并到所属段；若只是多余收尾则删除。场景区分、定理引入或其他有明确独立功能的短段可保留，不为凑段长扩写。',
            'metrics': {'cjk': len(re.findall(r'[\u3400-\u9fff]', text)),
                        'words': len(re.findall(r"[A-Za-z0-9]+(?:[-'][A-Za-z0-9]+)*", text)),
                        'sentences': 1},
        })
    return rows


def flat_run_findings(raw: str, units: list[dict], skipped: set[int],
                      threshold: int = FLAT_RUN_PARAGRAPHS) -> list[dict]:
    """Flag a heading whose section accumulates the flat-run threshold of paragraphs.

    Each prose paragraph belongs to its nearest preceding heading of any level,
    so a section with subsections splits across them and only a genuinely flat
    run under one heading reaches the threshold. Paragraphs before the first
    heading, and list or scaffolding lines, are not counted.
    """
    if threshold <= 0:
        return []
    headings = heading_spans(raw)
    if not headings:
        return []
    heading_lines = [heading['line'] for heading in headings]
    grouped: dict[int, list[dict]] = {}
    for unit in units:
        if unit['line'] in skipped or STRUCTURAL.match(unit['text'].strip()):
            continue
        at = bisect_right(heading_lines, unit['line']) - 1
        if at < 0:
            continue
        grouped.setdefault(at, []).append(unit)
    rows = []
    for at, group in grouped.items():
        if len(group) < threshold:
            continue
        heading = headings[at]
        rows.append({'kind': 'flat-run', 'line': heading['line'],
                     'endLine': group[-1]['endLine'], 'severity': 'review',
                     'text': heading['title'],
                     'metrics': {'paragraphs': len(group), 'level': heading['level']}})
    return rows


def merged_runs(text: str) -> list[dict]:
    lines = text.split('\n')
    runs, start, previous = [], None, 0
    for number, line in enumerate(lines, 1):
        if complete_paragraph_line(line):
            if start is None:
                start = number
            previous = number
            continue
        if start is not None:
            if previous > start:
                runs.append({'line': start, 'endLine': previous,
                             'lines': previous - start + 1})
            start = None
    if start is not None and previous > start:
        runs.append({'line': start, 'endLine': previous, 'lines': previous - start + 1})
    return runs


def ai_paragraph_findings(units, text, raw, entries, local_findings, skipped):
    """Expand reviewed anchors into one candidate per verified paragraph.

    The review file is evidence, not truth: an anchor that no longer occurs in
    a current prose paragraph is stale and dropped. An anchor whose paragraph a
    local rule of the same family already flags adds nothing beyond the rule
    finding, so it is skipped too. A flat-run anchor reports its section once:
    repeated anchors in the same heading range collapse into the first hit.
    """
    covered = [(row['kind'], row['line'], row['endLine']) for row in local_findings]
    heading_lines = [heading['line'] for heading in heading_spans(raw)]
    flat_sections = set()
    rows = []
    for entry in entries:
        if entry['kind'] == 'heading-overflow':
            continue
        for match in matches(text, raw, entry['anchor']):
            line = line_of(text, match.start())
            if entry['kind'] == 'scope-mismatch' and line != entry.get('anchorLine'):
                continue
            unit = next((row for row in units if row['line'] <= line <= row['endLine']), None)
            if unit is None or unit['line'] in skipped or STRUCTURAL.match(unit['text'].strip()):
                continue
            blocked = AI_LOCAL_FAMILY[entry['kind']]
            if any(kind in blocked and not (end < unit['line'] or unit['endLine'] < begin)
                   for kind, begin, end in covered):
                continue
            if entry['kind'] == 'flat-run':
                section = bisect_right(heading_lines, unit['line']) - 1
                if section in flat_sections:
                    continue
                flat_sections.add(section)
            visible = unit['visible']
            anchor = re.sub(r'\s+', ' ', match[0]).strip()
            precise = entry['kind'] in {'unresolved-ending', 'stray-sentence', 'inference-gap', 'scope-mismatch'}
            rows.append({
                'kind': entry['kind'], 'line': line if precise else unit['line'],
                'endLine': line_of(text, match.end() - 1) if precise else unit['endLine'],
                'severity': 'review', 'token': anchor,
                'text': anchor if precise else visible[:160], 'flags': ['ai-paragraph'],
                **entry.get('relatedFinding', {}),
                'message': entry['reason'], 'suggestion': entry['suggestion'],
                'metrics': {
                    'cjk': len(re.findall(r'[\u3400-\u9fff]', visible)),
                    'words': len(re.findall(r'[A-Za-z0-9]+(?:[-\'][A-Za-z0-9]+)*', visible)),
                    'sentences': sentence_count(visible),
                    'origin': 'ai-review', 'segment': entry.get('segment', ''),
                },
            })
    return rows


def verify_scope_findings(document, path, entries, segments):
    """Resolve both quotations against their current source ranges."""
    if not any(entry['kind'] == 'scope-mismatch' for entry in entries):
        return entries, set()
    raw = document.text
    body = prose_source(raw, path)
    by_id = {row['id']: row for row in segments}

    def locate(anchor, segment):
        found = []
        for match in matches(body, raw, anchor):
            lines = line_of(body, match.start()), line_of(body, match.end() - 1)
            start = document.position_location(match.start())
            end = document.position_location(match.end() - 1)
            if (start and end and start[0] == end[0] == segment['file']
                    and segment['line'] <= start[1] <= end[1] <= segment['endLine']):
                found.append(lines)
        return found[0] if len(found) == 1 else None

    verified, stale = [], set()
    for entry in entries:
        if entry['kind'] != 'scope-mismatch':
            verified.append(entry)
            continue
        evidence = entry['related']
        related = by_id.get(evidence['segment'])
        primary = by_id.get(entry.get('segment'))
        if related is None or related['sourceHash'] != evidence['sourceHash']:
            stale.add(entry.get('segment'))
            continue
        anchor = locate(entry['anchor'], primary) if primary else None
        other = locate(evidence['anchor'], related)
        if anchor is None or other is None:
            stale.add(entry.get('segment'))
            continue
        verified.append({**entry, 'anchorLine': anchor[0], 'relatedFinding': {
            'relatedLine': other[0], 'relatedEndLine': other[1], 'relatedText': evidence['anchor'],
        }})
    return verified, stale


def audit(raw: str, path: str, oversized_cjk: int = 1500, fragment_run: int = 4,
          short_cjk: int = 80, short_words: int = 25, ai_paragraphs=None,
          flat_run: int = FLAT_RUN_PARAGRAPHS, heading_in_segment=None, earlier_heading_reviews=()) -> dict:
    body = prose_source(raw, path)
    units = [unit for unit in paragraph_units(body, raw) if unit['visible']]
    skipped = list_lines(raw)
    mark_structural_short_units(raw, units, skipped)
    findings = []
    checked = 0

    for run in merged_runs(body):
        findings.append({
            'kind': 'merged-paragraph', 'line': run['line'], 'endLine': run['endLine'],
            'severity': 'review', 'text': '',
            'metrics': {'lines': run['lines']},
        })

    for unit in units:
        if unit['line'] in skipped or STRUCTURAL.match(unit['text'].strip()):
            continue
        checked += 1
        cjk = len(re.findall(r'[\u3400-\u9fff]', unit['visible']))
        words = len(re.findall(r'[A-Za-z0-9]+(?:[-\'][A-Za-z0-9]+)*', unit['visible']))
        sentences = sentence_count(unit['visible'])
        lower = unit['visible'].lower()
        opener = next((marker for marker in GENERIC_OPENERS if lower.startswith(marker.lower())), None)
        if opener:
            findings.append({
                'kind': 'generic-opener', 'line': unit['line'], 'endLine': unit['endLine'],
                'severity': 'review', 'token': opener, 'text': unit['visible'][:160],
                'metrics': {'cjk': cjk, 'words': words, 'sentences': sentences},
            })
        if cjk > oversized_cjk:
            findings.append({
                'kind': 'oversized-paragraph', 'line': unit['line'], 'endLine': unit['endLine'],
                'severity': 'review', 'text': unit['visible'][:160],
                'metrics': {'cjk': cjk, 'words': words, 'sentences': sentences},
            })

    index = 0
    while index < len(units):
        unit = units[index]
        if unit['line'] in skipped or STRUCTURAL.match(unit['text'].strip()) \
                or not fragment_candidate(unit, short_cjk, short_words):
            index += 1
            continue
        run = [unit]
        for later in units[index + 1:]:
            if later['line'] in skipped or STRUCTURAL.match(later['text'].strip()) \
                    or not fragment_candidate(later, short_cjk, short_words):
                break
            run.append(later)
        if len(run) >= fragment_run:
            findings.append({
                'kind': 'fragmented-run', 'line': unit['line'], 'endLine': run[-1]['endLine'],
                'severity': 'review', 'text': unit['visible'][:160],
                'metrics': {'paragraphs': len(run)},
            })
            index += len(run)
        else:
            index += 1

    findings.extend(isolated_short_findings(units, skipped, findings, short_cjk, short_words))
    findings.extend(flat_run_findings(raw, units, skipped, flat_run))
    headings = heading_spans(raw)
    pairs = list(heading_pairs(headings))
    starts = [heading['start'] for heading in headings]
    findings.extend(enumerated_heading_findings(pairs))
    entries = dedupe_paragraphs(ai_paragraphs or [])
    reviewed = ai_paragraph_findings(units, body, raw, entries, findings, skipped)
    heading_reviews = reviewed_heading_findings(starts, pairs, entries, findings, body, raw, heading_in_segment)
    with_body = {row['line'] for row in heading_reviews if row['metrics'].get('bodyText')}
    findings = [row for row in findings if row['kind'] != 'heading-overflow' or row['line'] not in with_body]
    reviewed.extend(heading_reviews)
    findings.extend(reviewed)
    findings.extend(pending_heading_body_findings(starts, pairs, earlier_heading_reviews, findings, body, raw))
    findings.sort(key=lambda row: (row['line'], row['kind']))
    report = report_payload(path, findings, {
        'paragraphs': len(units), 'examined': checked,
        'mergedRuns': sum(row['kind'] == 'merged-paragraph' for row in findings),
        'openers': sum(row['kind'] == 'generic-opener' for row in findings),
        'oversized': sum(row['kind'] == 'oversized-paragraph' for row in findings),
        'fragmentRuns': sum(row['kind'] == 'fragmented-run' for row in findings),
        'isolatedShortParagraphs': sum(row['kind'] == 'isolated-short-paragraph' for row in findings),
        'flatRuns': sum(row['kind'] == 'flat-run' for row in findings),
        'aiParagraphs': len(reviewed),
        'thresholds': {'oversizedCjk': oversized_cjk, 'fragmentRun': fragment_run,
                       'shortCjk': short_cjk, 'shortWords': short_words,
                       'isolatedShortCjk': min(short_cjk, ISOLATED_SHORT_CJK),
                       'isolatedShortWords': min(short_words, ISOLATED_SHORT_WORDS),
                       'flatRun': FLAT_RUN_PARAGRAPHS},
    }, [], source_scope(raw))
    report['kind'] = 'paragraph-structure'
    return report


LABELS = {
    'merged-paragraph': 'complete paragraphs on consecutive lines without a blank line',
    'generic-opener': 'mechanical opener; check the real relation',
    'oversized-paragraph': 'paragraph exceeds the oversized Chinese-character threshold',
    'fragmented-run': 'run of short paragraphs at or above the fragment threshold',
    'isolated-short-paragraph': 'one very short sentence stands alone; check whether it belongs with adjacent prose',
    'flat-run': 'heading accumulates the flat-run threshold of paragraphs without subdivisions',
    'multi-unit': 'AI review: paragraph carries more than one argument unit',
    'stray-sentence': 'AI review: sentence does not support the paragraph center',
    'hard-cut': 'AI review: subject or function changes without a link to the previous paragraph',
    'split-unit': 'AI review: one argument unit is split across paragraphs',
    'heading-mismatch': 'AI review: paragraph function differs from what its heading promises',
    'heading-overflow': 'check whether the parent heading covers every named child topic',
    'unresolved-ending': 'AI review: a point raised at the paragraph end is left unresolved',
    'inference-gap': 'AI review: a conclusion lacks a direct premise',
    'scope-mismatch': 'AI review: sections give different applicable conditions',
}


def render(report: dict, path: str) -> str:
    lines = [f'Paragraph structure audit: {path}',
             f"Paragraphs examined: {report['summary']['examined']} (units: {report['summary']['paragraphs']}).",
             'Scope: prose paragraphs and heading hierarchy. Tables, figures, captions, math, code and lists excluded.',
             '核对段落边界候选，并核验全文 AI 复核给出的段落判断；长段和短段并不自动构成问题。',
             f"Candidates: {report['candidateCount']}", '']
    if report['scopeLimited']:
        lines.append('[INFO] Include files were not expanded; only the selected source file was checked.')
        lines.append('')
    for row in report['findings']:
        span = f"L{row['line']}" if row['endLine'] == row['line'] else f"L{row['line']}-{row['endLine']}"
        lines.append(f"[CHECK] {span} {row['kind']}: {LABELS[row['kind']]}")
        if row.get('text'):
            lines.append('  ' + row['text'][:140])
        if row['kind'] == 'heading-overflow':
            lines.append(f"  父标题 L{row['relatedLine']} " + row['relatedText'])
            if row['metrics'].get('bodyText'):
                lines.append(f"  正文 L{row['metrics']['bodyLine']} " + row['metrics']['bodyText'])
            lines.append('  ' + row['message'])
        if row['metrics'].get('origin') == 'ai-review':
            lines.append('  类别：' + AI_KINDS[row['kind']] + '（全文段落复核候选，仍需逐段复核）')
    if not report['candidateCount']:
        lines.append('[PASS] No paragraph-structure candidates.')
    if report['summary'].get('uncoveredSegments'):
        lines.append("[INFO] 全文段落复核未覆盖段：" + '、'.join(report['summary']['uncoveredSegments'])
                     + '；这些段落尚未经本轮通读。')
    lines.append('A long paragraph need not be split when it carries one argument; '
                 'confirm each candidate in context.')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--oversized-cjk', type=int, default=1500,
                        help='flag a paragraph above this Chinese-character count')
    parser.add_argument('--fragment-run', type=int, default=4,
                        help='flag a run of this many or more short paragraphs')
    parser.add_argument('--short-cjk', type=int, default=80,
                        help='Chinese-character ceiling for a short paragraph')
    parser.add_argument('--short-words', type=int, default=25,
                        help='word ceiling for a short paragraph')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    if any(getattr(args, field) <= 0 for field in ('oversized_cjk', 'fragment_run', 'short_cjk', 'short_words')):
        parser.error('paragraph thresholds must be positive')
    try:
        document = load_project(args.file)
        raw = document.text
        ai_paragraphs, states, review_id = [], [], ''
        earlier_heading_reviews = []
        review_segments = document.review_segments()
        coverage, uncovered = [], [row['id'] for row in review_segments]
        stale = set()
        review_file = Path(args.file).absolute().parent / '.academic-writing-paragraph.json'
        if review_file.exists():
            data = review_file.read_bytes()
            if len(data) > 1_000_000:
                raise ValueError('Paragraph review exceeds 1 MB')
            value = json.loads(data.decode('utf-8-sig'))
            ai_paragraphs = validate_paragraph_review(value)
            states.append({'path': str(review_file.absolute()), 'hash': sha256(data).hexdigest()})
            review_id = value.get('reviewId', '')
            coverage, uncovered = review_coverage(value.get('segments', []), review_segments)
            if 'segments' in value:
                covered = {row['id'] for row in coverage}
                earlier_heading_reviews = [row for row in ai_paragraphs if row['kind'] == 'heading-overflow'
                                           and row.get('segment') not in covered and row.get('bodyAnchor')]
                ai_paragraphs = [row for row in ai_paragraphs if row.get('segment') in covered]
            ai_paragraphs, stale = verify_scope_findings(document, args.file, ai_paragraphs, review_segments)
            if stale:
                coverage = [row for row in coverage if row['id'] not in stale]
                pending = set(uncovered) | stale
                uncovered = [row['id'] for row in review_segments if row['id'] in pending]
        segments_by_id = {row['id']: row for row in review_segments}

        def heading_in_segment(heading, segment_id):
            if not segment_id:
                return True
            segment = segments_by_id.get(segment_id)
            location = document.position_location(heading['start'])
            return (segment and location and segment['file'] == location[0]
                    and segment['line'] <= location[1] <= segment['endLine'])

        report = audit(raw, args.file, args.oversized_cjk, args.fragment_run,
                       args.short_cjk, args.short_words, ai_paragraphs=ai_paragraphs,
                       heading_in_segment=heading_in_segment, earlier_heading_reviews=earlier_heading_reviews)
        report['summary']['paragraphReviewId'] = review_id
        report['summary']['paragraphCoverage'] = coverage
        report['summary']['uncoveredSegments'] = uncovered
        if stale:
            report['summary']['paragraphScopeNeedsReview'] = [row['id'] for row in review_segments if row['id'] in stale]
        report['summary']['reviewSegments'] = review_segments
        document.sources.extend(states)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    document.map_report(report)
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
