"""Read optional, evidence-backed AI discoveries without calling a model.

Each check owns its result file. Coverage is bound to the main manuscript, the
segment contents and nearby context; a copied/stale result cannot
complete a new detection run. Candidates still require contextual review.
"""
from __future__ import annotations

from hashlib import sha256
import json
import re

from audit_source import prose_source, procedural_source
from semantic_terms import matches


KINDS = {
    'method-exposition': {'method-order-defense', 'method-risk-explanation', 'method-recap'},
    'sentence-length': {'ambiguous-reference', 'overloaded-sentence', 'choppy-sentences'},
    'connective-repetition': {'relation-mismatch', 'redundant-connective'},
    'noun-chains': {'ambiguous-modifier', 'noun-stack'},
    'claim-strength': {'unsupported-comparison', 'causal-overreach', 'scope-overreach'},
    'mathematical-notation': {'undefined-symbol', 'symbol-role-conflict', 'notation-inconsistency',
                             'unnecessary-alias', 'formula-mismatch', 'quantity-confusion', 'equation-numbering'},
}
PER_SEGMENT = 12


def text_field(value, name, limit):
    text = value.get(name)
    if (not isinstance(text, str) or not text.strip() or len(text) > limit
            or '\n' in text or '\r' in text):
        raise ValueError(f'AI detection {name} must be a nonempty single-line string (max {limit})')
    return text


def validate(value, check):
    if (not isinstance(value, dict) or set(value) != {'path', 'check', 'reviewId', 'segments'}
            or value['check'] != check):
        raise ValueError('AI detection result must name this main path and check')
    text_field(value, 'path', 4096)
    text_field(value, 'reviewId', 200)
    segments = value['segments']
    if not isinstance(segments, list) or len(segments) > 500:
        raise ValueError('AI detection segments must be an array of at most 500 entries')
    seen = set()
    for segment in segments:
        if (not isinstance(segment, dict) or set(segment) != {
                'id', 'file', 'line', 'endLine', 'sourceHash', 'reviewId', 'findings'}):
            raise ValueError('AI detection segment requires exact source bounds, fingerprint and findings')
        for key in ('id', 'file', 'sourceHash', 'reviewId'):
            text_field(segment, key, 4096 if key == 'file' else 200)
        if not re.fullmatch(r'[a-f0-9]{64}', segment['sourceHash']):
            raise ValueError('AI detection sourceHash must be a SHA-256 fingerprint')
        if segment['id'] in seen:
            raise ValueError('AI detection segment ids must be unique')
        seen.add(segment['id'])
        for key in ('line', 'endLine'):
            if type(segment[key]) is not int or segment[key] < 1:
                raise ValueError('AI detection segment line bounds must be positive integers')
        if segment['endLine'] < segment['line']:
            raise ValueError('AI detection segment line bounds are reversed')
        findings = segment['findings']
        if not isinstance(findings, list) or len(findings) > PER_SEGMENT:
            raise ValueError(f'AI detection supports at most {PER_SEGMENT} findings per segment')
        for entry in findings:
            if not isinstance(entry, dict) or set(entry) != {'line', 'anchor', 'kind', 'reason', 'suggestion'}:
                raise ValueError('AI detection finding supports line, anchor, kind, reason and suggestion only')
            if type(entry['line']) is not int or not segment['line'] <= entry['line'] <= segment['endLine']:
                raise ValueError('AI detection finding must start inside its segment')
            for key, limit in (('anchor', 800), ('reason', 1000), ('suggestion', 600)):
                text_field(entry, key, limit)
            if not isinstance(entry['kind'], str) or entry['kind'] not in KINDS[check]:
                raise ValueError(f'AI detection kind is not supported for {check}')
    return value


def detection_segments(document, check, review_text=None, path_mapper=None):
    if check != 'mathematical-notation':
        return document.review_segments(path_mapper=path_mapper), ''
    if review_text is None:
        from notation_source import notation_source
        review_text = notation_source(document.text, str(document.path))
    segments = document.review_segments(review_text=review_text, path_mapper=path_mapper)
    # Bind mathematical judgments to all sources. During a confirmed move,
    # reconstruct the old coordinate system from the current source bytes.
    sources = document.sources if path_mapper is None else [
        {**state, 'path': path_mapper(state['path'])} for state in document.sources]
    basis = sha256(json.dumps(sources, sort_keys=True).encode()).hexdigest()
    return [{**row, 'sourceHash': sha256((row['sourceHash'] + basis).encode()).hexdigest()}
            for row in segments], basis


def apply_ai_detection(document, report, check, stop_at=None):
    """Append verified discoveries before mapping expanded lines to source files."""
    if check not in KINDS:
        raise ValueError(f'Unsupported AI detection check: {check}')
    mathematical = check == 'mathematical-notation'
    if mathematical:
        from notation_source import notation_source, notation_matches
        body = notation_source(document.text, str(document.path))
        find_matches = notation_matches
    elif check == 'method-exposition':
        body = procedural_source(document.text, str(document.path))
        find_matches = matches
    else:
        body = prose_source(document.text, str(document.path), display_boundary=True)
        find_matches = matches
    segments, notation_basis = detection_segments(document, check, review_text=body)
    if stop_at is not None:
        # Respect the sentence checker's explicit appendix/line cutoff.
        allowed = {document.location(line) for line in range(1, min(stop_at, len(document.starts)) + 1)}
        segments = [row for row in segments if (row['file'], row['line']) in allowed
                    and (row['file'], row['endLine']) in allowed]
    summary = report.setdefault('summary', {})
    summary.update(reviewSegments=segments, aiDetectionReviewId='', aiDetectionCoverage=[],
                   aiDetectionStored=False, aiDetectionRejected=0, aiDetectionCandidates=0,
                   aiDetectionUncovered=[row['id'] for row in segments])
    if mathematical:
        summary['notationDependencyHash'] = notation_basis
    path = document.path.parent / f'.academic-writing-{document.path.name}-{check}-ai.json'
    if not path.exists():
        return report
    data = path.read_bytes()
    if len(data) > 4_000_000:
        raise ValueError('AI detection result exceeds 4 MB')
    value = validate(json.loads(data.decode('utf-8-sig')), check)
    document.sources.append({'path': str(path), 'hash': sha256(data).hexdigest()})
    summary['aiDetectionStored'] = True
    if value['path'] != str(document.path):
        # Segment IDs and fingerprints bind to the original absolute paths.
        # Keep the rule report usable and let a new review replace the old data.
        summary['aiDetectionPathMismatch'] = True
        return report
    summary['aiDetectionReviewId'] = value['reviewId']
    expected = {row['id']: row for row in segments}
    local = [(row['line'], row['endLine']) for row in report['findings'] if row.get('severity') != 'info']
    added, seen = [], set()
    for segment in value['segments']:
        current = expected.get(segment['id'])
        if (current is None or any(segment[key] != current[key] for key in ('file', 'sourceHash'))
                or segment['endLine'] - segment['line'] != current['endLine'] - current['line']):
            continue
        line_shift = current['line'] - segment['line']
        rows, valid = [], True
        for entry in segment['findings']:
            # Verify an exact visible quote at the declared location. Never
            # expand one quote into other occurrences with different contexts.
            found = []
            for match in find_matches(body, document.text, entry['anchor']):
                if re.sub(r'\s+', ' ', match[0]).strip() != re.sub(r'\s+', ' ', entry['anchor']).strip():
                    continue
                line = body.count('\n', 0, match.start()) + 1
                end = body.count('\n', 0, match.end() - 1) + 1
                if (document.location(line) == (segment['file'], entry['line'] + line_shift)
                        and document.location(end)[0] == segment['file']
                        and document.location(end)[1] <= current['endLine']):
                    found.append((match, line, end))
            if len(found) != 1:
                valid = False
                summary['aiDetectionRejected'] += 1
                continue
            match, line, end = found[0]
            key = (line, entry['anchor'], entry['kind'])
            # Mathematical statements often share a line. A local alias hint
            # must not hide an independent dimension or definition finding.
            # A dense sentence on the same line is independent of choppy neighbors.
            covered = entry['kind'] != 'choppy-sentences' and any(
                not (last < line or end < first) for first, last in local) if not mathematical else any(
                row['kind'] == {'unnecessary-alias': 'convenience-alias',
                                'equation-numbering': 'redundant-notag'}.get(entry['kind'])
                and row['line'] <= end and line <= row['endLine']
                and (row.get('token', '') in entry['anchor'] or entry['anchor'] in row.get('token', ''))
                for row in report['findings'])
            if key in seen or covered:
                continue
            seen.add(key)
            quote = re.sub(r'\s+', ' ', match[0]).strip()
            rows.append({'kind': 'ai-' + entry['kind'], 'line': line, 'endLine': end,
                         'severity': 'review', 'token': quote, 'text': quote,
                         'message': entry['reason'], 'suggestion': entry['suggestion'],
                         'flags': ['ai-detection'], 'metrics': {'origin': 'ai-detection',
                         'segment': segment['id'], 'cjk': len(re.findall(r'[\u3400-\u9fff]', quote)),
                         'words': len(re.findall(r"[A-Za-z]+(?:[-'][A-Za-z]+)*", quote))}})
        if valid:
            added.extend(rows)
            summary['aiDetectionCoverage'].append({'id': segment['id'], 'reviewId': segment['reviewId'],
                                                   'count': len(segment['findings']), 'sourceHash': current['sourceHash']})
    report['findings'].extend(added)
    report['candidateCount'] += len(added)
    summary['aiDetectionCandidates'] = len(added)
    covered = {row['id'] for row in summary['aiDetectionCoverage']}
    summary['aiDetectionUncovered'] = [row['id'] for row in segments if row['id'] not in covered]
    return report
