"""Inspect caption wrappers statically; never execute TeX or user code."""
from __future__ import annotations

from pathlib import Path
import re

from audit_source import blank

COMMAND = re.compile(r'\\([A-Za-z@]+)\*?')
DEFINITION = re.compile(
    r'\\(newcommand|renewcommand|providecommand|DeclareRobustCommand|'
    r'NewDocumentCommand|RenewDocumentCommand|ProvideDocumentCommand|DeclareDocumentCommand|def)\*?\s*')
RESOURCE = re.compile(
    r'\\(documentclass|LoadClass|usepackage|RequirePackage|input)\s*(?:\[[^\]]*\]\s*)?\{([^{}]+)\}')
TERMINAL = re.compile(r'\\(captionof|bicaption|caption)\*?(?![A-Za-z@])')
GRAPHIC = re.compile(r'\\(?:includegraphics|pgfimage)\*?(?![A-Za-z@])')


def comments_and_code(text: str) -> str:
    text = re.sub(r'(?m)(?<!\\)((?:\\\\)*)%[^\n]*', lambda m: m[1] + blank(m[0][len(m[1]):]), text)
    text = re.sub(r'\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment)\}.*?\\end\{\1\}',
                  lambda m: blank(m[0]), text, flags=re.S)
    return re.sub(r'\\verb\*?([^\w\s]).*?\1', lambda m: blank(m[0]), text)


def group(text: str, start: int, opening: str = '{') -> tuple[str, int] | None:
    while start < len(text) and text[start].isspace():
        start += 1
    if start >= len(text) or text[start] != opening:
        return None
    closing = '}' if opening == '{' else ']'
    depth, cursor = 1, start + 1
    while cursor < len(text):
        if text[cursor] == '\\':
            cursor += 2
            continue
        if text[cursor] == opening:
            depth += 1
        elif text[cursor] == closing:
            depth -= 1
            if depth == 0:
                return text[start + 1:cursor], cursor + 1
        cursor += 1
    return None


def signature(spec: str) -> list[tuple[str, str]] | None:
    """The common xparse m/o/O/s forms; unsupported signatures stay unresolved."""
    arguments, cursor = [], 0
    while cursor < len(spec):
        kind = spec[cursor]
        cursor += 1
        if kind.isspace() or kind == '+':
            continue
        if kind in 'mos':
            arguments.append((kind, ''))
        elif kind == 'O':
            default = group(spec, cursor)
            if default is None:
                return None
            value, cursor = default
            arguments.append(('o', value))
        else:
            return None
    return arguments


def definitions(text: str) -> tuple[dict, list[tuple[int, int]]]:
    macros, spans, cursor = {}, [], 0
    while match := DEFINITION.search(text, cursor):
        cursor = match.end()
        name_group = group(text, cursor)
        if name_group:
            name, cursor = name_group
        else:
            command = COMMAND.match(text, cursor)
            if command is None:
                continue
            name, cursor = command[0], command.end()
        if not re.fullmatch(r'\\[A-Za-z@]+', name.strip()):
            continue
        arguments = []
        if 'DocumentCommand' in match[1]:
            spec = group(text, cursor)
            if spec is None:
                continue
            value, cursor = spec
            arguments = signature(value)
        elif match[1] == 'def':
            parameters = re.match(r'\s*((?:#[1-9]\s*)*)', text[cursor:])
            cursor += parameters.end()
            arguments = [('m', '') for _ in re.findall(r'#[1-9]', parameters[1])]
        else:
            count = group(text, cursor, '[')
            if count:
                value, cursor = count
                if not value.strip().isdigit() or int(value) > 9:
                    continue
                arguments = [('m', '')] * int(value)
                default = group(text, cursor, '[')
                if default and arguments:
                    value, cursor = default
                    arguments[0] = ('o', value)
        body = group(text, cursor)
        if body is None:
            continue
        value, cursor = body
        spans.append((match.start(), cursor))
        if arguments is not None:
            key = name.strip()[1:]
            if match[1] not in {'providecommand', 'ProvideDocumentCommand'} or key not in macros:
                macros[key] = (arguments, value)
    return macros, spans


def mask_definitions(text: str) -> str:
    _, spans = definitions(text)
    for start, end in reversed(spans):
        text = text[:start] + blank(text[start:end]) + text[end:]
    return text


def load_macros(source: str, path: str) -> dict:
    """Read definitions from explicitly named local class/style/TeX files only."""
    root = Path(path).resolve().parent
    seen, macros = set(), {}
    total_bytes = 0

    def visit(text: str, directory: Path, depth: int):
        nonlocal total_bytes
        if depth > 8:
            return
        text = comments_and_code(text)
        for match in RESOURCE.finditer(text):
            extension = '.cls' if match[1] in {'documentclass', 'LoadClass'} else '.tex' if match[1] == 'input' else '.sty'
            for name in match[2].split(','):
                name = name.strip()
                if not name or re.search(r'[\\#{}]', name):
                    continue
                target = directory / name
                if not target.suffix:
                    target = target.with_suffix(extension)
                target = target.resolve()
                if target in seen or len(seen) >= 32 or target.suffix not in {'.cls', '.sty', '.tex'}:
                    continue
                seen.add(target)
                try:
                    size = target.stat().st_size
                    if size > 2 * 1024 * 1024 or total_bytes + size > 8 * 1024 * 1024:
                        continue
                    total_bytes += size
                    visit(target.read_text(encoding='utf-8-sig'), target.parent, depth + 1)
                except (OSError, UnicodeError):
                    continue
        macros.update(definitions(text)[0])

    visit(source, root, 0)
    return macros


class CaptionResolver:
    def __init__(self, source: str, path: str):
        self.macros = load_macros(source, path)
        self.structural = {'caption', 'captionof', 'bicaption', 'includegraphics', 'pgfimage'}
        for _ in range(16):
            added = {name for name, (_, body) in self.macros.items()
                     if any(match[1] in self.structural for match in COMMAND.finditer(body))}
            if added <= self.structural:
                break
            self.structural.update(added)

    def expand(self, text: str, active: tuple[str, ...] = ()) -> str:
        if len(active) >= 16 or len(text) > 256 * 1024:
            return text
        pieces, cursor = [], 0
        while match := COMMAND.search(text, cursor):
            pieces.append(text[cursor:match.start()])
            name, end = match[1], match.end()
            if name not in self.macros or name not in self.structural or name in active:
                pieces.append(match[0])
                cursor = end
                continue
            arguments, body = self.macros[name]
            values = {}
            for number, (kind, default) in enumerate(arguments, 1):
                if kind == 's':
                    values[str(number)] = '*' if match[0].endswith('*') else ''
                    continue
                value = group(text, end, '[' if kind == 'o' else '{')
                if value:
                    values[str(number)], end = value
                elif kind == 'o':
                    values[str(number)] = default
                else:
                    break
            else:
                size = len(body) + sum(len(value) * body.count('#' + key) for key, value in values.items())
                if size > 256 * 1024:
                    pieces.append(text[match.start():end])
                    cursor = end
                    continue
                expanded = re.sub(r'#([1-9])', lambda m: values.get(m[1], m[0]), body)
                pieces.append(self.expand(expanded, (*active, name)))
                cursor = end
                continue
            pieces.append(match[0])
            cursor = match.end()
        pieces.append(text[cursor:])
        return ''.join(pieces)

    def inspect(self, text: str, kind: str) -> dict:
        expanded = mask_definitions(self.expand(mask_definitions(text)))
        caption = None
        for match in TERMINAL.finditer(expanded):
            cursor = match.end()
            if match[1] == 'captionof':
                target = group(expanded, cursor)
                if target is None or target[0].strip() != kind:
                    continue
                _, cursor = target
            short = group(expanded, cursor, '[')
            if short:
                _, cursor = short
            title = group(expanded, cursor)
            if title is None:
                continue
            caption, cursor = title
            if match[1] == 'bicaption':
                short = group(expanded, cursor, '[')
                if short:
                    _, cursor = short
                second = group(expanded, cursor)
                if second:
                    caption += ' ' + second[0]
            break
        plain = re.sub(r'\\[A-Za-z@]+\*?|\\.', ' ', caption or '')
        plain = re.sub(r'\s+', ' ', plain.replace('{', ' ').replace('}', ' ')).strip()
        return {'caption': caption is not None, 'text': plain, 'graphic': bool(GRAPHIC.search(expanded))}
