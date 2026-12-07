"""Candidate full forms, never implicit abbreviation definitions.

Built-in pairs cover common research terms. Linked official zh/en pairs extend
the lookup through English initials; a match still needs contextual review.
Only names actually present in the same manuscript domain are evidence.
"""
import json
from hashlib import sha256
from pathlib import Path
import re

from official_terms import validate_entries


BUILTIN_FORMS = {
    'RCT': ['随机对照试验', '随机对照研究', 'randomized controlled trial', 'randomised controlled trial'],
    'SOP': ['标准操作规程', '标准化操作流程', '标准操作程序', 'standard operating procedure'],
    'SNP': ['单核苷酸多态性', 'single nucleotide polymorphism'],
    'GWAS': ['全基因组关联研究', 'genome-wide association study'],
    'MR': ['孟德尔随机化', '孟德尔随机化研究', 'Mendelian randomization', 'Mendelian randomisation'],
    'IV': ['工具变量', 'instrumental variable'],
    'CI': ['置信区间', 'confidence interval'],
    'SD': ['标准差', 'standard deviation'],
    'OR': ['比值比', '优势比', 'odds ratio'],
    'RR': ['相对危险度', '相对风险', 'relative risk', 'risk ratio'],
    'HR': ['风险比', 'hazard ratio'],
    'BMI': ['体质指数', '身体质量指数', 'body mass index'],
    'QOL': ['生活质量', 'quality of life'],
    'ADL': ['日常生活活动', 'activities of daily living'],
    'ITT': ['意向性分析', '意向性治疗分析', 'intention-to-treat'],
}


def initialisms(full):
    """Conservative initials (including hyphens and optional function words)."""
    words = re.findall(r"[A-Za-z]+(?:[-‐‑–][A-Za-z]+)*", full)
    if not 2 <= len(words) <= 12:
        return set()
    states = {''}
    for word in words:
        parts = re.split(r'[-‐‑–]', word)
        choices = {word[0].upper(), ''.join(part[0].upper() for part in parts)}
        if word.lower() in {'of', 'the', 'and', 'a', 'an', 'for', 'in', 'on', 'to', 'with', 'by'}:
            choices.add('')
        states = {prefix + choice for prefix in states for choice in choices
                  if len(prefix + choice) <= 20}
        if len(states) > 256:
            return set()
    return states


def full_form_index(tokens, entries=()):
    index = {token: list(BUILTIN_FORMS.get(token, [])) for token in tokens}
    for entry in entries:
        english = entry.get('en', '').strip()
        for token in tokens & initialisms(english):
            index[token].extend(form.strip() for form in (entry.get('zh', ''), english) if form.strip())
    return {token: list(dict.fromkeys(forms)) for token, forms in index.items()}


def load_banks(paths):
    """Read official pairs only, leaving legacy/AI review hypotheses unused."""
    entries, states, seen = [], [], set()
    for path in paths:
        path = Path(path).absolute()
        if str(path) in seen:
            continue
        seen.add(str(path))
        data = path.read_bytes()
        if len(data) > 2_000_000:
            raise ValueError('Glossary exceeds 2 MB')
        value = json.loads(data.decode('utf-8-sig'))
        if not isinstance(value, dict) or not isinstance(value.get('terms'), list):
            raise ValueError('Glossary must be an object with a terms array')
        if len(value['terms']) > 5000:
            raise ValueError('Glossary supports at most 5000 terms')
        states.append({'path': str(path), 'hash': sha256(data).hexdigest()})
        if value.get('reviewId'):
            continue
        pairs = [entry for entry in value['terms']
                 if isinstance(entry, dict) and ('zh' in entry or 'en' in entry)]
        validate_entries(pairs)
        for pair in pairs:
            if pair not in entries:
                entries.append(pair)
    return entries, states
