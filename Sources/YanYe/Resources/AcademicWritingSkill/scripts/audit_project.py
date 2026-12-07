"""Bounded, read-only expansion of literal TeX inputs with source locations.

No TeX, macros or conditional branches are executed. Unsupported input is an
error, rather than a successful audit of an incomplete document.
"""
from __future__ import annotations

from bisect import bisect_right
from hashlib import sha256
from pathlib import Path
import re

from audit_source import argument_end, arguments_end, blank, heading_spans, is_latex, visible_text


INPUT = re.compile(r'\\(input|include)\b\s*(?:\{([^{}]*)\}|([^\s%{}]+))')
RESOURCE = re.compile(r'(\\(?:bibliography|addbibresource)\s*(?:\[[^\]]*\]\s*)?\{)([^{}]+)(\})')

# One review segment is meant to fit a single model turn's attention comfortably.
SEGMENT_CHARS = 4000
SEGMENT_LIMIT = 500


def directive_text(raw, latex=True):
    text = re.sub(r'(?m)(?<!\\)((?:\\\\)*)%[^\n]*',
                  lambda m: m[1] + blank(m[0][len(m[1]):]), raw) if latex else raw
    text = re.sub(r'\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment|filecontents\*?)\}.*?\\end\{\1\}'
                  r'|```.*?```|~~~.*?~~~|`[^`\n]*`|\\verb\*?([^\w\s]).*?\2',
                  lambda m: blank(m[0]), text, flags=re.S)
    for match in list(re.finditer(r'\\(?:newcommand|renewcommand|providecommand|NewDocumentCommand|RenewDocumentCommand)\*?\s*', text)):
        end = match.end()
        if end < len(text) and text[end] == '\\':
            name = re.match(r'\\[A-Za-z@]+', text[end:])
            if name:
                end += len(name[0])
        end = arguments_end(text, end)
        text = text[:match.start()] + blank(text[match.start():end]) + text[end:]
    return text


class ProjectSource:
    def __init__(self, path):
        self.path = Path(path).absolute()
        self.parts, self.spans, self.files, self.sources = [], [], [], []
        self.size, self.length = 0, 0
        self.root = self.path.parent
        self._read(self.path, ())
        self.text = ''.join(self.parts)
        self.starts = [0] + [m.end() for m in re.finditer('\n', self.text)]
        self.span_starts = [span[0] for span in self.spans]

    def _append(self, text, path, line):
        if not text:
            return
        self.spans.append((self.length, path, line, text))
        self.parts.append(text)
        self.length += len(text)

    def _target(self, value, path, suffix):
        if not value or re.search(r'[\\#$\n\r{}]', value):
            raise ValueError(f'Cannot resolve dynamic TeX path in {path}: {value}')
        target = self.root / value
        if not target.suffix:
            target = target.with_suffix(suffix)
        if not target.exists():
            target = path.parent / value
            if not target.suffix:
                target = target.with_suffix(suffix)
        if target.suffix.lower() != suffix:
            raise ValueError(f'Only {suffix} sources are supported: {target}')
        return target.absolute()

    def _read(self, path, stack):
        if path.resolve() in stack:
            raise ValueError(f'Cyclic TeX include: {path}')
        if len(stack) >= 40:
            raise ValueError('TeX include nesting exceeds 40 files')
        if not path.exists():
            raise FileNotFoundError(f'Source not found: {path}')
        if not path.is_file() or path.stat().st_size > 2_000_000:
            raise ValueError(f'Source must be a regular file no larger than 2 MB: {path}')
        data = path.read_bytes()
        if len(data) > 2_000_000:
            raise ValueError(f'Source exceeds 2 MB: {path}')
        raw = data.decode('utf-8-sig')
        self.sources.append({'path': str(path), 'hash': sha256(data).hexdigest()})
        self.size += len(data)
        if self.size > 10_000_000:
            raise ValueError('Expanded source exceeds 10 MB')
        if str(path) not in self.files:
            self.files.append(str(path))
        if path.suffix.lower() != '.tex':
            self._append(raw, path, 1)
            return
        visible = directive_text(raw)
        end = re.search(r'\\end\s*\{document\}', visible)
        if end:
            raw, visible = raw[:end.end()], visible[:end.end()]
        directives = list(re.finditer(r'\\(?:input|include)\b', visible))
        matches = list(INPUT.finditer(visible))
        if {match.start() for match in directives} != {match.start() for match in matches}:
            raise ValueError(f'Cannot resolve malformed or dynamic TeX input: {path}')
        # Macro/conditional input selection cannot be inferred without TeX.
        if directives and re.search(r'\\(?:if[A-Za-z@]*|else|fi|includeonly)\b', visible):
            raise ValueError(f'Conditional inputs/includeonly require an explicitly expanded source: {path}')
        cursor = 0
        for match in matches:
            self._piece(raw[cursor:match.start()], path, raw.count('\n', 0, cursor) + 1)
            target = self._target((match[2] if match[2] is not None else match[3]).strip(), path, '.tex')
            if self.parts and not self.parts[-1].endswith('\n'):
                self._append('\n', path, raw.count('\n', 0, match.start()) + 1)
            self._read(target, (*stack, path.resolve()))
            if self.parts and not self.parts[-1].endswith('\n') and not raw[match.end():].startswith('\n'):
                self._append('\n', path, raw.count('\n', 0, match.end()) + 1)
            cursor = match.end()
        self._piece(raw[cursor:], path, raw.count('\n', 0, cursor) + 1)

    def _piece(self, raw, path, line):
        # Resolve resources from the master directory, falling back to the
        # declaring chapter, before their source file is flattened.
        visible = directive_text(raw)
        for match in reversed(list(RESOURCE.finditer(visible))):
            values = [str(self._target(v.strip(), path, '.bib')) for v in match[2].split(',')]
            raw = raw[:match.start(2)] + ','.join(values) + raw[match.end(2):]
        self._append(raw, path, line)

    def location(self, line, token=''):
        if not isinstance(line, int) or not 0 < line <= len(self.starts):
            return None
        start = self.starts[line - 1]
        end = self.starts[line] if line < len(self.starts) else len(self.text)
        snippet = self.text[start:end]
        offset = snippet.find(token) if token else -1
        if offset < 0:
            offset = len(snippet) - len(snippet.lstrip())
        position = min(start + offset, max(0, len(self.text) - 1))
        return self.position_location(position)

    def position_location(self, position):
        if not self.spans:
            return None
        begin, path, original_line, text = self.spans[max(0, bisect_right(self.span_starts, position) - 1)]
        return str(path), original_line + text.count('\n', 0, position - begin)

    def map_report(self, report):
        # Keep direct audit(raw, path) useful for in-memory callers; CLI callers
        # explicitly opt into project loading and source mapping here.
        for row in [*report.get('findings', []), *report.get('reference', [])]:
            for key, file_key in [('line', 'file'), ('endLine', 'endFile'),
                                  ('relatedLine', 'relatedFile'), ('relatedEndLine', 'relatedEndFile')]:
                loc = self.location(row.get(key), row.get('token', '') if key == 'line' else '')
                if loc:
                    row[file_key], row[key] = loc
            metrics = row.get('metrics', {})
            for key in ('firstUsageLine', 'firstUseLine', 'definitionLine', 'bodyLine', 'firstLine'):
                loc = self.location(metrics.get(key))
                if loc:
                    metrics[key[:-4] + 'File'], metrics[key] = loc
            for form in metrics.get('forms', []):
                loc = self.location(form.get('line'), form.get('form', ''))
                if loc:
                    form['file'], form['line'] = loc
                for occurrence in form.get('occurrences', []):
                    for key, file_key in [('line', 'file'), ('endLine', 'endFile')]:
                        loc = self.location(occurrence.get(key), form.get('form', '') if key == 'line' else '')
                        if loc:
                            occurrence[file_key], occurrence[key] = loc
            reexpanded = metrics.get('reexpansionLines')
            if isinstance(reexpanded, list) and reexpanded:
                mapped = []
                for line in reexpanded:
                    loc = self.location(line, metrics.get('definitionFull', ''))
                    if loc:
                        metrics.setdefault('reexpansionFile', loc[0])
                        mapped.append(loc[1])
                if mapped:
                    metrics['reexpansionLines'] = sorted(mapped)
            prior = metrics.get('priorFullFormLines')
            if isinstance(prior, list) and prior:
                mapped = []
                for line in prior:
                    loc = self.location(line, metrics.get('definitionFull', ''))
                    if loc:
                        metrics.setdefault('priorFullFormFile', loc[0])
                        mapped.append(loc[1])
                if mapped:
                    metrics['priorFullFormLines'] = sorted(mapped)
        report['scopeLimited'] = False
        report.setdefault('summary', {})['sourceFiles'] = self.files
        report['summary']['sourceStates'] = self.sources
        segments = {row['id']: row for row in report['summary'].get('reviewSegments', [])}
        # A quoted phrase may also occur in another chapter. A saved local
        # judgment must never spill into an unreviewed occurrence there.
        if segments:
            def in_review_scope(row):
                key = row.get('metrics', {}).get('segment')
                if row.get('metrics', {}).get('origin') != 'ai-review' or not key:
                    return True
                segment = segments.get(key)
                return bool(segment and row.get('file', str(self.path)) == segment['file']
                            and segment['line'] <= row['line'] <= row.get('endLine', row['line']) <= segment['endLine'])
            report['findings'] = [row for row in report['findings'] if in_review_scope(row)]
            report['candidateCount'] = sum(row.get('severity') != 'info' for row in report['findings'])
            summary = report['summary']
            for field in ('aiPhrases', 'aiParagraphs'):
                if field in summary:
                    summary[field] = sum(row.get('metrics', {}).get('origin') == 'ai-review' for row in report['findings'])
            if 'byKind' in summary:
                summary['byKind'] = {kind: sum(row['kind'] == kind for row in report['findings'])
                                     for kind in {row['kind'] for row in report['findings']}}
            if 'flatRuns' in summary:
                summary['flatRuns'] = sum(row['kind'] == 'flat-run' for row in report['findings'])
        return report

    def location_report(self, report):
        if len(self.files) < 2:
            return ''
        rows = [f"[SOURCE] {row.get('file', self.path)}:{row.get('line', 0)} {row.get('kind', '')} {row.get('token', '')}"
                for row in [*report.get('findings', []), *report.get('reference', [])]]
        return '\n' + '\n'.join([f'Loaded {len(self.files)} source files; original locations:', *rows])

    def _pack_units(self, units, budget):
        """Greedily merge consecutive same-file units up to the char budget."""
        packed = []
        for unit in units:
            if packed and packed[-1]['path'] == unit['path'] \
                    and packed[-1]['end'] - packed[-1]['start'] + unit['end'] - unit['start'] <= budget:
                packed[-1]['end'] = unit['end']
            else:
                packed.append(unit)
        return packed

    def _split_oversized(self, units, budget):
        """Use content-defined paragraph boundaries, with a bounded fallback.

        A new paragraph may change its local chunk but later content anchors
        resynchronize, avoiding a cascade of repacked review ranges.
        """
        pieces = []
        for unit in units:
            if unit['end'] - unit['start'] <= budget * 1.5:
                pieces.append(unit)
                continue
            chunk = unit['start']
            paragraph_start = chunk
            for match in re.finditer(r'\n[ \t\r]*\n', self.text[unit['start']:unit['end']]):
                stop = unit['start'] + match.end()
                paragraph = self.text[paragraph_start:stop].strip()
                boundary = sha256(paragraph.encode()).digest()[0] % 4 == 0
                paragraph_start = stop
                if boundary or stop - chunk > budget:
                    pieces.append({'start': chunk, 'end': stop, 'title': unit['title'], 'path': unit['path']})
                    chunk = stop
            if chunk < unit['end']:
                pieces.append({'start': chunk, 'end': unit['end'], 'title': unit['title'], 'path': unit['path']})
        return pieces

    def review_segments(self, budget=SEGMENT_CHARS, limit=SEGMENT_LIMIT, review_text=None, path_mapper=None):
        """Heading-bounded, file-pure review segments for full-document AI turns.

        Boundaries fall on real chapter/section headings and on borders between
        flattened source files, so one segment never mixes files or splits a
        titled unit; oversized units split on blank lines. Each segment maps
        back to its original file and line range. Content identities survive
        insertions and line shifts. Small sections stay independent so changing
        one does not repack every later section into different review batches.
        """
        headings = heading_spans(self.text)
        units = []
        for begin, path, _, piece in self.spans:
            stops = [heading['start'] for heading in headings if begin <= heading['start'] < begin + len(piece)]
            starts = [begin, *stops]
            ends = [*stops, begin + len(piece)]
            titles = [next((heading['title'] for heading in headings if heading['start'] == start), '')
                      for start in starts]
            units.extend({'start': start, 'end': end, 'title': title, 'path': str(path)}
                         for start, end, title in zip(starts, ends, titles) if end > start)
        segments = []
        prose = review_text if review_text is not None else visible_text(self.text, is_latex(self.text, str(self.path)))
        main_path = str(self.path) if path_mapper is None else path_mapper(str(self.path))
        identities = {}
        for unit in self._split_oversized(units, budget):
            # Pure TeX scaffolding (document wrappers, include seams) carries no
            # reviewable prose; dropping it saves a model turn per fragment.
            if not re.search(r'\S', prose[unit['start']:unit['end']]):
                continue
            # At an include seam a blank line can resolve to the beginning of
            # the next file. Each unit already has exact flattened offsets.
            begin = self.position_location(unit['start'])
            finish = self.position_location(unit['end'] - 1)
            if begin is None or finish is None or begin[0] != unit['path'] or finish[0] != unit['path']:
                continue
            raw = self.text[unit['start']:unit['end']].strip()
            file_path = begin[0] if path_mapper is None else path_mapper(begin[0])
            identity = sha256((main_path + '\0' + file_path + '\0' + unit['title'] + '\0' + raw).encode()).hexdigest()
            identities[identity] = identities.get(identity, 0) + 1
            # Immediate same-file context matters to local judgments. Its hash
            # invalidates nearby coverage without invalidating remote chapters.
            span_start, _, _, span_text = self.spans[max(0, bisect_right(self.span_starts, unit['start']) - 1)]
            before = self.text[max(span_start, unit['start'] - 300):unit['start']].strip()
            after = self.text[unit['end']:min(span_start + len(span_text), unit['end'] + 300)].strip()
            ancestors = []
            for heading in headings:
                if heading['start'] > unit['start']:
                    break
                while ancestors and ancestors[-1]['level'] >= heading['level']:
                    ancestors.pop()
                ancestors.append(heading)
            heading_context = '\n'.join(f"{heading['level']}:{heading['title']}" for heading in ancestors)
            fingerprint = sha256((identity + '\0' + heading_context + '\0' + before + '\0' + after).encode()).hexdigest()
            segments.append({'id': f's-{identity}-{identities[identity]}', 'sourceHash': fingerprint,
                             'file': file_path, 'line': begin[1],
                             'endLine': finish[1], 'title': unit['title'],
                             'chars': unit['end'] - unit['start']})
            if len(segments) > limit:
                raise ValueError(f'Manuscript exceeds the review segment limit ({limit}); review smaller projects')
        return segments


def load_project(path):
    return ProjectSource(path)
