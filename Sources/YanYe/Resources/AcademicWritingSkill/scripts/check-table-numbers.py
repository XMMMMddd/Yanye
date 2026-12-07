#!/usr/bin/env python3
"""Check simple source tables with explicit denominators; never infer missing data."""
from __future__ import annotations

import argparse
from decimal import Decimal, localcontext
import re
import sys

from audit_project import directive_text, load_project
from audit_source import argument_end, blank, emit_report, is_latex, report_payload, source_scope, visible_text


ENV = re.compile(r'\\begin\{(tabular\*?|tabularx|longtable)\}(.*?)\\end\{\1\}', re.S)
TOTAL = re.compile(r'^(?:total|overall|合计|总计|总人数|总数)(?:\s*\([^)]*\))?$', re.I)
COUNT_HEADER = re.compile(r'\b(?:n|count|frequency)\b|人数|例数|频数', re.I)
DENOMINATOR = re.compile(r'(?<![A-Za-z])n\s*[=＝]\s*(\d{1,12})(?!\d)', re.I)
PAIR = re.compile(r'^([+-]?\d{1,12})\s*[（(]\s*([+-]?\d{1,12}(?:\.\d{1,10})?)\s*([%％]?)\s*[）)]$')
INTEGER = re.compile(r'^[+-]?\d{1,12}$')


def cell_text(raw):
    # Numeric math wrappers are safe to read, but formulas and arbitrary macros
    # are not evaluated. Unknown syntax remains visible and fails cell parsing.
    raw = raw.replace(r'\%', '%').replace('−', '-')
    raw = re.sub(r'\\(?:textbf|textit|textrm|emph|mathrm|text)\s*\{([^{}]*)\}', r'\1', raw)
    raw = re.sub(r'(?<!\\)\$([A-Za-z\d\s.=+%()−–-]+)\$', r'\1', raw)
    raw = re.sub(r'\\\(([A-Za-z\d\s.=+%()−–-]+)\\\)', r'\1', raw)
    raw = raw.replace(r'\,', ' ').replace(r'\;', ' ').replace('~', ' ')
    return re.sub(r'\s+', ' ', raw).strip()


def tex_rows(body, offset):
    body = re.sub(r'\\(?:toprule|midrule|bottomrule|hline|endhead|endfirsthead|endfoot|endlastfoot)\b'
                  r'|\\(?:cline|cmidrule)\s*(?:\([^)]*\))?\s*\{[^{}]*\}', lambda m: blank(m[0]), body)
    rows, cells, start, depth, index = [], [], 0, 0, 0
    while index < len(body):
        char = body[index]
        if char == '\\':
            if body.startswith('\\\\', index) and depth == 0:
                cells.append((body[start:index], offset + start))
                if any(cell.strip() for cell, _ in cells):
                    rows.append(cells)
                cells = []
                index += 2
                optional = re.match(r'\s*\[[^]]*\]', body[index:])
                if optional:
                    index += optional.end()
                start = index
                continue
            index += 2
            continue
        if char == '{':
            depth += 1
        elif char == '}':
            depth -= 1
        elif char == '&' and depth == 0:
            cells.append((body[start:index], offset + start))
            start = index + 1
        index += 1
    cells.append((body[start:], offset + start))
    if any(cell.strip() for cell, _ in cells):
        rows.append(cells)
    return rows


def table_sources(raw, path):
    source = directive_text(raw, is_latex(raw, path))
    tables = []
    for match in ENV.finditer(source):
        body, offset = match[2], match.start(2)
        cursor = 0
        optional = re.match(r'\s*\[[^]]*\]', body)
        if optional:
            cursor = optional.end()
        for _ in range(2 if match[1] in {'tabular*', 'tabularx'} else 1):
            while cursor < len(body) and body[cursor].isspace():
                cursor += 1
            if cursor < len(body) and body[cursor] == '{':
                cursor = argument_end(body, cursor)
        unsupported = bool(re.search(r'\\(?:multicolumn|multirow|begin|caption)\b', body[cursor:]))
        rows = tex_rows(body[cursor:], offset + cursor)
        tables.append({'start': match.start(), 'end': match.end(), 'rows': rows, 'unsupported': unsupported})
    # GFM tables require an explicit delimiter row; ordinary pipe text is not a table.
    lines = list(re.finditer(r'(?m)^.*$', source))
    index = 0
    while index + 1 < len(lines):
        header, divider = lines[index], lines[index + 1]
        if '|' not in header[0] or not re.fullmatch(r'\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*', divider[0]):
            index += 1
            continue
        selected = [header]
        end = index + 2
        while end < len(lines) and '|' in lines[end][0] and lines[end][0].strip():
            selected.append(lines[end])
            end += 1
        rows = []
        for row in selected:
            text = row[0]
            start = len(text) - len(text.lstrip())
            stop = len(text.rstrip())
            if text[start:start + 1] == '|':
                start += 1
            if stop > start and text[stop - 1] == '|':
                stop -= 1
            cells, previous = [], start
            for separator in re.finditer(r'(?<!\\)\|', text[start:stop]):
                position = start + separator.start()
                cells.append((text[previous:position], row.start() + previous))
                previous = position + 1
            cells.append((text[previous:stop], row.start() + previous))
            rows.append(cells)
        tables.append({'start': header.start(), 'end': selected[-1].end(), 'rows': rows, 'unsupported': False})
        index = end
    return source, sorted(tables, key=lambda table: table['start'])


def parse_cell(text, hint):
    pair = PAIR.fullmatch(text)
    if pair and (hint or pair[3]):
        return {'count': int(pair[1]), 'percent': Decimal(pair[2]),
                'precision': len(pair[2].split('.')[1]) if '.' in pair[2] else 0}
    if INTEGER.fullmatch(text):
        return {'count': int(text)}
    return None


def audit(raw, path, sum_totals=False, check_precision=False):
    source, tables = table_sources(raw, path)
    findings, reference = [], []
    summary = {'tables': len(tables), 'checkedPairs': 0, 'checkedTotals': 0, 'skippedTables': 0,
               'unknownDenominators': 0}

    def add(kind, offset, text, metrics=None, info=False):
        line = source.count('\n', 0, offset) + 1
        row = {'kind': kind, 'line': line, 'endLine': line, 'severity': 'info' if info else 'review',
               'text': text, 'token': '', 'metrics': metrics or {}}
        (reference if info else findings).append(row)

    for number, table in enumerate(tables, 1):
        rows = table['rows']
        widths = {len(row) for row in rows}
        if table['unsupported'] or len(rows) < 2 or len(widths) != 1 or next(iter(widths), 0) < 2:
            summary['skippedTables'] += 1
            add('table-unsupported', table['start'], f'Table {number}: complex, empty or inconsistent cell layout was not checked.', info=True)
            continue
        headers = [cell_text(cell) for cell, _ in rows[0]]
        data = [[(cell_text(cell), offset + len(cell) - len(cell.lstrip())) for cell, offset in row] for row in rows[1:]]
        eligible = 0
        for column in range(1, len(headers)):
            header = headers[column]
            header_n = DENOMINATOR.search(header)
            hint = bool(COUNT_HEADER.search(header) or header_n)
            pairs_present = any(PAIR.fullmatch(row[column][0]) and (hint or '%' in row[column][0] or '％' in row[column][0]) for row in data)
            if not hint and not pairs_present:
                continue
            eligible += 1
            if re.search(r'\brow\b|行百分比|行\s*[%％]', header, re.I):
                summary['unknownDenominators'] += 1
                add('table-row-percent-unchecked', table['start'],
                    f'{header}: row percentages need explicit row denominators; column totals were not substituted.',
                    {'table': number, 'column': header}, info=True)
                continue
            parsed = [parse_cell(row[column][0], hint) for row in data]
            if any(cell is None for cell in parsed):
                add('table-cells-unchecked', table['start'],
                    f'{header}: missing values or unsupported expressions were excluded from count arithmetic.',
                    {'table': number, 'column': header, 'skippedCells': sum(cell is None for cell in parsed)}, info=True)
            totals = [(i, parsed[i]['count']) for i, row in enumerate(data)
                      if TOTAL.fullmatch(row[0][0]) and parsed[i] is not None]
            denominators = {value for _, value in totals}
            if header_n:
                denominators.add(int(header_n[1]))
            context = {'table': number, 'column': header}
            if len(denominators) > 1:
                add('table-denominator-conflict', table['start'],
                    f'{header}: header and total rows give different denominators: {sorted(denominators)}.',
                    {**context, 'denominators': sorted(denominators)})
                continue
            denominator = next(iter(denominators), None)
            has_pairs = any(cell and 'percent' in cell for cell in parsed)
            if has_pairs and (denominator is None or denominator <= 0):
                summary['unknownDenominators'] += 1
                add('table-denominator-unknown', table['start'],
                    f'{header}: no unique positive denominator; count/percentage arithmetic was not checked.', context, info=True)
            precisions = set()
            for row, cell in zip(data, parsed):
                if cell is None:
                    continue
                count, offset = cell['count'], row[column][1]
                if count < 0 or (denominator is not None and denominator >= 0 and count > denominator):
                    add('table-count-out-of-range', offset, f"{row[0][0]} · {header}: count {count}, denominator {denominator}.",
                        {**context, 'row': row[0][0], 'count': count, 'denominator': denominator})
                if 'percent' not in cell:
                    continue
                percent, precision = cell['percent'], cell['precision']
                precisions.add(precision)
                if not 0 <= percent <= 100:
                    add('table-percent-out-of-range', offset, f'{row[0][0]} · {header}: percentage {percent} is outside [0, 100].',
                        {**context, 'row': row[0][0], 'reportedPercent': str(percent)})
                    continue
                if denominator is None or denominator <= 0 or not 0 <= count <= denominator:
                    continue
                summary['checkedPairs'] += 1
                with localcontext() as decimal_context:
                    decimal_context.prec = 40
                    tolerance = Decimal('0.5') * Decimal(10) ** -precision
                    mismatch = abs(Decimal(count) * 100 - percent * denominator) > tolerance * denominator
                    expected = format(Decimal(count) * 100 / denominator, '.6f').rstrip('0').rstrip('.')
                if mismatch:
                    add('table-percentage-mismatch', offset,
                        f'{row[0][0]} · {header}: {count}/{denominator} = {expected}%, reported {percent}%.',
                        {**context, 'row': row[0][0], 'count': count, 'denominator': denominator, 'reportedPercent': str(percent),
                         'expectedPercent': expected, 'precision': precision})
            if check_precision and len(precisions) > 1:
                add('table-percent-precision', table['start'], f'{header}: percentage decimal places differ: {sorted(precisions)}.',
                    {**context, 'precisions': sorted(precisions)})
            partition = sum_totals or bool(re.search(r'互斥|\bpartition\b', headers[0], re.I))
            if partition and len(totals) == 1:
                total_index, total = totals[0]
                members = [cell for index, cell in enumerate(parsed) if index != total_index]
                if len(members) >= 2 and all(cell is not None and cell['count'] >= 0 for cell in members):
                    summary['checkedTotals'] += 1
                    actual = sum(cell['count'] for cell in members)
                    if actual != total:
                        add('table-total-mismatch', data[total_index][column][1],
                            f'{header}: complete exclusive groups sum to {actual}, reported total {total}.',
                            {**context, 'sum': actual, 'total': total})
                else:
                    add('table-sum-unchecked', table['start'], f'{header}: missing or non-count cells prevent a complete partition sum.', context, info=True)
        if eligible == 0:
            add('table-no-count-columns', table['start'], f'Table {number}: no explicit count/percentage columns were identified.',
                {'table': number}, info=True)
    findings.sort(key=lambda row: (row['line'], row['kind']))
    report = report_payload(path, findings, summary, reference, source_scope(raw))
    report['kind'] = 'table-numbers'
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--sum-totals', action='store_true', help='Confirm that table groups are complete and mutually exclusive before summing')
    parser.add_argument('--check-precision', action='store_true', help='Review mixed percentage precision within a column')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        report = document.map_report(audit(document.text, args.file, args.sum_totals, args.check_precision))
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    emit_report('Table number audit: ' + args.file, report, args.json)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
