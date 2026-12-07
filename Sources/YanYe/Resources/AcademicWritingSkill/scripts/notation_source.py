"""Keep literal prose and mathematics, excluding non-document source material.

Unlike prose_source, this view preserves TeX commands and braces in formulas.
Every mask preserves offsets so formula evidence maps to its original location.
It does not expand or execute custom macros.
"""
import re

from audit_project import directive_text
from audit_source import argument_end, arguments_end, blank, is_latex


MATH = re.compile(
    r'\\begin\{(?P<env>equation\*?|align\*?|alignat\*?|flalign\*?|gather\*?|multline\*?|'
    r'displaymath|math|eqnarray\*?)\}.*?\\end\{(?P=env)\}'
    r'|\\\[.*?\\\]|\\\(.*?\\\)'
    r'|(?<!\\)\$\$.*?(?<!\\)\$\$'
    r'|(?<!\\)\$(?:\\.|[^$])*?(?<!\\)\$', re.S)


def notation_source(raw, path=''):
    latex = is_latex(raw, path)
    text = directive_text(raw, latex=latex)
    for pattern in (r'<!--.*?-->',
                    r'\\begin\{(thebibliography|filecontents\*?|tikzpicture|axis)\}.*?\\end\{\1\}'):
        text = re.sub(pattern, lambda m: blank(m[0]), text, flags=re.S)
    if latex:
        start = re.search(r'\\begin\s*\{document\}', text)
        if start:
            text = blank(text[:start.end()]) + text[start.end():]
        end = re.search(r'\\end\s*\{document\}', text)
        if end:
            text = text[:end.start()] + blank(text[end.start():])
    for match in reversed(list(re.finditer(r'\\(?:def|gdef|edef|xdef)\s*\\[A-Za-z@]+[^{}\n]*\{', text))):
        end = argument_end(text, match.end() - 1)
        text = text[:match.start()] + blank(text[match.start():end]) + text[end:]
    text = re.sub(r'\\let\s*\\[A-Za-z@]+\s*=?\s*\\[A-Za-z@]+', lambda m: blank(m[0]), text)
    # Retain math, formatting, captions, tables and algorithm statements.
    # Paths, reference keys and macro definitions are not symbol evidence.
    metadata = re.compile(
        r'\\(?:label|(?:[A-Za-z]*cite[A-Za-z]*)|ref|eqref|pageref|autoref|nameref|'
        r'cref|Cref|vref|crefrange|Crefrange|input|include|includegraphics|includepdf|'
        r'bibliography|bibliographystyle|addbibresource|url|path|nolinkurl|'
        r'DeclareMathOperator|newenvironment|renewenvironment|newtheorem)\*?(?![A-Za-z@])')
    for match in reversed(list(metadata.finditer(text))):
        end = arguments_end(text, match.end())
        text = text[:match.start()] + blank(text[match.start():end]) + text[end:]
    # A link label remains reviewable; its URL does not.
    for match in reversed(list(re.finditer(r'\\(?:href|hyperref)\b\s*', text))):
        start = match.end()
        if start < len(text) and text[start] in '{[':
            end = argument_end(text, start)
            text = text[:match.start()] + blank(text[match.start():end]) + text[end:]
    text = re.sub(r'\[([^]\n]*)\]\([^)]*\)',
                  lambda m: ' ' + m[1] + blank(m[0][len(m[1]) + 1:]), text)
    return re.sub(r'https?://[^\s{}<>]+', lambda m: blank(m[0]), text)


def notation_matches(text, raw, anchor):
    """Verify literal math evidence, including braces, case and commands."""
    normalize = lambda value: re.sub(r'\s+', ' ', value).strip()
    pattern = re.compile(r'\s+'.join(re.escape(part) for part in anchor.split()))
    for match in pattern.finditer(text):
        if normalize(raw[match.start():match.end()]) == normalize(anchor):
            yield match
