#!/usr/bin/env python3
"""Screen procedural prose for volunteered justification and redundant recaps.

Local patterns are reading prompts in methods/simulation context, not a ban on
causal reasoning or a test of mathematical validity. Proofs, rationale sections
and actual execution conditions require separate contextual judgment.
"""
import argparse
from bisect import bisect_right
import json
import re
import sys

from ai_detection import apply_ai_detection
from audit_project import load_project
from audit_source import heading_spans, procedural_source, report_payload, source_scope


METHOD = re.compile(r'方法|模拟|仿真|数据生成|筛选|操作流程|实施步骤|'
                    r'\b(?:methods?|simulations?|procedures?|implementation|data generation)\b', re.I)
OTHER = re.compile(r'结果|讨论|引言|背景|动机|证明|推导|定理|设计依据|设计理由|原理|'
                   r'\b(?:results?|discussion|introduction|background|rationale|proof|derivation|theor(?:em|y))\b', re.I)
PROCEDURE = re.compile(r'第[一二三四五六七八九十\d]+步|步骤|每次重复|一次重复|筛选|拟合|'
                       r'生成.{0,20}(?:样本|数据)|计算.{0,20}(?:统计量|估计)|'
                       r'\b(?:step|procedure|simulate|generate|fit|select|screen)\b', re.I)
BOUNDARY = re.compile(r'[。！？!?\u2029]|(?<!\d)\.(?=\s|$)|\n[ \t\r]*\n')
RULES = [
    ('method-order-defense', re.compile(
        r'(?:顺序|次序)[^。！？!?；;\u2029]{0,16}?(?:不能|不可|不得|不应)[^。！？!?；;\u2029]{0,8}?(?:交换|颠倒|改变|调换|互换)'
        r'|必须[^。！？!?；;\u2029]{1,100}?(?:否则|不然)'
        r'|\b(?:order|sequence)\b[^.。!?;\u2029]{0,35}\b(?:cannot|must not|should not)\b[^.。!?;\u2029]{0,25}\b(?:changed|reversed|swapped|interchanged)\b'
        r'|\bmust\b[^.。!?;\u2029]{1,100}\botherwise\b', re.I),
     '过程说明中出现了顺序不可更改或“必须如此，否则……”的辩护，检查是否超出了实际操作描述。',
     '保留真实步骤顺序及输入、阈值、独立性等执行条件；若此处只是在操作之后强调其不可缺少，删除该解释尾句。明确要求的证明、设计依据和推导应保留。'),
    ('method-risk-explanation', re.compile(
        r'(?:避免|防止|以免|以防)[^。！？!?；;\u2029]{6,150}'
        r'|\b(?:to avoid|to prevent|in order to avoid|so as to avoid)\b[^.。!?;\u2029]{6,150}', re.I),
     '这处在方法叙述中解释要防范什么风险，检查操作是否已经交代清楚、是否还需要这段理由。',
     '直接保留采用的数据、操作与条件；在用户只要求陈述做法时删去附加的风险解释，不删除实际排除规则，不以此判断相关统计结论是否成立。'),
    ('method-recap', re.compile(
        r'与(?:前文|前述|前章|上述|第[^。！？!?；;\u2029]{0,60}[章节])[^。！？!?；;\u2029]{0,100}?(?:一致|相同)'
        r'|\b(?:consistent with|the same as)\b[^.。!?;\u2029]{0,80}\b(?:previous|preceding|earlier)\b', re.I),
     '这处回顾与前章或前文设定一致，检查它是否只重复已经说清的操作。',
     '删除不增加操作信息的重复收尾；保留确实用于定位定义、参数或算法的交叉引用。'),
]


def audit(raw, path):
    text = procedural_source(raw, path)
    headings = heading_spans(raw)
    starts = [heading['start'] for heading in headings]
    findings, examined = [], 0
    for block in re.finditer(r'[^\u2029]+', text):
        for paragraph in re.finditer(r'\S.*?(?=\n[ \t\r]*\n|$)', block[0], re.S):
            start = block.start() + paragraph.start()
            content = paragraph[0]
            ancestors = []
            for heading in headings[:bisect_right(starts, start)]:
                while ancestors and ancestors[-1]['level'] >= heading['level']:
                    ancestors.pop()
                ancestors.append(heading)
            titles = ' '.join(heading['title'] for heading in ancestors)
            if OTHER.search(titles) or re.match(r'(?:证明|推导|反证|Proof\b)', content, re.I):
                continue
            if not (METHOD.search(titles) or PROCEDURE.search(content)):
                continue
            examined += 1
            cursor = 0
            spans = []
            for boundary in BOUNDARY.finditer(content):
                spans.append((cursor, boundary.end()))
                cursor = boundary.end()
            if cursor < len(content):
                spans.append((cursor, len(content)))
            for left, right in spans:
                sentence = content[left:right]
                for kind, pattern, message, suggestion in RULES:
                    match = pattern.search(sentence)
                    if not match:
                        continue
                    at, end = start + left + match.start(), start + left + match.end()
                    findings.append({'kind': kind, 'line': text.count('\n', 0, at) + 1,
                        'endLine': text.count('\n', 0, end - 1) + 1,
                        'token': re.sub(r'\s+', ' ', match[0]).strip(),
                        'text': re.sub(r'\s+', ' ', sentence).strip(), 'severity': 'review',
                        'message': message, 'suggestion': suggestion, 'flags': [],
                        'metrics': {'before': re.sub(r'\s+', ' ', content[max(0, left - 200):left]).strip(),
                                    'after': re.sub(r'\s+', ' ', content[right:right + 200]).strip()}})
                    break  # One local prompt per explanatory sentence.
    report = report_payload(path, findings, {'examined': examined, 'method': 'procedural-context-review'},
                            scope_limited=source_scope(raw))
    report['kind'] = 'method-exposition'
    return report


def render(report, path):
    lines = [f'Method exposition audit: {path}', f"Candidates: {report['candidateCount']}",
             '检查方法和模拟过程中的附加顺序辩护、风险解释与重复收尾；仅为候选，不替代上下文判断。']
    for row in report['findings']:
        lines.extend([f"[CHECK] L{row['line']} {row['token']}", '  原句：' + row['text'],
                      '  原因：' + row['message'], '  修改方向：' + row['suggestion']])
    if not report['candidateCount']:
        lines.append('[PASS] 未命中本地线索或已核验的 AI 候选；其他多余解释仍需通读。')
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        report = audit(document.text, args.file)
        apply_ai_detection(document, report, 'method-exposition')
        document.map_report(report)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    output = render(report, args.file) + document.location_report(report)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
