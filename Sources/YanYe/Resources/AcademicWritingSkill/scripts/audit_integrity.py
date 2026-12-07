"""Observable protected-content changes; candidates never assert equivalence."""
from collections import Counter
from decimal import Decimal
import re

from audit_project import directive_text
from audit_source import prose_source, is_latex


NUMBER = re.compile(r'(?<![A-Za-z0-9_])[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?(?![A-Za-z0-9_])')
UNIT = re.compile(r'(?<![A-Za-z])(?:\d+(?:\.\d+)?)\s*(%|％|mg|kg|g|mL|ml|L|mm|cm|km|ms|s|μmol|mmol|nmol|人|例|名|倍|年|月|天|小时)(?![A-Za-z])')
NEGATION = re.compile(r'(?<![A-Za-z])(?:not|no|never|without|non-significant|nonsignificant)(?![A-Za-z])'
                      r'|未(?:见|能|达到|发现|观察|支持)|无(?:统计学)?显著|不(?:显著|支持|能|存在|增加|降低|影响)|否认', re.I)
MATH = re.compile(r'\\begin\{(equation\*?|align\*?|alignat\*?|gather\*?|multline\*?|displaymath|math|eqnarray\*?)\}.*?\\end\{\1\}'
                  r'|\\\[.*?\\\]|\\\(.*?\\\)|(?<!\\)\$\$.*?(?<!\\)\$\$|(?<!\\)\$(?:\\.|[^$])*?(?<!\\)\$', re.S)
CITATION = re.compile(r'\\[A-Za-z]*cite[A-Za-z]*\*?\s*(?:\[[^\]]*\]\s*)*\{([^{}]+)\}', re.I)
LABEL = re.compile(r'\\label\s*\{([^{}]+)\}')


def records(raw, path):
    prose = prose_source(raw, path, include_captions=True)
    source = directive_text(raw, is_latex(raw, path))
    groups = {}

    def collect(kind, matches, text, normalize):
        rows = []
        for match in matches:
            for key, display in normalize(match):
                rows.append((key, display, text.count('\n', 0, match.start()) + 1))
        groups[kind] = rows

    collect('revision-number', NUMBER.finditer(prose), prose,
            lambda m: [(str(Decimal(m[0]).normalize()), m[0])])
    collect('revision-unit', UNIT.finditer(prose), prose,
            lambda m: [(str(Decimal(re.match(r'\d+(?:\.\d+)?', m[0])[0]).normalize()) + ':' + m[1].replace('％', '%'), m[0])])
    collect('revision-negation', NEGATION.finditer(prose), prose,
            lambda m: [(m[0].lower(), m[0])])
    collect('revision-formula', MATH.finditer(source), source,
            lambda m: [(re.sub(r'\s+', '', m[0]), m[0])])
    collect('revision-citation', CITATION.finditer(source), source,
            lambda m: [(key.strip(), key.strip()) for key in m[1].split(',') if key.strip()])
    collect('revision-label', LABEL.finditer(source), source,
            lambda m: [(m[1], m[1])])
    return groups


def numeric_contexts(raw, path):
    """Index stable clauses, retaining number order within each object context.

    Compare the text surrounding numbers, not document order: moving intact
    sentences or paragraphs must not look like reassignment. Ambiguous repeated
    contexts and substantial rewording are deliberately left to semantic review.
    """
    prose = prose_source(raw, path, include_captions=True)
    contexts = {}
    start = 0
    line = 1
    boundaries = list(re.finditer(r'[，,；;。！？!?]|\.(?=\s|$)|\n\s*\n|\u2029', prose))
    for end, next_start in [*((m.start(), m.end()) for m in boundaries), (len(prose), len(prose))]:
        clause = prose[start:end]
        matches = list(NUMBER.finditer(clause))
        if matches:
            signature = NUMBER.sub('#', clause).casefold()
            signature = re.sub(r'\b(?:had|has|have|was|were|is|are)\b', '', signature)
            signature = re.sub(r'\s+', '', signature)
            signature = re.sub(r'(?:共有|共计|纳入|包括|为|有)(?=#)', '', signature)
            # A quantity alone is not an object. Require a nontrivial literal
            # context, and avoid guessing relationships for repeated clauses.
            words = re.findall(r'[A-Za-z]+|[\u4e00-\u9fff]', signature)
            if len(words) >= 2 or any(len(word) >= 3 for word in words):
                lead = len(clause) - len(clause.lstrip())
                contexts.setdefault(signature, []).append({
                    'values': [str(Decimal(match[0]).normalize()) for match in matches],
                    'text': clause.strip(), 'line': line + clause.count('\n', 0, lead),
                    'endLine': line + clause.count('\n'),
                })
        line += prose.count('\n', start, next_start)
        start = next_start
    return contexts


def association_findings(source, revised, source_path, revised_path):
    original, edited = numeric_contexts(source, source_path), numeric_contexts(revised, revised_path)
    findings = []
    for signature, old_rows in original.items():
        new_rows = edited.get(signature, [])
        if len(old_rows) != 1 or len(new_rows) != 1:
            continue
        old, new = old_rows[0], new_rows[0]
        if old['values'] == new['values']:
            continue
        findings.append({'kind': 'revision-number-association',
                         'line': new['line'], 'endLine': new['endLine'],
                         'relatedLine': old['line'], 'relatedEndLine': old['endLine'],
                         'text': new['text'], 'relatedText': old['text'],
                         'sourceForm': old['text'], 'revisedForm': new['text'],
                         'severity': 'review', 'token': '',
                         'metrics': {'before': old['values'], 'after': new['values'], 'context': signature}})
    return findings


def integrity_findings(source, revised, source_path, revised_path):
    before, after = records(source, source_path), records(revised, revised_path)
    findings = []
    for kind, old in before.items():
        new = after[kind]
        removed = Counter(row[0] for row in old) - Counter(row[0] for row in new)
        added = Counter(row[0] for row in new) - Counter(row[0] for row in old)
        if not removed and not added:
            continue
        old_rows = [row for row in old if row[0] in removed]
        new_rows = [row for row in new if row[0] in added]
        old_form = '; '.join(f'{next(row[1] for row in old_rows if row[0] == key)} ×{count}' for key, count in removed.items())
        new_form = '; '.join(f'{next(row[1] for row in new_rows if row[0] == key)} ×{count}' for key, count in added.items())
        line = new_rows[0][2] if new_rows else 0
        # Deletions have no new source position; keep line=0, with the original
        # location separately, rather than pretending the removed text is L1.
        findings.append({'kind': kind, 'line': line, 'endLine': line,
                         'relatedLine': old_rows[0][2] if old_rows else 0,
                         'severity': 'review', 'sourceForm': old_form, 'revisedForm': new_form,
                         'token': new_rows[0][1] if new_rows else old_rows[0][1],
                         'text': 'Protected content changed; verify whether this was intentional. '
                                 'Equal token counts do not establish semantic equivalence.',
                         'metrics': {'removed': dict(removed), 'added': dict(added)}})
    # Global changes already have their own diagnostics. This adds the missing
    # case where every number survives, but its object or position changes.
    if Counter(row[0] for row in before['revision-number']) == Counter(row[0] for row in after['revision-number']):
        findings.extend(association_findings(source, revised, source_path, revised_path))
    return findings
