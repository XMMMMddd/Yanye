#!/usr/bin/env python3
"""Flag structural density that can make sentences hard to read.

Chinese academic prose packs clauses with commas, semicolons and 顿号, and a
sentence whose length is modest can still be the hardest one on the page. A
77-character sentence carrying thirteen pauses (two long parallel状语, each
holding a list, with the main predicate pushed to the end) reads far worse than
a flat 100-character enumeration. The extra measures catch that case:

  pauses      ，、；：count — how many times the reader is asked to hold a
              clause open while a new one opens
  semis       ；count — each one joins a complete parallel argument, so two or
              more mean several arguments are compressed into one sentence
  items       、count + 1 — a long list stacked inside a sentence; past five
              items the list belongs in its own sentence or a table
  maxclause   length of the longest clause, reported as a measurement
  chain       longest run of 的 with little between them — stacked attributives
              force the reader to buffer modifiers before reaching the head noun

Structural density triggers candidates. The SEVERE and LONG tiers describe
the length of those candidates in each language.

Chinese and English are measured independently: Chinese sentences in CJK
characters, English sentences in words. A mixed sentence can carry a Chinese
flag and an English flag at once; neither script's count reclassifies the
other. Density still reads the dominant script's punctuation.

Clear, parallel enumerations can remain intact at any length. Display math
is a sentence boundary: prose before and after an equation
block is measured separately, so a formula in the middle does not turn two
short sentences into one long one. Inline math is removed, not counted.
Tables, captions, the preamble, and the bibliography are not prose and are
skipped; --include-captions restores captions. A derivation sentence that
names its own steps is not a style fault.

Usage:
    check-sentence-length.py path/to/source [options]

Options:
    --max-cjk N        severe length tier for Chinese candidates (100)
    --long-cjk N       'long' tier floor (80)
    --min-cjk N        ignore sentences shorter than this (55)
    --max-pauses N     DENSE trigger on pause count (8)
    --max-clause N     reserved for compatibility
    --max-items N      DENSE trigger on 、count + 1 (5)
    --max-semis N      DENSE trigger on ；count (2)
    --max-chain N      DENSE trigger on stacked 的 run (3)
    --max-words N      long length tier for English candidates (40)
    --include-captions examine caption text as well
    --context          print the text of each candidate
    --top N            candidates to show (default 0, meaning all)
    --no-color         disable ANSI colour

Exit status is 0 unless the input is unusable. Review candidates require
contextual judgment about whether the sentence develops a coherent thought.
"""

import argparse
import os
import re
import sys
from audit_project import load_project
from ai_detection import apply_ai_detection

from audit_source import prose_source, report_payload, emit_report, source_scope, limit_report

CJK_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")
SENT_END = "。！？!?"
# A display formula separates the prose before it from the prose after it. The
# checker measures each side as its own sentence; U+2029 is never prose, so it
# can carry that boundary through the character stream.
HARD_BREAK = "\u2029"

# Latin abbreviations whose period does not end a sentence. Only forms that
# cannot be sentence-final belong here: a pluralised abbreviation such as
# `IVs.` or `SNPs.` normally does end a sentence, so listing it would suppress
# a real break.
ABBREV = {
    "e.g", "i.e", "etc", "vs", "cf", "fig", "figs", "eq", "eqs", "no", "nos",
    "dr", "prof", "mr", "mrs", "ms", "al", "approx", "resp", "sect", "sec", "secs",
    "tab", "tabs", "ref", "refs", "ch", "chaps", "vol", "vols", "ed", "eds",
    "app", "thm", "lem", "prop", "cor", "def", "alg", "supp",
}


def sentence_spans(text):
    """Yield (start, end) index pairs.

    Chinese sentences end at 。！？. Latin sentences end at .!? followed by
    whitespace and a capital, so a decimal point, an abbreviation and a
    citation key do not split a sentence.
    """
    spans = []
    i, n = 0, len(text)
    while i < n:
        if text[i] in SENT_END + "；;\n " + HARD_BREAK:
            i += 1
            continue
        j = i
        while j < n:
            ch = text[j]
            if ch in "。！？" or ch == HARD_BREAK:
                break
            if ch in ".!?":
                k = j + 1
                if k >= n or not text[k].isspace():
                    j += 1
                    continue
                while k < n and text[k].isspace():
                    k += 1
                tail = re.search(r"([A-Za-z][A-Za-z.]*)$", text[i:j])
                if tail:
                    last_word = tail.group(1).rstrip('.')
                    protected = last_word.lower() in ABBREV
                    if last_word.isupper() and last_word.lower() in {'mr', 'ms', 'dr'}:
                        protected = False
                    if last_word.lower() == 'etc' and k < n and text[k].isupper():
                        protected = False
                    if protected:
                        j += 1
                        continue
                # A sentence resumes only on a capital, a digit or a Chinese
                # character; anything else means the period was not final.
                if k < n and (text[k].isalnum() or CJK_RE.match(text[k])):
                    break
            j += 1
        if text[i:j].strip():
            spans.append((i, j))
        i = j + 1
    return spans


def metrics(seg):
    cjk = len(CJK_RE.findall(seg))
    # Latin content, counted as words, for mixed and English sentences.
    latin = re.sub(CJK_RE, " ", seg)
    latin = re.sub(r"[\u231c]", " ", latin)
    words = len(re.findall(r"[A-Za-z0-9]+(?:['’.-][A-Za-z0-9]+)*", latin))

    # Chinese and English are measured independently. A Chinese sentence that
    # happens to contain an English term keeps its character count, and an
    # English sentence keeps its word count; neither is reclassified by the
    # other script merely because it is numerically larger.
    cjk_pauses = sum(seg.count(c) for c in "，、；：")
    cjk_semis = seg.count("；")
    cjk_items = seg.count("、") + 1 if "、" in seg else 1
    cjk_clauses = [len(CJK_RE.findall(c))
                   for c in re.split(r"[，、；：]", seg) if c.strip()]
    cjk_maxclause = max(cjk_clauses) if cjk_clauses else 0

    en_pauses = sum(latin.count(c) for c in ",;:")
    en_semis = latin.count(";")
    en_clauses = [len(c.split()) for c in re.split(r"[,;:]", latin) if c.strip()]
    en_maxclause = max(en_clauses) if en_clauses else 0

    # Stacked attributives: consecutive 的 with at most 8 characters between.
    idx = [k for k, ch in enumerate(seg) if ch == "的"]
    chain, run = 1, 1
    for a, b in zip(idx, idx[1:]):
        if b - a <= 9:
            run += 1
            chain = max(chain, run)
        else:
            run = 1
    if not idx:
        chain = 0

    return {
        "cjk": cjk, "words": words,
        "pauses": cjk_pauses, "semis": cjk_semis,
        "items": cjk_items, "maxclause": cjk_maxclause,
        "pauses_en": en_pauses, "semis_en": en_semis,
        "maxclause_en": en_maxclause,
        "chain": chain,
        "latin": words > cjk,
    }


def classify(m, a):
    """Return the flag list for one sentence, most severe first."""
    if m.get('enumeration', False):
        return []
    flags = []

    # Density is inspected independently too; word counts and character counts
    # are different units and must not decide which language "wins".
    cjk_stacked = (m["items"] >= a.max_items or m["semis"] >= a.max_semis
                   or m["chain"] >= a.max_chain) and m["cjk"] >= a.stack_cjk
    en_stacked = m["semis_en"] >= a.max_semis
    cjk_dense = m["cjk"] >= a.min_cjk and (m["pauses"] >= a.max_pauses or cjk_stacked)
    en_dense = m["words"] >= a.min_words and (m["pauses_en"] >= a.max_pauses or en_stacked)
    if cjk_dense:
        flags.append('DENSE-CJK')
        if m["cjk"] >= a.max_cjk:
            flags.append("SEVERE-CJK")
        elif m["cjk"] >= a.long_cjk:
            flags.append("LONG-CJK")
    if en_dense:
        flags.append('DENSE-EN')
        if m["words"] >= a.max_words * 1.5:
            flags.append("SEVERE-EN")
        elif m["words"] >= a.max_words:
            flags.append("LONG-EN")
    flags.sort(key=lambda flag: (
        0 if flag.startswith("SEVERE") else 1 if flag.startswith("LONG") else 2,
        flag,
    ))
    return flags


def color(text, code, enabled):
    if not enabled or not sys.stdout.isatty():
        return text
    return "\033[%sm%s\033[0m" % (code, text)


def main(argv):
    p = argparse.ArgumentParser(
        description="Flag structurally dense sentences for readability review.")
    p.add_argument("path")
    p.add_argument("--max-cjk", type=int, default=100)
    p.add_argument("--long-cjk", type=int, default=80)
    p.add_argument("--min-cjk", type=int, default=55)
    p.add_argument("--max-pauses", type=int, default=8)
    p.add_argument("--max-clause", type=int, default=45)
    p.add_argument("--max-items", type=int, default=5)
    p.add_argument("--max-semis", type=int, default=2)
    p.add_argument("--max-chain", type=int, default=3)
    p.add_argument("--stack-cjk", type=int, default=65,
                   help="Chinese character floor for list, semicolon and modifier stacking checks")
    p.add_argument("--max-words", type=int, default=40)
    p.add_argument("--min-words", type=int, default=30, help="English structure inspection floor")
    p.add_argument("--include-captions", action="store_true")
    p.add_argument("--stop-at", type=int, default=None,
                   help="stop reading at this line (e.g. the appendix)")
    p.add_argument("--context", action="store_true")
    p.add_argument("--top", type=int, default=0)
    p.add_argument("--no-color", action="store_true")
    p.add_argument('--json', action='store_true')
    args = p.parse_args(argv[1:])

    if not os.path.isfile(args.path):
        print("File not found: %s" % args.path, file=sys.stderr)
        return 2
    if args.long_cjk > args.max_cjk:
        print("--long-cjk must not exceed --max-cjk", file=sys.stderr)
        return 2
    if any(getattr(args, field) <= 0 for field in ('max_cjk', 'long_cjk', 'max_words', 'min_words', 'max_pauses', 'max_items', 'max_semis', 'max_chain')):
        p.error('length and structure thresholds must be positive')

    try:
        document = load_project(args.path)
        raw = document.text
        lines = raw.split("\n")
    except (OSError, UnicodeError, ValueError) as error:
        print(f"Cannot read {args.path}: {error}", file=sys.stderr)
        return 2

    cleaned = prose_source(raw, args.path, args.include_captions, display_boundary=True)
    stream = []
    for number, line in enumerate(cleaned.split('\n'), 1):
        if args.stop_at is not None and number > args.stop_at:
            break
        if not lines[number - 1].strip():
            stream.append((HARD_BREAK, number))
        stream.extend((char, number) for char in line)
        stream.append(('\n', number))

    text = "".join(ch for ch, _ in stream)
    rows = []
    total = 0
    for a, b in sentence_spans(text):
        end = b
        if end >= len(text):
            end = len(text) - 1
        if end >= 0 and text[end] == HARD_BREAK:
            end -= 1
        if end < a:
            continue
        seg = re.sub(r"\s+", " ", text[a:end + 1]).strip()
        if len(seg) < 6:
            continue
        m = metrics(seg)
        m['enumeration'] = bool(re.search(r'[:：]', seg) and re.search(r'首先|其次|最后|(?:first|second|finally)\s*[,;:]', seg, re.I))
        total += 1
        if m["cjk"] < args.min_cjk and m["words"] < args.min_words:
            continue
        flags = classify(m, args)
        if not flags:
            continue
        lns = sorted({stream[k][1] for k in range(a, end + 1)})
        rows.append((flags, m, lns, seg))

    def severity(flag):
        if flag.startswith("SEVERE"):
            return 0
        if flag.startswith("LONG"):
            return 1
        return 2

    rows.sort(key=lambda r: (severity(r[0][0]), -r[1]["cjk"], -r[1]["words"]))

    if args.json or os.path.exists(os.path.join(os.path.dirname(os.path.abspath(args.path)), f'.academic-writing-{os.path.basename(args.path)}-sentence-length-ai.json')):
        findings = []
        for flags, measures, line_numbers, segment in rows:
            findings.append({'kind': 'sentence-length', 'line': line_numbers[0], 'endLine': line_numbers[-1],
                             'severity': 'review', 'text': segment.replace('\u231c', '[math]'), 'flags': flags,
                             'metrics': {**measures, 'longCjk': args.long_cjk, 'maxCjk': args.max_cjk,
                                         'longWords': args.max_words, 'maxWords': int(args.max_words * 1.5)}})
        report = report_payload(args.path, findings, {'examined': total, 'longCjk': args.long_cjk,
                                'maxCjk': args.max_cjk, 'longWords': args.max_words,
                                'maxWords': int(args.max_words * 1.5)}, scope_limited=source_scope(raw))
        try:
            apply_ai_detection(document, report, 'sentence-length', stop_at=args.stop_at)
        except (OSError, UnicodeError, ValueError) as error:
            print(f'Cannot read AI detection results: {error}', file=sys.stderr)
            return 2
        document.map_report(report)
        emit_report('Sentence length audit: ' + args.path, limit_report(report, args.top), args.json)
        return 0

    use_color = not args.no_color
    if os.environ.get("NO_COLOR"):
        use_color = False

    print("Checked: %s" % args.path)
    print("Sentences examined: %d" % total)
    print("Chinese candidate length tiers: LONG >= %d, SEVERE >= %d CJK characters; inspection floor %d"
          % (args.long_cjk, args.max_cjk, args.min_cjk))
    print("English candidate length tiers: LONG >= %d, SEVERE >= %d words"
          % (args.max_words, int(args.max_words * 1.5)))
    print("Density inspection: pauses >= %d; inspection floor %d CJK characters"
          % (args.max_pauses, args.min_cjk))
    print("Stacking triggers: items >= %d, semicolons >= %d, 的-chain >= %d, "
          "applied at >= %d"
          % (args.max_items, args.max_semis, args.max_chain, args.stack_cjk))
    print()

    if not rows:
        print("No structural density candidates.")
        return 0

    counts = {}
    for flags, _, _, _ in rows:
        for flag in flags:
            counts[flag] = counts.get(flag, 0) + 1
    summary = ", ".join("%s %d" % (k, counts[k]) for k in
                        sorted(counts, key=lambda k: (severity(k), k)))
    print("Candidates: %d (%s)" % (len(rows), summary))
    print()
    print("  %-14s %5s %5s %5s %5s %6s %-24s %s"
          % ("location", "cjk", "words", "pause", "items", "clause", "flags", "head"))

    shown = rows if args.top <= 0 else rows[:args.top]
    for flags, m, lns, seg in shown:
        start_loc, end_loc = document.location(lns[0]), document.location(lns[-1])
        loc = f'{start_loc[0]}:L{start_loc[1]}' if start_loc else f'L{lns[0]}'
        if end_loc and end_loc != start_loc:
            loc += f'-{end_loc[1]}' if start_loc and start_loc[0] == end_loc[0] else f'–{end_loc[0]}:L{end_loc[1]}'
        head = seg[:44] + ("..." if len(seg) > 44 else "")
        if m["latin"]:
            pauses, items, maxclause = m["pauses_en"], 1, m["maxclause_en"]
        else:
            pauses, items, maxclause = m["pauses"], m["items"], m["maxclause"]
        flag_text = ",".join(flags)
        if severity(flags[0]) == 0:
            flag_text = color(flag_text, "31;1", use_color)
        elif severity(flags[0]) == 1:
            flag_text = color(flag_text, "33", use_color)
        else:
            flag_text = color(flag_text, "36", use_color)
        print("  %-14s %5d %5d %5d %5d %6d %-24s %s"
              % (loc, m["cjk"], m["words"], pauses, items, maxclause,
                 flag_text, head))
        if args.context:
            print()
            print("      " + seg)
            print()

    if args.top > 0 and len(rows) > args.top:
        print()
        print("  ... and %d more (raise --top to see them)" % (len(rows) - args.top))

    print()
    print("Review each candidate in context. Keep a complete thought together.")
    print("Bring the main clause forward or reorganize stacked modifiers where needed.")
    print("Split only where separate thoughts read more clearly. Join short consecutive")
    print("sentences when they break up a single explanation.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
