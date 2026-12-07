#!/usr/bin/env python3
"""Review notation and formulas against the bundled academic-writing rules.

Local rules flag explicit convenience-alias introductions of modest length and
redundant notag/nonumber inside starred equation environments. These are reading
prompts, not a symbolic proof checker. Full-document AI review checks definitions,
roles, typography, unnecessary aliases, mathematical consistency and numbering.
Custom macros and publication requirements must be judged in context.
"""
import argparse
import json
import re
import sys

from ai_detection import apply_ai_detection
from audit_project import load_project
from audit_source import report_payload, source_scope
from notation_source import MATH, notation_source


CONVENIENCE = re.compile(
    r'为(?:了)?(?:简便|书写方便|书写简便|方便(?:书写|记号|表示)|简化(?:记号|符号|书写|表示))'
    r'|\b(?:for (?:notational |writing )?(?:convenience|simplicity)|'
    r'to simplify (?:the )?(?:notation|writing))\b', re.I)


def audit(raw, path):
    text = notation_source(raw, path)
    findings = []
    formulas = list(MATH.finditer(text))

    def add(kind, start, end, message, suggestion):
        quote = re.sub(r'\s+', ' ', text[start:end]).strip()
        findings.append({'kind': kind, 'line': text.count('\n', 0, start) + 1,
                         'endLine': text.count('\n', 0, end - 1) + 1,
                         'token': quote, 'text': quote, 'severity': 'review',
                         'message': message, 'suggestion': suggestion, 'flags': [], 'metrics': {}})

    previous = 0
    for formula in formulas:
        # A lexical cue is necessary: a short definition alone is not an error.
        start = max(previous, formula.start() - 140)
        prefix = text[start:formula.start()]
        cues = list(CONVENIENCE.finditer(prefix))
        if cues and '=' in formula[0]:
            cue = cues[-1]
            tail = prefix[cue.start():]
            rhs = formula[0].split('=', 1)[1]
            if (not re.search(r'[。！？!?；;]|\n[ \t\r]*\n', tail)
                    and 0 < len(re.sub(r'\s+', '', rhs)) <= 160):
                add('convenience-alias', start + cue.start(), formula.end(),
                    '此处明确为书写方便给表达式另起符号；检查它是否增加了回看定义的负担。长度只是初筛线索。',
                    '区分必要的新数学对象与已有表达式的简写。仅异常冗长且反复展开确实妨碍阅读时保留便捷符号；否则优先保留原有符号、直接写原式或分行，不因重复就另设名称。')
        if formula.group('env') and formula.group('env').endswith('*'):
            for command in re.finditer(r'\\(?:notag|nonumber)\b', formula[0]):
                add('redundant-notag', formula.start() + command.start(), formula.start() + command.end(),
                    '星号公式环境已不自动编号，其中的抑制编号命令通常多余。',
                    '核对自定义环境和模板规则后删除多余命令；需要编号时选择合适环境，不手写公式编号。')
        previous = formula.end()
    findings.sort(key=lambda row: row['line'])
    report = report_payload(path, findings, {'formulas': len(formulas), 'method': 'notation-review',
        'mathematicalValidityChecked': False}, scope_limited=source_scope(raw))
    report['kind'] = 'mathematical-notation'
    return report


def render(report, path):
    lines = [f'Mathematical notation audit: {path}', f"Candidates: {report['candidateCount']}",
             '本地只筛查便捷符号引入和星号环境中的多余编号抑制命令；定义、符号角色、字形、公式含义和选择性编号需 AI 通读核对。']
    for row in report['findings']:
        lines.extend([f"[CHECK] L{row['line']} {row['token']}",
                      '  原因：' + row['message'], '  修改方向：' + row['suggestion']])
    if not report['candidateCount']:
        lines.append('[PASS] 未命中本地线索或已核验的 AI 候选；不表示符号定义齐全或公式正确。')
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        report = audit(document.text, args.file)
        apply_ai_detection(document, report, 'mathematical-notation')
        document.map_report(report)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
