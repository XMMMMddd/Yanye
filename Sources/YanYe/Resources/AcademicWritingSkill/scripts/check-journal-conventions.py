#!/usr/bin/env python3
"""Check visible manuscript text, with journal-specific rules explicitly enabled.

Checks are textual-form checks only. Every finding is a review candidate, not
an automatic error: inspect it in context and either fix it or justify it, and
prefer the target journal's author guidelines over the defaults here.

Accepts UTF-8 text, LaTeX, Markdown, and DOCX files.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import zipfile
from pathlib import Path

DEFAULT_PROFILE = {
    "p_decimals": None,
    "rate_decimals": None,
    "heading_number_trailing_period": False,
    "punctuation_space": True,
    "abbreviation_parenthesis_space": False,
    "notation_variants": False,
    "quote_style_consistency": False,
    "figure_citations": False,
    "location_references": False,
    "citation_forms": False,
    "two_author_joiner": None,
}

TAGS = re.compile(r"<[^>]+>")
PARAGRAPH = re.compile(r"</w:p\s*>")
SENTENCE_TAIL = re.compile(r"[.。;；,，、:：!！?？]\s*$")


from audit_source import visible_text
from audit_project import load_project
from journal_guidelines import apply_review


def read_text(path: Path) -> str:
    if path.suffix.lower() == ".docx":
        return read_docx(path)
    try:
        return path.read_text(encoding="utf-8-sig")
    except OSError as exc:
        raise SystemExit(f"Cannot read {path}: {exc}") from exc


def read_docx(path: Path) -> str:
    try:
        with zipfile.ZipFile(path) as archive:
            xml = archive.read("word/document.xml").decode("utf-8", "replace")
    except (OSError, KeyError, zipfile.BadZipFile) as exc:
        raise SystemExit(f"Cannot read DOCX {path}: {exc}") from exc
    paragraphs = []
    for chunk in PARAGRAPH.split(xml):
        text = TAGS.sub("", chunk)
        text = (
            text.replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", '"')
            .replace("&apos;", "'")
        )
        if text.strip():
            paragraphs.append(text)
    return "\n".join(paragraphs)


def load_profile(path: str | None) -> dict:
    profile = dict(DEFAULT_PROFILE)
    if not path:
        return profile
    try:
        overrides = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SystemExit(f"Cannot read profile {path}: {exc}") from exc
    if not isinstance(overrides, dict):
        raise SystemExit('Journal profile must be a JSON object')
    unknown = set(overrides) - set(DEFAULT_PROFILE) - {'reporting_verb_threshold'}
    if unknown:
        raise SystemExit(f'Unknown profile fields: {", ".join(sorted(unknown))}')
    for key, value in overrides.items():
        if key in {'p_decimals', 'rate_decimals'}:
            if value is not None and (type(value) is not int or not 0 <= value <= 10):
                raise SystemExit(f'{key} must be null or an integer from 0 to 10')
        elif key == 'two_author_joiner':
            if value not in (None, 'and', '&'):
                raise SystemExit('two_author_joiner must be null, "and" or "&"')
        elif key != 'reporting_verb_threshold' and type(value) is not bool:
            raise SystemExit(f'{key} must be a boolean')
    profile.update(overrides)
    return profile


def check_headings(text: str, profile: dict) -> list[tuple[int, str]]:
    if not profile['heading_number_trailing_period']:
        return []
    findings: list[tuple[int, str]] = []
    for lineno, line in enumerate(text.splitlines(), 1):
        line = re.sub(r'^\s*#{1,6}\s+', '', line)
        separator = re.match(r"^\s*\d+(?:\.\d+)*\s*([、])\s*\S", line)
        if separator:
            findings.append((lineno, "heading number uses '、'; the configured profile requests '1.' / '1.1.'"))
            continue
        match = re.match(r"^\s*(\d+(?:\.\d+)*)\s+(\S.*)$", line)
        if not match:
            continue
        rest = match.group(2).rstrip()
        if SENTENCE_TAIL.search(rest) or len(rest) > 40:
            continue
        if re.search(r"\b(?:19|20)\d{2}\b|et al|doi|https?://", rest, re.IGNORECASE):
            continue
        findings.append((lineno, f"heading-like number '{match.group(1)}' lacks a trailing period"))
    return findings


def check_punctuation_space(text: str, profile: dict) -> list[tuple[int, str]]:
    if not profile.get("punctuation_space", True):
        return []
    findings: list[tuple[int, str]] = []
    for lineno, line in enumerate(text.splitlines(), 1):
        for match in re.finditer(r"[,;:](?=[A-Za-z0-9])", line):
            before = line[match.start() - 1] if match.start() else ""
            after = line[match.end()]
            if not re.match(r"[A-Za-z0-9)'’]", before):
                continue
            if before.isdigit() and after.isdigit():
                continue
            if before == ":" or line[match.end() : match.end() + 2] == "//":
                continue
            findings.append((lineno, f"no space after '{line[match.start()]}'"))
        if profile['abbreviation_parenthesis_space']:
            for match in re.finditer(r"[a-z]\((?=[A-Z][A-Za-z0-9]{0,5}\))", line):
                findings.append((lineno, "missing space before an abbreviation parenthesis (configured profile)"))
    return findings


def check_variants(text: str, profile: dict) -> list[tuple[int, str]]:
    groups = {
        "i.e./ie": (r"\bi\.e\.", r"\bie\b"),
        "e.g./eg": (r"\be\.g\.", r"\beg\b"),
        "vs/v.s.": (r"\bvs\.?", r"\bv\.s\."),
    }
    findings: list[tuple[int, str]] = []
    for name, patterns in (groups.items() if profile['notation_variants'] else []):
        hits = [(len(re.findall(p, text)), p) for p in patterns]
        hits = [(count, p) for count, p in hits if count]
        if len(hits) > 1:
            detail = ", ".join(f"{count}x" for count, _ in hits)
            findings.append((first_line(text, hits[0][1]), f"mixed '{name}' forms ({detail}); unify per journal style"))
    if profile['quote_style_consistency'] and '"' in text and ("\u201c" in text or "\u201d" in text):
        findings.append((first_line(text, '"'), "straight and curly double quotes are mixed; unify per journal style"))
    return findings


def check_decimals(text: str, profile: dict) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    target = profile.get("p_decimals")
    if target is not None:
        for match in re.finditer(r"\b[Pp](?:[\s-]*values?)?\s*=\s*(0?\.\d+)", text):
            decimals = len(match.group(1).split(".")[1])
            if decimals != target:
                findings.append((line_number(text, match.start()), f"'{match.group(0).strip()}' has {decimals} decimals; target {target}"))
    target = profile.get("rate_decimals")
    if target is not None:
        for match in re.finditer(r"\d+\.(\d+)\s*(?:%|percent|per cent)", text):
            decimals = len(match.group(1))
            if decimals != target:
                findings.append((line_number(text, match.start()), f"'{match.group(0).strip()}' has {decimals} decimals; target {target}"))
    return findings


def check_figures(text: str) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    captions: dict[str, int] = {}
    for lineno, line in enumerate(text.splitlines(), 1):
        match = re.match(r"^\s*(Figure|Fig\.?|Table)\s+(S?\d+)[.:]\s+", line, re.IGNORECASE)
        if match:
            label = f"{canonical_kind(match.group(1))} {match.group(2)}"
            captions.setdefault(label, lineno)
    counts: dict[str, int] = {}
    for match in re.finditer(r"\b(Figure|Fig\.?|Table)\s+(S?\d+)\b", text, re.IGNORECASE):
        label = f"{canonical_kind(match.group(1))} {match.group(2)}"
        counts[label] = counts.get(label, 0) + 1
    for label, lineno in captions.items():
        if counts.get(label, 0) <= 1:
            findings.append((lineno, f"caption '{label}' is never cited in the text"))
    return findings


def check_location_references(text: str) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    standard = re.compile(r"\bLines?\s+\d+(?:\s*[-–]\s*\d+)?\s+on\s+Pages?\s+\d+", re.IGNORECASE)
    for match in re.finditer(r"\bLines?\s+\d+", text, re.IGNORECASE):
        if not standard.match(text, match.start()):
            findings.append((line_number(text, match.start()), f"location reference '{match.group(0)}' should read 'Line XX on Page Y' (or 'Lines XX-XX on Page(s) Y')"))
    for match in re.finditer(r"\bPages?\s+\d+[^\n]{0,12}?\bLines?\b", text, re.IGNORECASE):
        findings.append((line_number(text, match.start()), "page precedes line; the convention is 'Line XX on Page Y'"))
    return findings


def check_citation_forms(text: str, profile: dict) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    with_comma = len(re.findall(r"\bet al\.,\s*\(?\d{4}", text))
    without_comma = len(re.findall(r"\bet al\.(?!,)\s*\(?\d{4}", text))
    if profile['citation_forms'] and with_comma and without_comma:
        findings.append((first_line(text, r"\bet al\."), "both 'et al., YYYY' and 'et al. YYYY' appear; unify per journal style"))
    joiner = profile['two_author_joiner']
    for match in re.finditer(r'\b[A-Z][a-z]+\s+(&|and)\s+[A-Z][a-z]+\s*,?\s*\(?(?:19|20)\d{2}\b', text):
        if joiner and match[1] != joiner:
            findings.append((line_number(text, match.start()), f"two-author citation uses '{match[1]}'; configured profile requests '{joiner}'"))
    return findings


def canonical_kind(raw: str) -> str:
    return "Figure" if raw.lower().startswith("fig") else "Table"


def line_number(text: str, position: int) -> int:
    return text.count("\n", 0, position) + 1


def first_line(text: str, pattern: str) -> int:
    match = re.search(pattern, text)
    return line_number(text, match.start()) if match else 1


CHECKS = (
    ('heading-numbering', check_headings, lambda p: p['heading_number_trailing_period']),
    ('punctuation-spacing', check_punctuation_space, lambda p: p['punctuation_space']),
    ('notation-variants', check_variants, lambda p: p['notation_variants'] or p['quote_style_consistency']),
    ('decimals', check_decimals, lambda p: p['p_decimals'] is not None or p['rate_decimals'] is not None),
    ('figure-citations', check_figures, lambda p: p['figure_citations']),
    ('location-references', check_location_references, lambda p: p['location_references']),
    ('citation-forms', check_citation_forms, lambda p: p['citation_forms'] or p['two_author_joiner'] is not None),
)


def audit(text: str, path: Path, profile: dict) -> tuple[list[dict], list[str]]:
    latex = path.suffix.lower() == '.tex' or bool(re.search(r'\\(?:begin\s*\{document\}|documentclass\b)', text))
    prose = visible_text(text, latex)
    lines = prose.splitlines()
    findings, checks, seen = [], [], set()
    for rule, check, enabled in CHECKS:
        if not enabled(profile) or (rule == 'figure-citations' and latex):
            continue
        checks.append(rule)
        for lineno, message in (check(prose, profile) if check.__code__.co_argcount == 2 else check(prose)):
            key = (lineno, rule, message)
            if key in seen:
                continue
            seen.add(key)
            snippet = re.sub(r'\s+', ' ', lines[lineno - 1]).strip()[:220] if lineno <= len(lines) else ''
            findings.append({'file': str(path), 'line': lineno, 'rule': rule, 'message': message, 'snippet': snippet})
    findings.sort(key=lambda item: (item['line'], item['rule'], item['message']))
    return findings, checks


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("files", nargs="+", type=Path)
    parser.add_argument("--profile", help="JSON file overriding the default journal profile")
    parser.add_argument('--guideline', default='', help='Imported author-guideline snapshot')
    parser.add_argument('--article-type', default='', help='Article type used to select applicable requirements')
    parser.add_argument("--strict", action="store_true", help="exit 1 when any candidate is reported")
    parser.add_argument('--json', action='store_true', help='structured results and a readable report')
    args = parser.parse_args()
    profile = load_profile(args.profile)

    findings, checks, sources = [], set(), []
    scope_limited = False
    guideline_document = None
    for path in args.files:
        document = None
        try:
            if path.suffix.lower() in ('.tex', '.md', '.txt'):
                document = load_project(path)
            if len(args.files) == 1:
                guideline_document = document
            text = document.text if document else read_text(path)
        except (OSError, UnicodeError, ValueError) as error:
            print(f'Cannot audit {path}: {error}', file=sys.stderr)
            return 2
        entries, active = audit(text, path, profile)
        if document:
            document.map_report({'findings': entries})
            sources.extend(document.sources)
        findings.extend(entries)
        checks.update(active)
        if not document and re.search(r'\\(?:input|include)\b', re.sub(r'(?m)%.*$', '', text)):
            scope_limited = True
    report = {
        'mode': 'profile' if args.profile else 'basic',
        'profile': str(Path(args.profile).resolve()) if args.profile else '',
        'candidateCount': len(findings),
        'checks': sorted(checks),
        'skippedChecks': [rule for rule, _, _ in CHECKS if rule not in checks],
        'scopeLimited': scope_limited,
        'findings': findings,
    }
    if guideline_document:
        report['summary'], sources = apply_review(guideline_document, report, args.guideline,
                                                   args.article_type, args.profile or '')
    elif args.guideline:
        report['summary'] = {'journalGuidelineError': 'Guideline AI checking needs one Markdown, text or TeX manuscript'}
    lines = [f"Format audit: {', '.join(str(path) for path in args.files)}",
             f"Candidates: {len(findings)}",
             f"Mode: {'explicit profile: ' + report['profile'] if args.profile else 'general text checks; no journal profile specified'}",
             'Active checks: ' + (', '.join(report['checks']) or '(none)'),
             'Not checked: ' + ', '.join(report['skippedChecks']),
             'Local scope: visible source text only; math, source syntax, citation keys, comments and code are excluded.',
             'Local rules do not establish journal compliance, typography or semantic correctness. Reporting-verb repetition is not a format rule.']
    if scope_limited:
        lines.append('[INFO] Include files are not expanded; results cover the selected source file only.')
    for entry in findings:
        lines.append(f"[WARN] {entry['file']}:{entry['line']}: [{entry['rule']}] {entry['message']}")
        lines.append('  Context: ' + entry['snippet'])
        if entry.get('guidelineQuote'):
            lines.append('  Guideline: ' + entry['guidelineLocation'] + ': ' + entry['guidelineQuote'])
            lines.append('  Direction: ' + entry['suggestion'])
    if not findings:
        lines.append('[PASS] No convention candidates found within the active checks and selected source files.')
    if report.get('summary', {}).get('journalGuidelineError'):
        lines.append('[INFO] Guideline AI check unavailable: ' + report['summary']['journalGuidelineError'])
    lines.append(f"{len(findings)} candidate(s). Review each finding in context; journal-specific AI findings cite the imported guideline.")
    output = '\n'.join(lines)
    print(json.dumps({'output': output, 'conventions': report, 'sources': sources}, ensure_ascii=False) if args.json else output)
    return 1 if (args.strict and findings) else 0


if __name__ == "__main__":
    sys.exit(main())
