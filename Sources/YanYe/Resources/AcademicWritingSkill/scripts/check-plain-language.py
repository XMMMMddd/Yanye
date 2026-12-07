#!/usr/bin/env python3
"""Find defensive wording, stock contrasts and unclear expressions for review.

These are phrase-based reading prompts, not an AI-authorship detector. Necessary
scientific limitations and established terms must be judged in context. No prose
is rewritten. Supports visible Chinese and English prose in TeX, Markdown and
plain text, including literal TeX input/include chapters with original locations.
A few cadence templates and misleading subject–verb combinations are matched
by pattern; they stay reading prompts.

Local rules cover recognizable patterns. For contextual register, phrasing
and pacing, a full-document AI review may save verified excerpts beside the main
file as .academic-writing-plain.json; every excerpt must still occur in the
current visible prose to become a candidate.
"""
from __future__ import annotations

import argparse
from bisect import bisect_right
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from audit_project import load_project
from audit_source import (HARD_BREAK, blank, prose_source, report_payload, source_scope,
                          review_coverage, validate_review_segments)
from notation_source import MATH, notation_source
from semantic_terms import matches


GUIDANCE = {
    'defensive-wording': (
        '这句话在说明不能得出什么结论，检查是否确有必要，或是否与前文重复。',
        '先说结果支持什么，再写必要的条件或缺少的证据。因果关系、检验结论和定理范围等必要限定应保留。'),
    'contrast-template': (
        '句子用“先否定、再转折”的模板，可能把简单判断写绕了。',
        '尝试直接写出后半句的判断；如果两种情况确实容易混淆，保留对照并说明具体区别。'),
    'stock-phrase': (
        '这处是常见套话，检查删掉后是否仍能说清楚。',
        '直接写事实、做法或结论；有信息的条件和转折应保留，不要只换成另一句套话。'),
    'awkward-expression': (
        '这处说法较空泛或生硬，读者可能看不出具体指什么。',
        '写清楚谁做了什么、比较了什么或发生了什么变化；保留固定术语，不用新的比喻或生僻词替换。'),
    'semantic-mismatch': (
        '句首把要求、条件或假设写成了跳过操作的主体。请核对实际执行方式，以及该操作是否仍然存在。',
        '根据上下文写明哪个设计或方法采用了什么做法。若操作仍然进行，写清改变的是哪项安排、避免的是哪种影响；若后句已说清，可删去误导性的概括。'),
    'indirect-operand': (
        '一项用公式给出，差或比的另一项靠代称回指。请核对读者能否确定该量和运算顺序。',
        '从前文确认所指的量，需要时直接写出含两项的式子。原文依据不足时保留为待确认。'),
    'vague-deferred-task': (
        '句尾只提示还有工作要做，读者可能看不出具体要说明、核对或解决什么。',
        '如果这项工作关系到本段结论，写明要核对的问题或条件。若前文已经说清，删去重复的待办提醒。'),
    'indirect-calculation': (
        '这里让算出的量充当执行运算的主体，读者要反过来推断实际的计算步骤。',
        '直接说明计算什么，以及计算时给定哪些量或对哪些量作运算。保留原公式中的条件和作用范围。'),
    'colloquial-comparison': (
        '这处用口语式连问来表达比较，后半句的代价或影响可能没有指明具体所指。',
        '保留原有的比较，用书面陈述写清比较对象和方面。按原文依据区分方法差异、适用条件、局限和可核实的统计代价。'),
    'colloquial-expression': (
        '这处用了口语化的评语、说法或动作描写，可能让读者自行推断具体含义。',
        '根据上下文直接写出实际操作、观察到的表现或无法满足的条件。保留原意、程度和必要限定，依据不足时说明缺少什么。'),
}

PHRASES = {
    'defensive-wording': [
        '并不能证明', '并不证明', '不能证明', '不证明', '并不代表', '并不能代表', '不代表',
        '并不意味着', '并不能意味着', '不意味着', '并不等于', '不等于',
        '并非意味着', '并非证明', '并非代表', '并非意在', '并不意在',
        '不能据此认为', '不能由此认为', '不能据此推断', '不能由此推断',
        '不应被理解为', '不能被理解为', '不宜被解读为', '不应被解读为',
        '这并不是说', '这并非说', '这不是说',
        'does not prove', 'do not prove', 'does not imply', 'do not imply',
        'does not mean', 'do not mean', 'should not be interpreted as',
        'should not be taken to mean', 'does not necessarily imply',
        'does not necessarily mean', 'is not intended to',
    ],
    'stock-phrase': [
        '需要指出的是', '需要强调的是', '需要说明的是', '值得注意的是', '值得强调的是',
        '值得一提的是', '必须指出的是', '应当指出的是', '有必要指出的是',
        '更重要的是', '更为重要的是', '尤其值得注意的是', '尤其值得关注的是',
        '特别值得一提的是',
        '不难看出', '不难发现', '不言而喻', '毋庸置疑', '众所周知', '显而易见的是',
        '由此可见', '由此可知', '可以说', '某种程度上',
        '从某种程度上来说', '在某种程度上而言', '从这个意义上来说', '在这一意义上',
        '本质上而言', '总体而言可以说', '综上所述可以得出', '由此我们不难发现',
        '综上所述', '总而言之', '总的来说', '总的说来', '简而言之', '总体而言',
        '一言以蔽之',
        '学界普遍认为', '普遍认为', '研究者普遍认为',
        '不可否认', '无可否认', '无疑', '有望',
        '具有重要的理论意义和实践价值', '具有重要的现实意义', '奠定了坚实的基础',
        '奠定了坚实基础', '奠定坚实基础', '提供了有力支撑', '提供有力支撑', '提供了全新的视角',
        '引起了广泛关注', '引起广泛关注', '受到广泛关注', '受到了广泛关注',
        '备受关注', '受到越来越多的关注', '吸引了越来越多的关注', '越来越多的关注',
        '越来越多的研究', '越来越多的学者', '广泛关注', '研究热点', '研究热潮',
        '掀起了热潮', '备受青睐', '广受关注', '青睐',
        '已成为研究热点', '成为了研究热点', '热点话题', '飞速发展的今天',
        '快速发展的今天', '日新月异的今天', '当今社会', '当今时代', '时至今日',
        '应运而生', '蓬勃发展', '日新月异', '层出不穷', '与日俱增', '方兴未艾',
        '突飞猛进', '一日千里', '如火如荼', '风起云涌', '大量涌现', '不断涌现',
        '雨后春笋', '如雨后春笋', '前所未有',
        '日益增长', '日益重要', '日趋重要', '日益受到重视', '越来越重要',
        '至关重要', '不可或缺', '发挥着至关重要的作用', '发挥着不可替代的作用',
        '发挥着重要作用', '发挥重要作用', '起到了重要作用', '起到了关键作用',
        '提供了新的思路', '提供了新思路', '开辟了新的途径', '开辟了新途径',
        '极大地推动了', '极大地促进了', '打下了坚实的基础', '打下了坚实基础',
        '打下了良好的基础', '强有力的支撑', '提供了强有力的支撑', '提供了有力保障',
        '注入了强大动力', '注入了强劲动力', '具有重要的理论意义', '具有重要的实践意义',
        '具有重要的指导意义', '具有重要的借鉴意义', '具有一定的参考价值',
        '具有一定的借鉴意义', '提供了有益的参考', '拓宽了研究视野', '开阔了研究视野',
        '指明了方向', '指明了前进的方向', '注入了新的活力', '新鲜血液',
        '注入了新鲜血液', '带来了极大的便利', '提供了极大的便利', '成为可能',
        '提供了可能', '填补了空白', '填补了国内空白', '填补了该领域的空白',
        '丰硕的成果', '密不可分',
        '全面推进', '深入推进', '大力推进', '稳步推进', '方方面面',
        '大势所趋', '势在必行', '迫在眉睫', '刻不容缓', '亟待解决', '亟需解决',
        'it is worth noting that', 'it should be noted that', 'it is important to note that',
        'it should be emphasized that', 'needless to say', 'it goes without saying that',
        'plays a pivotal role', 'paves the way for', 'sheds new light on', 'a paradigm shift',
        'it is worth mentioning that', 'it is imperative to',
        'in conclusion', 'in summary', 'to sum up', 'to summarize', 'to conclude',
        'in a nutshell', 'all in all', 'in light of the above', 'in view of the above',
        'as we all know', 'as is well known', 'it is widely acknowledged that',
        'it is generally believed that', 'it cannot be denied', 'there is no denying that',
        'without a doubt', 'undoubtedly',
        'has attracted increasing attention', 'has attracted growing attention',
        'has attracted considerable attention', 'has attracted widespread attention',
        'has garnered significant attention', 'has garnered considerable attention',
        'has gained increasing attention', 'has received increasing attention',
        'has received considerable attention', 'has become a hot topic',
        'has emerged as a promising', 'has emerged as a powerful',
        'has become increasingly popular', 'has become increasingly important',
        'is becoming increasingly', 'increasingly important',
        'plays a crucial role', 'play a crucial role', 'plays a vital role', 'play a vital role',
        'plays an indispensable role', 'indispensable role', 'of paramount importance',
        'a testament to', 'underscores the importance', 'underscore the importance',
        'underscoring the importance', 'highlighting the importance of',
        'seamless integration', 'seamlessly integrate', 'seamlessly integrates',
        'a myriad of', 'a plethora of', 'a wide array of', 'in the realm of',
        "in today's world", "in today's society", 'in the modern era',
        'rapidly evolving landscape', 'ever-evolving landscape', 'ever-growing',
        'ever-increasing', 'in the digital age', 'in the era of', 'in the age of',
        'opens up new avenues', 'open up new avenues', 'opens new avenues',
        'paving the way for', 'harness the power of', 'harnessing the power of',
        'leverage the power of', 'leveraging the power of',
        'navigate the complexities of', 'navigating the complexities of',
        'delve deeper into', 'with the rapid development of', 'with the development of',
        'with the advancement of', 'with the rapid advancement of',
        'cutting-edge', 'groundbreaking', 'revolutionary', 'unprecedented', 'transformative',
        'tremendous potential', 'immense potential', 'vast potential',
        'a deeper understanding of', 'facilitate a deeper understanding',
        'novel and innovative', 'against this backdrop',
        'bridge the gap', 'bridges the gap', 'bridging the gap', 'fill the gap',
        'fills the gap', 'address this gap', 'addresses this gap',
        'closing the gap', 'lay a solid foundation', 'lays a solid foundation',
        'laying a solid foundation',
        'laid a solid foundation', 'profound impact', 'profound implications',
        'far-reaching implications', 'significant implications',
        'vividly demonstrates', 'vividly illustrates', 'at the heart of',
        'at the forefront of', 'a cornerstone of', 'the potential to revolutionize',
        'revolutionize the way', 'cannot be overstated', 'a major breakthrough',
        'one of the most important', 'one of the most significant', 'one of the key',
    ],
    'awkward-expression': [
        '底层逻辑', '底层叙事', '认知闭环', '逻辑闭环', '方法学抓手', '理论抓手',
        '核心抓手', '关键抓手', '提供抓手', '认知杠杆', '方法论杠杆', '范式跃迁',
        '认知跃迁', '多维赋能', '全面赋能', '深度赋能', '赋能', '抓手', '助力',
        '打造', '深耕', '打法', '玩法', '拉通', '快速迭代', '迭代升级', '底层能力',
        '构建生态', '打造生态', '生态圈', '增长飞轮', '落地生根',
        '双轮驱动', '注入新的活力',
        '注入新活力', '构筑新高地', '打通最后一公里', '形成合力', '颗粒度对齐',
        '进行一个分析', '做一个分析', '进行一个讨论', '进行相关的分析工作',
        '对其进行分析处理', '在这一层面上进行展开', '从多个维度进行全方位',
        '注入新动能', '注入了新动能', '保驾护航', '组合拳', '开创新局面',
        '谱写新篇章', '掀开新篇章', '迈上新台阶', '再上新台阶', '踏上新征程',
        '开启新征程', '焕发新的生机', '焕发新的活力', '大放异彩', '欣欣向荣',
        '长足发展', '长足进步', '插上翅膀', '插上了翅膀', '如虎添翼', '更上一层楼',
        '一帆风顺', '画上了圆满的句号', '画上圆满的句号', '落下帷幕', '拉开帷幕',
        '缓缓拉开帷幕', '徐徐展开', '缓缓展开', '崭露头角',
        '凝心聚力', '再创辉煌', '行稳致远', '砥砺前行', '砥砺奋进', '顶层设计',
        '卡脖子', '提质增效', '做大做强', '做优做强', '首当其冲',
        '国际领先', '国内领先', '国际先进水平', '里程碑',
        '锦上添花', '画龙点睛', '神来之笔', '独树一帜', '独辟蹊径', '别开生面',
        '有条不紊', '娓娓道来', '浓墨重彩', '波澜壮阔', '令人振奋', '令人瞩目',
        '举世瞩目', '熠熠生辉', '冉冉升起', '扬帆起航', '乘风破浪', '多管齐下',
        '双管齐下', '相辅相成', '事半功倍', '齐头并进', '百花齐放', '百家争鸣',
        '息息相关',
        'delve into', 'unlock the potential of', 'a rich tapestry', 'a multifaceted landscape',
        'a holistic lens', 'a robust foundation for future endeavors',
    ],
}

BOUNDARY = re.compile(r'[。！？!?\u2029]|(?<!\d)\.(?=\s|$)|\n[ \t\r]*\n')
PARAGRAPH = re.compile(r'\n[ \t\r]*\n|\u2029')
CONTRASTS = [
    re.compile(r'(?<!是)(?:并\s*)?不是[^。！？!?；;\u2029]{1,180}?而(?:\s*恰恰)?\s*是'),
    re.compile(r'并非[^。！？!?；;\u2029]{1,180}?而(?:\s*恰恰)?\s*是'),
    re.compile(r'与其说[^。！？!?；;\u2029]{1,180}?不如说'),
    re.compile(r'\bnot\b(?!\s+(?:only|just)\b)[^.。！？!?；;\u2029]{1,180}?\bbut\s+(?:rather|instead)\b', re.I),
]

# Cadence templates fixed phrases cannot list: vague triadic parallelism reads as
# a rhythm instead of a measurement, so the whole span is the candidate.
TRIADS = [
    re.compile(r'(?:更|越|最)[\u4e00-\u9fff]{1,6}、(?:更|越|最)[\u4e00-\u9fff]{1,6}、(?:更|越|最)[\u4e00-\u9fff]{1,6}'),
    re.compile(r'\bmore [\w-]{3,}, more [\w-]{3,}, and more [\w-]{3,}\b', re.I),
    re.compile(r'\b\w{3,}er, \w{3,}er, and \w{3,}er\b', re.I),
]

# Rhetorical escalation and the development-opener template: the pattern, not a
# single word, is what the reader trips over.
TEMPLATES = [
    re.compile(r'不仅[^。！？!?；;\u2029]{1,80}?，更'),
    re.compile(r'随着[^。！？!?；;\u2029]{1,30}?的(?:不断|飞速|快速|高速|持续|深入|日益|蓬勃)发展'),
    # A progress-story ending, regardless of the preceding technical subject.
    # Require the temporal marker + completion; neither 至此 nor 完备 alone is
    # a problem (e.g. 证明至此得到矛盾 / 度量空间是完备的).
    re.compile(r'(?:至此|到此|到这里)[ \t\r\n]*(?:(?:已经|均已|都已|已)[ \t\r\n]*)?'
               r'(?:(?:全部|基本)[ \t\r\n]*)?(?:齐备|完备|就绪|完成|完毕)'),
]

# A narrow review signal for sentence openings that cast a requirement,
# condition or assumption as the actor omitting a concrete procedural step.
# Leave explicit condition-setting and genuine waivers of requirements alone.
OMITTED_STEP = re.compile(
    r'\s*(?!(?:在|若|如果|只要|当|根据|按照|基于|借助|通过|使用|采用|利用|凭借|用|'
    r'满足|符合|达到|遵循|遵守|设定|改变|调整|放宽|取消|移除|假定|假设|要求|规定))'
    r'([\u4e00-\u9fff]{1,16}?(?:要求|条件|假设|约束|准则|规范|标准|限制)\s*'
    r'(?:本身\s*)?(?:也|仍|就)?\s*(?:可以|能够|能|可)?\s*(?:直接\s*)?'
    r'(?:绕[开过]|跳过|略过|略去|省去|省略|免去)\s*'
    r'[\u4e00-\u9fff]{0,18}?(?:筛选|验证|审查|复核|校准|校正|预处理|分层|抽样|'
    r'匹配|计算|检查|检验|估计|步骤|流程|环节|过程)(?:本身|这一步)?'
    r'(?:[ \t]*(?:[。！？!?]|\.(?=\s|$))|(?=\s*(?:[，,；;：:]|$))))'
)

INDIRECT_OPERAND = re.compile(
    r'(?:与|和|同)[ \t]*(?:同一(?:个|项)?|前者|后者|上述|前述|该|此)'
    r'[\u4e00-\u9fff]{0,14}?(?:之|的)(?:差值?|比值?|商)'
    r'(?=[ \t]*(?:[，,；;。！？!?、）)]|$))'
)

CLAUSE_BREAK = re.compile(r'[，,；;：:]')
DEFERRED_TASK = re.compile(
    r'(?:^|[，,；;：:])\s*(?P<task>(?:仍|还|尚)?[ \t]*'
    r'(?:需要|需|须|应当|应|有待)[ \t]*(?:另行|另外|单独|进一步|后续)[ \t]*'
    r'(?:表述|描述|说明|讨论|分析|考虑|处理|研究|验证|检验|证明|推导|论证|明确))'
    r'(?=\s*(?:[。！？!?.]|$))'
)
EXPLICIT_TASK = re.compile(r'是否|能否|可否|如何|为何|怎样|何时|多少|多大|哪[个位些种]|什么|[？?]')
TASK_TOPIC = re.compile(r'^(?:对(?:于)?|关于|至于|针对)')

# In the plain style, flag a computed quantity as the apparent actor of an
# operation. The same terms are unobjectionable in a direct instruction.
RESULT_AS_ACTOR = re.compile(
    r'(?:^|[，,；;：:])\s*(?P<task>'
    r'(?:估计量|估计值|点估计|预测值|方差|标准误|偏差|位移|误差|区间|统计量|指标|概率|得分)'
    r'[ \t]*(?:还|仍|均|也)?(?:需要|要|需|须|应)[ \t]*(?:分别|进一步)?[ \t]*'
    r'对[^，,；;。！？!?\u2029]{1,60}?(?:取条件|条件化|求导|求期望|积分|标准化|加权平均|作校正))'
    r'(?=\s*(?:[，,；;。！？!?]|$))'
)

# Signal the paired conversational wording, including in a sentence that
# serves a legitimate structural purpose. Cost terminology alone is valid.
COLLOQUIAL_COMPARISON = re.compile(
    r'(?:各自\s*)?(?:改了(?:什么|哪些地方)|做了哪些改动|改动了哪些环节|动了哪里|'
    r'解决了(?:什么|哪些)问题|省(?:下)?了什么)'
    r'(?:\s*[、，,；;]\s*(?:又\s*)?|\s*又\s*)'
    r'(?: (?:留下|(?:要|得)?付出|(?:要|得)?承担)(?:了)?\s*(?:什么|哪些)代价'
    r' | (?:会|还会)?(?:带来|留下)(?:了)?\s*(?:什么|哪些)(?:麻烦|隐患)'
    r' | (?:会|要|得)?(?:牺牲|舍掉)(?:了)?\s*(?:什么|哪些东西))'
    r'(?=\s*(?:[。！？!?]|$))', re.X,
)

# Match distinctive spoken predicates in context, not isolated everyday
# words. For borderline cases the manuscript review uses the whole passage.
COLLOQUIAL_EXPRESSION = re.compile(
    r'(?:说白了|说穿了|说到底|讲白了|往简单了说)(?=\s*[，,：:])'
    r'|(?:容易|经常|可能|往往|就会)\s*(?:掉链子|吃亏|踩坑|拖后腿|帮倒忙)'
    r'|(?:估计(?:量|值)?|算法|模型|方法|区间)\s*(?:就|也|仍)?\s*(?:顶不住|不太顶得住|扛不住)'
    r'|(?:把|将)\s*(?:结果|估计值|数据|参数|系数)\s*(?:塞进|塞回)(?:原|新|同一|这个|该)?(?:模型|方程|算法)'
    r'|另算(?=\s*(?:[，,、；;。！？!?）)]|$))'
    r'|\b(?:comes?\s+with\s+a\s+catch|long\s+story\s+short)\b', re.I,
)

REGISTER_QUOTATIONS = re.compile(r'“[^”\n]+”|‘[^’\n]+’|"[^"\n]+"|``[^\n]+?\'\'|(?m:^[ \t]*>[^\n]*)')

# Closed categories for the full-document expression review: they describe the
# reading problem, never who or what wrote the text.
AI_KINDS = {
    'translation-flavor': '翻译腔搭配',
    'narrative-pacing': '叙事化节奏',
    'off-register': '语域错位',
    'semantic-mismatch': '语义搭配与概括失准',
    'argument-clarity': '问题或论证关系不清',
    'unnecessary-term': '不必要的术语',
    'typo': '错别字或拼写错误',
    'factual-conflict': '陈述与依据冲突',
}
PROOFREADING_KINDS = {'typo', 'factual-conflict'}

# Long manuscripts are reviewed segment by segment; a cap per segment keeps the
# model reporting its strongest evidence instead of diluting the list.
AI_PHRASES_PER_SEGMENT = 15


def validate_phrase_review(value):
    """Strict schema for the AI expression-review file; malformed input fails."""
    if (not isinstance(value, dict) or set(value) - {'phrases', 'reviewId', 'segments'}
            or not isinstance(value.get('phrases'), list)):
        raise ValueError('Expression review must be an object with a phrases array')
    if 'reviewId' in value and (not isinstance(value['reviewId'], str) or not value['reviewId'].strip()):
        raise ValueError('Expression reviewId must be a nonempty string')
    segments = validate_review_segments(value) if 'segments' in value else None
    if len(value['phrases']) > 1000:
        raise ValueError('Expression review supports at most 1000 phrases')
    covered = {}
    for entry in value['phrases']:
        if not isinstance(entry, dict) or set(entry) - {'phrase', 'kind', 'reason', 'suggestion', 'segment'}:
            raise ValueError('Each expression entry supports phrase, kind, reason, suggestion and segment only')
        for field, limit in (('phrase', 500), ('reason', 600), ('suggestion', 600)):
            text = entry.get(field)
            if not isinstance(text, str) or not text.strip() or '\n' in text or '\r' in text:
                raise ValueError(f'Expression {field} must be a nonempty single-line string')
            if len(text) > limit:
                raise ValueError(f'Expression {field} exceeds {limit} characters')
        if entry['kind'] not in AI_KINDS:
            raise ValueError(f"Expression kind must be one of {', '.join(AI_KINDS)}")
        if segments is not None:
            if not isinstance(entry.get('segment'), str) or not entry['segment'].strip():
                raise ValueError('Segmented expression review requires a segment id on every phrase')
            if entry['segment'] not in {row['id'] for row in segments}:
                raise ValueError('Expression segment must name an entry in the segments array')
            covered[entry['segment']] = covered.get(entry['segment'], 0) + 1
    for segment, count in covered.items():
        if count > AI_PHRASES_PER_SEGMENT:
            raise ValueError(f'Expression review segment {segment} exceeds {AI_PHRASES_PER_SEGMENT} phrases')
    return value['phrases']


def dedupe_phrases(entries):
    """Retain independent proofreading issues alongside style feedback."""
    seen = set()
    unique = []
    for entry in entries:
        kind = entry['kind'] if entry['kind'] in PROOFREADING_KINDS else 'wording'
        key = (entry.get('segment', ''), re.sub(r'\s+', ' ', entry['phrase']).strip().casefold(), kind)
        if key in seen:
            continue
        seen.add(key)
        unique.append(entry)
    return unique


def phrase_pattern(phrase):
    if re.search(r'[A-Za-z]', phrase):
        return re.compile(r'(?<![A-Za-z])' + r'\s+'.join(map(re.escape, phrase.split())) + r'(?![A-Za-z])', re.I)
    return re.compile(re.escape(phrase))


PATTERNS = {kind: [phrase_pattern(term) for term in sorted(terms, key=len, reverse=True)]
            for kind, terms in PHRASES.items()}
PATTERNS['stock-phrase'] += TEMPLATES
PATTERNS['awkward-expression'] += TRIADS


def spans(text):
    start = 0
    for match in BOUNDARY.finditer(text):
        yield start, match.end()
        start = match.end()
    if start < len(text):
        yield start, len(text)


def readable(text):
    return re.sub(r'\s+', ' ', text).strip()


def deferred_task_span(raw, text, start, end, previous):
    match = DEFERRED_TASK.search(text[start:end])
    if not match:
        return None
    a = start + match.start('task')
    b = start + match.end('task')
    before = readable(text[start:start + match.start()])
    topic = CLAUSE_BREAK.split(before or previous)[-1].strip()
    # A leading topic or an explicit question can supply the task. Inline
    # formulas masked by the prose reader can also supply a subject or object.
    if (EXPLICIT_TASK.search(topic) or TASK_TOPIC.match(topic)
            or (not before and MATH.search(raw, start, a)) or MATH.search(raw, b, end)):
        return None
    return a, b


def ai_phrase_findings(text, raw, sentences, paragraph_starts, entries, occupied,
                       project=None, review_segments=()):
    """Expand reviewed excerpts into one candidate per verified occurrence.

    The review file is evidence, not truth: an excerpt that no longer occurs in
    the visible prose is stale and dropped. Skip wording candidates fully
    covered by a local rule, while retaining independent proofreading issues.
    """
    rows = []
    sentence_starts = [start for start, _ in sentences]
    segments = {row['id']: row for row in review_segments}
    for entry in entries:
        segment = segments.get(entry.get('segment'))
        for match in matches(text, raw, entry['phrase']):
            if entry['kind'] not in PROOFREADING_KINDS and any(a <= match.start() and match.end() <= b for a, b in occupied):
                continue
            at = bisect_right(sentence_starts, match.start()) - 1
            if at < 0 or not (sentences[at][0] <= match.start() < sentences[at][1]):
                continue
            last = bisect_right(sentence_starts, match.end() - 1) - 1
            line = text.count('\n', 0, match.start()) + 1
            end_line = text.count('\n', 0, match.end() - 1) + 1
            token = readable(match[0])
            if segment and project:
                first_file, first_line = project.location(line, token)
                last_file, last_line = project.location(end_line)
                if (first_file != segment['file'] or last_file != segment['file']
                        or not segment['line'] <= first_line <= last_line <= segment['endLine']):
                    continue
            start, end = sentences[at][0], sentences[last][1]
            left = max(start, match.start() - 180)
            right = min(end, max(match.end() + 180, match.start() + 300))
            context = readable(text[left:right])
            if left > start:
                context = '…' + context
            if right < end:
                context += '…'
            rows.append({
                'kind': entry['kind'],
                'line': line, 'endLine': end_line,
                'token': token, 'text': context,
                'severity': 'review', 'flags': ['ai-expression'],
                'message': entry['reason'], 'suggestion': entry['suggestion'],
                'metrics': {
                    'paragraph': bisect_right(paragraph_starts, match.start()),
                    'before': readable(text[sentences[at - 1][0]:start])[-180:] if at else '',
                    'after': readable(text[end:sentences[last + 1][1]])[:180] if last + 1 < len(sentences) else '',
                    'origin': 'ai-review', 'segment': entry.get('segment', ''),
                },
            })
    return rows


def audit(raw: str, path: str, skip_defensive=False, skip_contrast=False,
          skip_stock=False, skip_awkward=False, ai_phrases=None, *, project=None,
          review_segments=(), writing_style='plain') -> dict:
    text = prose_source(raw, path, display_boundary=True)
    text = re.sub(r'<!--.*?-->', lambda m: blank(m[0]), text, flags=re.S)
    # Only GFM tables with an explicit divider count as table data; a pipe in
    # ordinary prose does not exclude the surrounding sentence.
    lines = list(re.finditer(r'(?m)^.*$', text))
    for index in range(1, len(lines)):
        if '|' not in lines[index - 1][0] or not re.fullmatch(
                r'\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*', lines[index][0]):
            continue
        end = index + 1
        while end < len(lines) and '|' in lines[end][0] and lines[end][0].strip():
            end += 1
        a, b = lines[index - 1].start(), lines[end - 1].end()
        replacement = blank(text[a:b])
        text = text[:a] + HARD_BREAK + replacement[1:] + text[b:]
    disabled = {'defensive-wording': skip_defensive, 'stock-phrase': skip_stock,
                'awkward-expression': skip_awkward}
    # The prose mask retains offsets; an actual formula must end just before
    # the referring phrase. Ordinary back-references remain contextual checks.
    notated = None
    if INDIRECT_OPERAND.search(text) or '不等于' in text:
        notated = notation_source(raw, path)
    formula_ends = set()
    if not skip_awkward and INDIRECT_OPERAND.search(text) and notated is not None:
        formula_ends = {match.end() for match in MATH.finditer(notated)}
    sentences = [(a, b) for a, b in spans(text) if text[a:b].strip()]
    paragraph_starts = [0, *(m.end() for m in PARAGRAPH.finditer(text))]
    register_quotes = [match.span() for match in REGISTER_QUOTATIONS.finditer(text)] if not skip_awkward else []
    findings = []
    occupied = []
    for at, (start, end) in enumerate(sentences):
        found = []
        for kind, patterns in PATTERNS.items():
            if disabled[kind]:
                continue
            for pattern in patterns:
                for match in pattern.finditer(text, start, end):
                    if any(match.start() < b and a < match.end() for a, b, _ in found):
                        continue
                    if kind == 'defensive-wording' and match[0] in {'并不等于', '不等于'}:
                        before_raw = (notated or raw)[max(start, match.start() - 24):match.start()]
                        after_raw = (notated or raw)[match.end():min(end, match.end() + 24)]
                        if (re.search(r'(?:\$|\\\)|\d|零|常数)\s*$', before_raw)
                                or re.match(r'^\s*(?:\$|\\\(|[+-]?\d|零|常数|null\b)', after_raw, re.I)):
                            continue
                    found.append((match.start(), match.end(), kind))
        if not skip_awkward:
            match = OMITTED_STEP.match(text, start, end)
            if match:
                found.append((*match.span(1), 'semantic-mismatch'))
            for kind, pattern in (('colloquial-comparison', COLLOQUIAL_COMPARISON),
                                  ('colloquial-expression', COLLOQUIAL_EXPRESSION)):
                for match in pattern.finditer(text, start, end):
                    a, b = match.span()
                    if not any(left <= a and b <= right for left, right in register_quotes):
                        found.append((a, b, kind))
            if writing_style == 'plain':
                for match in RESULT_AS_ACTOR.finditer(text[start:end]):
                    a, b = match.span('task')
                    found.append((start + a, start + b, 'indirect-calculation'))
        if not skip_stock:
            previous = ''
            if at and not PARAGRAPH.search(text, sentences[at - 1][1], start):
                previous = text[sentences[at - 1][0]:sentences[at - 1][1]]
            span = deferred_task_span(raw, text, start, end, previous)
            if span:
                found.append((*span, 'vague-deferred-task'))
        if formula_ends:
            for match in INDIRECT_OPERAND.finditer(text, start, end):
                formula_end = match.start()
                while formula_end > start and raw[formula_end - 1] in ' \t':
                    formula_end -= 1
                if formula_end in formula_ends:
                    found.append((*match.span(), 'indirect-operand'))
        if not skip_contrast:
            for pattern in CONTRASTS:
                for match in pattern.finditer(text, start, end):
                    if any(kind == 'contrast-template' and match.start() < b and a < match.end()
                           for a, b, kind in found):
                        continue
                    found.append((match.start(), match.end(), 'contrast-template'))
        for a, b, kind in sorted(found):
            # Keep the matched expression in view even in an oversized sentence.
            left, right = max(start, a - 180), min(end, max(b + 180, a + 300))
            # Keep an inline operand visible in a finding about its use.
            excerpt = raw[a:b] if kind == 'indirect-calculation' else text[a:b]
            context = readable(text[left:a] + excerpt + text[b:right])
            if left > start:
                context = '…' + context
            if right < end:
                context += '…'
            reason, suggestion = GUIDANCE[kind]
            occupied.append((a, b))
            findings.append({
                'kind': kind, 'line': text.count('\n', 0, a) + 1,
                'endLine': text.count('\n', 0, b - 1) + 1,
                'token': readable(excerpt), 'text': context,
                'severity': 'review', 'flags': ['phrase-candidate'],
                'message': reason, 'suggestion': suggestion,
                'metrics': {
                    'paragraph': bisect_right(paragraph_starts, a),
                    'before': readable(text[sentences[at - 1][0]:start])[-180:] if at else '',
                    'after': readable(text[end:sentences[at + 1][1]])[:180] if at + 1 < len(sentences) else '',
                },
            })
    reviewed = ai_phrase_findings(text, raw, sentences, paragraph_starts,
                                  dedupe_phrases(ai_phrases or []), occupied, project, review_segments)
    findings.extend(reviewed)
    counts = Counter(row['metrics']['paragraph'] for row in findings if row['kind'] == 'defensive-wording')
    for row in findings:
        if row['kind'] == 'defensive-wording':
            count = counts[row['metrics']['paragraph']]
            row['metrics']['paragraphCount'] = count
            if count > 1:
                row['message'] += f' 同一段出现了 {count} 处这类说明，看看能否合并。'
    report = report_payload(path, findings, {
        'sentences': len(sentences), 'byKind': dict(Counter(row['kind'] for row in findings)),
        'aiPhrases': len(reviewed),
        'method': 'phrase-review', 'language': 'Chinese and English',
    }, scope_limited=source_scope(raw))
    report['kind'] = 'plain-language'
    return report


def render(report, path):
    lines = [f'Plain language audit: {path}', f"Candidates: {report['candidateCount']}",
             '检查防御性说明、刻意转折、套话、生硬表达和典型主谓错配，并核验全文 AI 复核给出的候选。'
             '逐条结合上下文判断，不用于认定 AI 写作。']
    for row in report['findings']:
        lines.extend([f"[CHECK] {row.get('file', path)}:L{row['line']} {row['token']}",
                      '  原句：' + row['text'], '  原因：' + row['message'],
                      '  修改方向：' + row['suggestion']])
        if row['metrics'].get('origin') == 'ai-review':
            lines.append('  类别：' + AI_KINDS[row['kind']] + '（全文表达复核候选，仍需逐条复核）')
    if not report['candidateCount']:
        lines.append('[PASS] 没有命中已列出的表达；其他绕口或不清楚的句子仍需通读。')
    if report['summary'].get('uncoveredSegments'):
        lines.append("[INFO] 全文表达复核未覆盖段：" + '、'.join(report['summary']['uncoveredSegments'])
                     + '；这些段落尚未经本轮通读。')
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file')
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--writing-style', choices=('plain', 'formal'), default='plain')
    for name in ['defensive', 'contrast', 'stock', 'awkward']:
        parser.add_argument('--skip-' + name, action='store_true')
    args = parser.parse_args()
    try:
        document = load_project(args.file)
        ai_phrases, states, review_id = [], [], ''
        review_segments = document.review_segments()
        coverage, uncovered = [], [row['id'] for row in review_segments]
        review_file = Path(args.file).absolute().parent / '.academic-writing-plain.json'
        if review_file.exists():
            data = review_file.read_bytes()
            if len(data) > 1_000_000:
                raise ValueError('Expression review exceeds 1 MB')
            value = json.loads(data.decode('utf-8-sig'))
            ai_phrases = validate_phrase_review(value)
            states.append({'path': str(review_file.absolute()), 'hash': sha256(data).hexdigest()})
            review_id = value.get('reviewId', '')
            coverage, uncovered = review_coverage(value.get('segments', []), review_segments)
            if 'segments' in value:
                covered = {row['id'] for row in coverage}
                ai_phrases = [row for row in ai_phrases if row.get('segment') in covered]
        report = audit(document.text, args.file, args.skip_defensive, args.skip_contrast,
                       args.skip_stock, args.skip_awkward, ai_phrases=ai_phrases,
                       project=document, review_segments=review_segments, writing_style=args.writing_style)
        report['summary']['plainReviewId'] = review_id
        report['summary']['plainCoverage'] = coverage
        report['summary']['uncoveredSegments'] = uncovered
        report['summary']['reviewSegments'] = review_segments
        document.sources.extend(states)
        document.map_report(report)
    except (OSError, UnicodeError, ValueError) as error:
        print(f'Cannot audit {args.file}: {error}', file=sys.stderr)
        return 2
    output = render(report, args.file)
    print(json.dumps({'output': output, 'audit': report}, ensure_ascii=False) if args.json else output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
