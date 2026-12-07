"""Preview and apply moves of source-bound AI results for one manuscript."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from hashlib import sha256
from importlib import import_module
import json
import os
from pathlib import Path
import stat
import sys
from tempfile import NamedTemporaryFile

from ai_detection import KINDS, detection_segments, validate
from audit_project import load_project
from audit_source import bind_glossary_states
from journal_guidelines import journal_source_hash, read_guideline


SHARED_RESULTS = {
    '.academic-writing-plain.json': ('phrases', 'check-plain-language', 'validate_phrase_review'),
    '.academic-writing-paragraph.json': ('paragraphs', 'check-paragraph-structure', 'validate_paragraph_review'),
    '.academic-writing-review.json': ('terms', 'check-terminology-consistency', 'validate_glossary'),
}
JOURNAL = 'journal-guidelines'


@dataclass
class ResultFile:
    path: Path
    data: bytes
    mode: int
    value: dict


@dataclass
class Replacement:
    origin: ResultFile
    target: Path
    data: bytes
    limit: int


def result_path(main, check):
    name = check if check in SHARED_RESULTS else f'.academic-writing-{main.name}-{check}-ai.json'
    return main.parent / name


def result_limit(check):
    if check in KINDS:
        return 4_000_000
    return 2_000_000 if check in (JOURNAL, '.academic-writing-review.json') else 1_000_000


def read_regular(path, limit):
    # An old result can have been replaced with a link or a special file.
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f'Invalid result file: {path.name}')
    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_BINARY', 0)
    with os.fdopen(os.open(path, flags), 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            raise ValueError(f'Invalid result file: {path.name}')
        data = stream.read(limit + 1)
        if len(data) > limit:
            raise ValueError(f'Result file exceeds its size limit: {path.name}')
        return data, stat.S_IMODE(info.st_mode) & 0o777


def read_result(path, check):
    try:
        data, mode = read_regular(path, result_limit(check))
        value = json.loads(data.decode('utf-8-sig'))
        if check in SHARED_RESULTS:
            field, module, validator = SHARED_RESULTS[check]
            if not isinstance(value, dict) or 'segments' not in value:
                return None
            validate_shared = getattr(import_module(module), validator)
            if field == 'terms':
                validate_shared(value, review=True)
            else:
                validate_shared(value)
        elif check == JOURNAL:
            if (not isinstance(value, dict) or set(value) != {
                    'path', 'reviewId', 'sourceHash', 'readFiles', 'guidelineRead', 'rules', 'findings'}
                    or not isinstance(value['path'], str) or not isinstance(value['readFiles'], list)
                    or not all(isinstance(file, str) for file in value['readFiles'])
                    or not isinstance(value['findings'], list)
                    or not all(isinstance(row, dict) and isinstance(row.get('file'), str) for row in value['findings'])):
                return None
        else:
            validate(value, check)
        return ResultFile(path, data, mode, value)
    except (OSError, ValueError, TypeError):
        return None


def previous_paths(current, results, recent):
    recorded = [item.value.get('path') for item in results.values() if item is not None]
    suffixes = {'.tex'} if current.suffix.lower() == '.tex' else {'.md', '.markdown'}
    previous = []
    for path in [*recorded, *recent]:
        if not isinstance(path, str) or not os.path.isabs(path) or '\0' in path:
            continue
        old = Path(os.path.normpath(path))
        if old != current and old.suffix.lower() in suffixes and old not in previous and not os.path.lexists(old):
            previous.append(old)
    return previous


def old_path_mapper(current, previous):
    def map_path(value):
        path = Path(value)
        if path == current:
            return str(previous)
        if path.is_relative_to(current.parent):
            return str(previous.parent / path.relative_to(current.parent))
        return value
    return map_path


def map_states(states, map_path):
    return [{**state, 'path': map_path(state['path'])} for state in states]


def segment_pairs(document, map_path, check, glossary_states):
    if check == 'mathematical-notation':
        before, _ = detection_segments(document, check, path_mapper=map_path)
        after, _ = detection_segments(document, check)
    else:
        before, after = document.review_segments(path_mapper=map_path), document.review_segments()
        if check == '.academic-writing-review.json':
            before = bind_glossary_states(before, map_states(glossary_states, map_path))
            after = bind_glossary_states(after, glossary_states)
    return {(old['id'], old['sourceHash']): (old, new) for old, new in zip(before, after, strict=True)}


def rebind_segments(value, check, pairs):
    ids = {row['id'] for row in value['segments']}
    remapped, segments = {}, []
    for row in value['segments']:
        pair = pairs.get((row['id'], row.get('sourceHash')))
        if pair:
            old, new = pair
            # Leave conflicting entries and unverified records with their old
            # identifiers so the checker can still treat them as stale.
            if new['id'] not in ids:
                if check in KINDS:
                    if row['file'] != old['file'] or row['endLine'] - row['line'] != old['endLine'] - old['line']:
                        segments.append(row)
                        continue
                    shift = new['line'] - row['line']
                    row = {**row, 'file': new['file'], 'line': new['line'], 'endLine': new['endLine'],
                           'findings': [{**entry, 'line': entry['line'] + shift} for entry in row['findings']]}
                remapped[old['id']] = new['id']
                row = {**row, 'id': new['id'], 'sourceHash': new['sourceHash']}
        segments.append(row)
    value = {**value, 'segments': segments}
    if check in SHARED_RESULTS:
        field = SHARED_RESULTS[check][0]
        value[field] = [{**row, 'segment': remapped[row['segment']]} if row.get('segment') in remapped else row
                        for row in value[field]]
    return value, len(remapped)


def journal_result(value, document, map_path, states, article_type):
    value = {**value, 'path': str(document.path)}
    if not states or value['sourceHash'] != journal_source_hash(map_states(states, map_path), article_type):
        return value, 0
    paths = {map_path(file): file for file in document.files}
    if set(paths) != set(value['readFiles']) or any(row['file'] not in paths for row in value['findings']):
        return value, 0
    return {**value, 'sourceHash': journal_source_hash(states, article_type), 'readFiles': document.files,
            'findings': [{**row, 'file': paths[row['file']]} for row in value['findings']]}, 1


def dependency_states(document, args):
    check = import_module('check-terminology-consistency')
    project = document.path.parent / '.academic-writing-terms.json'
    libraries = ([] if args.skip_project_glossary or not project.exists() else [str(project)]) + args.linked_glossary
    try:
        glossaries = [check.load_vocabulary(path)[1] for path in dict.fromkeys(libraries)]
    except (OSError, ValueError):
        glossaries = None
    journal = []
    if args.guideline:
        try:
            _, _, states = read_guideline(args.guideline)
            journal = [*document.sources, *states]
            if args.profile:
                profile = Path(args.profile)
                journal.append({'path': str(profile), 'hash': sha256(profile.read_bytes()).hexdigest()})
        except (OSError, ValueError, KeyError, TypeError):
            journal = []
    return glossaries, journal


def make_plan(current, args):
    checks = [*KINDS, *SHARED_RESULTS, JOURNAL]
    targets = {check: result_path(current, check) for check in checks}
    local = {check: read_result(path, check) for check, path in targets.items()}
    previous = previous_paths(current, local, args.previous)
    if not previous:
        return None, []
    document = load_project(current)
    glossaries, journal = dependency_states(document, args)
    for old in previous:
        map_path = old_path_mapper(current, old)
        verified, conflicts, colocated = 0, 0, False
        replacements = []
        pairs_by_check = {}
        for check, target in targets.items():
            existing = local[check]
            origin = existing if os.path.lexists(target) else read_result(result_path(old, check), check)
            if origin is None or (check not in SHARED_RESULTS and origin.value['path'] != str(old)):
                if os.path.lexists(target) and target != result_path(old, check) and os.path.lexists(result_path(old, check)):
                    conflicts += 1
                continue
            if check == JOURNAL:
                value, count = journal_result(origin.value, document, map_path, journal, args.article_type)
            else:
                basis = check if check in ('mathematical-notation', '.academic-writing-review.json') else 'prose'
                if basis not in pairs_by_check:
                    pairs_by_check[basis] = {} if basis == '.academic-writing-review.json' and glossaries is None else segment_pairs(
                        document, map_path, basis, glossaries)
                value, count = rebind_segments(origin.value, check, pairs_by_check[basis])
                if check in SHARED_RESULTS and not count:
                    continue
                if check in KINDS:
                    value['path'] = str(current)
            data = json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(',', ':')).encode()
            limit = result_limit(check)
            if len(data) > limit:
                continue
            verified += count
            colocated |= origin.path == target and check not in SHARED_RESULTS
            replacements.append(Replacement(origin, target, data, limit))
        if replacements and (verified or colocated):
            token_inputs = [[str(row.origin.path), str(row.target), row.origin.mode,
                             sha256(row.origin.data).hexdigest(), sha256(row.data).hexdigest()] for row in replacements]
            token = sha256(json.dumps([str(old), str(current), token_inputs]).encode()).hexdigest()
            return {'previous': str(old), 'path': str(current), 'count': len(replacements),
                    'conflicts': conflicts, 'token': token}, replacements
    return None, []


def apply_replacement(row, previous):
    original = row.origin
    stream = NamedTemporaryFile(dir=row.target.parent, prefix='.writing-studio-review-', delete=False)
    temporary = Path(stream.name)
    try:
        with stream:
            stream.write(row.data)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, original.mode)
        if os.path.lexists(previous) or read_regular(original.path, row.limit)[0] != original.data:
            raise ValueError('The original path or result changed during migration')
        if original.path == row.target:
            os.replace(temporary, row.target)
        else:
            # Publish with exclusive creation even across volumes. Only
            # remove the old result after its new copy is fully written.
            os.link(temporary, row.target)
            if os.path.lexists(previous) or read_regular(original.path, row.limit)[0] != original.data:
                return False
            original.path.unlink()
    finally:
        temporary.unlink(missing_ok=True)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--previous', action='append', default=[])
    parser.add_argument('--confirm')
    parser.add_argument('--skip-project-glossary', action='store_true')
    parser.add_argument('--linked-glossary', action='append', default=[])
    parser.add_argument('--guideline', default='')
    parser.add_argument('--article-type', default='')
    parser.add_argument('--profile', default='')
    args = parser.parse_args()
    try:
        plan, replacements = make_plan(Path(args.file), args)
        if not args.confirm:
            print(json.dumps({'plan': plan}))
            return 0
        if not plan or args.confirm != plan['token']:
            print(json.dumps({'changed': True, 'plan': plan}))
            return 0
        completed, failed = 0, []
        for row in replacements:
            try:
                if apply_replacement(row, Path(plan['previous'])):
                    completed += 1
                else:
                    failed.append(row.target.name)
            except (OSError, ValueError):
                failed.append(row.target.name)
        print(json.dumps({'completed': completed, 'failed': failed}))
        return 0
    except (OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
