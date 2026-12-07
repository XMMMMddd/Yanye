"""Resolve source-level reference lists and ranges without executing TeX."""
from __future__ import annotations

import re

REFERENCE = re.compile(
    r'\\(?:ref|autoref|cref|Cref|vref|pageref|eqref|nameref|subref|cpageref|Cpageref)\*?\s*\{([^{}]+)\}')
RANGE_REFERENCE = re.compile(
    r'\\(?:crefrange|Crefrange|cpagerefrange|Cpagerefrange|vrefrange|vpagerefrange|refrange)'
    r'\*?\s*\{([^{}]+)\}\s*\{([^{}]+)\}')
RANGE_SEPARATOR = r'\s*(?:-{1,3}|[–—−～]|至|到|\bto\b|\\(?:textendash|textemdash|ldots|dots)\s*(?:\{\})?)\s*'
INLINE_RANGE = re.compile(r'(?=' + REFERENCE.pattern + RANGE_SEPARATOR + REFERENCE.pattern + r')')
HYPERREF = re.compile(r'\\hyperref\s*\[([^\]]+)\]')

# Keep an entire printed range/list together when reporting hand-typed numbers.
NUMBER = r'[A-Z]?\d+(?:\.\d+)*(?:[a-z])?'
NUMBER_ATOM = rf'(?:[（(]\s*{NUMBER}\s*[）)]|{NUMBER})'
NUMBER_SEQUENCE = rf'{NUMBER_ATOM}(?:\s*(?:-{{1,3}}|[–—−~～,，、]|至|到|\band\b|\bto\b|及|和)\s*{NUMBER_ATOM})*'


def label_groups(source: str) -> dict[str, str | None]:
    """Use the containing environment/heading, with label prefixes as fallback.

    Label names are identifiers, not printed numbers. A range covers labels of
    the same object type in declaration order; never invent keys from digits.
    """
    token = re.compile(r'\\(?:(begin|end)\s*\{([^{}]+)\}'
                       r'|(chapter|section|subsection|subsubsection|paragraph)\*?\b'
                       r'|label\s*\{([^{}]+)\})')
    environments = []
    heading = None
    groups = {}
    aliases = {'fig': 'figure', 'tab': 'table', 'eq': 'equation',
               'sec': 'section', 'ch': 'chapter', 'chap': 'chapter',
               'app': 'appendix', 'thm': 'theorem', 'lem': 'lemma',
               'def': 'definition', 'prop': 'proposition', 'cor': 'corollary'}
    for match in token.finditer(source):
        action, environment, section, label = match.groups()
        if action == 'begin':
            environments.append(environment.rstrip('*'))
        elif action == 'end':
            environment = environment.rstrip('*')
            if environment in environments:
                environments = environments[:len(environments) - 1 - environments[::-1].index(environment)]
        elif section:
            heading = section
        else:
            group = None
            for env in reversed(environments):
                if env in {'figure', 'sidewaysfigure', 'table', 'sidewaystable', 'longtable'}:
                    group = 'figure' if 'figure' in env else 'table'
                elif env in {'equation', 'align', 'alignat', 'gather', 'multline', 'eqnarray'}:
                    group = 'equation'
                elif env in {'theorem', 'lemma', 'definition', 'proposition', 'corollary', 'algorithm'}:
                    group = env
                if group:
                    break
            prefix = label.split(':', 1)[0].lower() if ':' in label else ''
            fallback = aliases.get(prefix, prefix or heading)
            if heading and fallback in {'section', 'chapter'}:
                fallback = heading
            groups.setdefault(label, group or fallback)
    return groups


def collect_references(source: str) -> dict[str, dict]:
    groups = label_groups(source)
    order = list(groups)
    positions = {name: index for index, name in enumerate(order)}
    references = {}

    def add(target: str, start: int):
        target = target.strip()
        if target:
            references.setdefault(target, {'line': source.count('\n', 0, start) + 1, 'count': 0})
            references[target]['count'] += 1

    def interior(first: str, last: str, start: int):
        first, last = first.strip(), last.strip()
        if first not in positions or last not in positions:
            return
        group = groups[first]
        if group is None or group != groups[last] or positions[first] >= positions[last]:
            return
        for target in order[positions[first] + 1:positions[last]]:
            if groups[target] == group:
                add(target, start)

    for match in REFERENCE.finditer(source):
        for target in match.group(1).split(','):
            add(target, match.start())
    for match in HYPERREF.finditer(source):
        add(match.group(1), match.start())
    for match in RANGE_REFERENCE.finditer(source):
        first, last = match.groups()
        add(first, match.start())
        add(last, match.start())
        interior(first, last, match.start())
    for match in INLINE_RANGE.finditer(source):
        interior(*match.groups(), match.start())
    return references
