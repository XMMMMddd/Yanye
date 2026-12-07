"""Import author guidelines and validate source-bound AI journal findings."""
from __future__ import annotations

import argparse
from hashlib import sha256
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile
from xml.etree import ElementTree

from audit_source import prose_source
from semantic_terms import matches

MAX_BYTES = 2_000_000
MAX_TEXT = 500_000


def digest(data):
    return sha256(data).hexdigest()


def norm(value):
    return re.sub(r'\s+', ' ', value).strip()


class HTMLText(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts, self.hidden = [], 0

    def handle_starttag(self, tag, attrs):
        if tag in ('script', 'style', 'noscript'):
            self.hidden += 1
        if tag in ('p', 'div', 'br', 'li', 'h1', 'h2', 'h3', 'h4', 'tr'):
            self.parts.append('\n')

    def handle_endtag(self, tag):
        if tag in ('script', 'style', 'noscript'):
            self.hidden = max(0, self.hidden - 1)
        if tag in ('p', 'div', 'li', 'h1', 'h2', 'h3', 'h4', 'tr'):
            self.parts.append('\n')

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def extract(path, format_name):
    path = Path(path)
    if path.stat().st_size > MAX_BYTES:
        raise ValueError('Guideline files must be no larger than 2 MB')
    if format_name == 'docx':
        with zipfile.ZipFile(path) as archive:
            info = archive.getinfo('word/document.xml')
            if info.file_size > 8_000_000:
                raise ValueError('Guideline document is too large when expanded')
            root = ElementTree.fromstring(archive.read(info))
        ns = {'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'}
        text = '\n'.join(''.join(p.itertext()) for p in root.findall('.//w:p', ns))
    elif format_name == 'pdf':
        if shutil.which('pdftotext'):
            result = subprocess.run(['pdftotext', '-layout', str(path), '-'], capture_output=True,
                                    timeout=30, check=True)
            text = result.stdout.decode('utf-8')
        else:
            try:
                from pypdf import PdfReader
            except ImportError as exc:
                raise ValueError('PDF text extraction needs pdftotext or pypdf; paste the guideline text instead') from exc
            text = '\f'.join(page.extract_text() or '' for page in PdfReader(path).pages)
        text = '\n'.join(f'[Page {index}]\n{page}' for index, page in enumerate(text.split('\f'), 1) if page.strip())
    else:
        text = path.read_text(encoding='utf-8-sig')
        if format_name in ('html', 'htm'):
            parser = HTMLText()
            parser.feed(text)
            text = ''.join(parser.parts)
    text = re.sub(r'\n[ \t]*\n(?:[ \t]*\n)+', '\n\n', text).strip()
    if not text or len(text) > MAX_TEXT or '\0' in text:
        raise ValueError('Guideline must contain readable text (maximum 500000 characters); scanned PDFs need OCR or pasted text')
    return text


def read_guideline(path):
    path = Path(path).absolute()
    if path.stat().st_size > MAX_BYTES:
        raise ValueError('Guideline snapshot exceeds 2 MB')
    raw = path.read_bytes()
    value = json.loads(raw.decode('utf-8-sig'))
    if not isinstance(value, dict) or value.get('version') != 1:
        raise ValueError('Use an imported guideline snapshot, not a journal-rule profile')
    states = [{'path': str(path), 'hash': digest(raw)}]
    for name, key in [('originalPath', 'originalHash'), ('textPath', 'textHash')]:
        target = Path(value[name])
        if not target.is_file() or target.stat().st_size > MAX_BYTES:
            raise ValueError('Guideline source is missing or too large')
        data = target.read_bytes()
        if digest(data) != value[key]:
            raise ValueError('Guideline source changed; import it again')
        states.append({'path': str(target), 'hash': value[key]})
    text = Path(value['textPath']).read_text(encoding='utf-8')
    if not text.strip() or len(text) > MAX_TEXT:
        raise ValueError('Guideline text is empty or too large')
    return {**value, 'path': str(path)}, text, states


def journal_source_hash(states, article_type):
    return digest(json.dumps({'sources': states, 'articleType': article_type}, sort_keys=True).encode())


def apply_review(document, report, guideline_path='', article_type='', profile_path=''):
    """Return summary and source states; never call a model or edit a manuscript."""
    summary = {'sourceFiles': document.files, 'journalGuideline': None, 'journalRules': [],
               'aiDetectionReviewId': '', 'aiDetectionCoverage': [], 'aiDetectionStored': False,
               'aiDetectionUncovered': [], 'journalUnverified': 0}
    states = list(document.sources)
    if not guideline_path:
        return summary, states
    try:
        guide, text, guide_states = read_guideline(guideline_path)
        states.extend(guide_states)
        if profile_path:
            path = Path(profile_path).absolute()
            states.append({'path': str(path), 'hash': digest(path.read_bytes())})
        source_hash = journal_source_hash(states, article_type)
        summary.update(journalGuideline={key: guide[key] for key in ('path', 'name', 'origin', 'originalPath', 'textPath', 'textHash')},
                       journalArticleType=article_type, journalSourceHash=source_hash)
        result_path = document.path.parent / f'.academic-writing-{document.path.name}-journal-guidelines-ai.json'
        summary['journalResultPath'] = str(result_path)
        if not result_path.exists():
            return summary, states
        summary.update(aiDetectionStored=True, aiDetectionUncovered=['journal-document'])
        if result_path.stat().st_size > MAX_BYTES:
            raise ValueError('Journal AI result exceeds 2 MB')
        data = result_path.read_bytes()
        states.append({'path': str(result_path), 'hash': digest(data)})
        value = json.loads(data.decode('utf-8-sig'))
        if not isinstance(value, dict) or set(value) != {'path', 'reviewId', 'sourceHash', 'readFiles', 'guidelineRead', 'rules', 'findings'}:
            raise ValueError('Invalid journal AI result schema')
        if value['path'] != str(document.path) or value['sourceHash'] != source_hash:
            return summary, states
        if (not isinstance(value['reviewId'], str) or not value['reviewId'].strip()
                or value['guidelineRead'] is not True or not isinstance(value['readFiles'], list)
                or any(not isinstance(item, str) for item in value['readFiles'])
                or set(value['readFiles']) != set(document.files)):
            raise ValueError('Journal AI completion requires the current guideline and all manuscript files')
        rules, findings = value['rules'], value['findings']
        if not isinstance(rules, list) or not 1 <= len(rules) <= 200 or not isinstance(findings, list) or len(findings) > 1000:
            raise ValueError('Journal AI result needs 1–200 source-backed requirements and at most 1000 findings')
        by_id = {}
        for rule in rules:
            if not isinstance(rule, dict) or set(rule) != {'id', 'quote', 'location', 'verdict', 'reason'}:
                raise ValueError('Each guideline rule needs id, quote, location, verdict and reason')
            for key, limit in [('id', 100), ('quote', 2000), ('location', 500), ('reason', 2000)]:
                if not isinstance(rule[key], str) or not rule[key].strip() or len(rule[key]) > limit:
                    raise ValueError('Invalid guideline requirement field')
            if rule['id'] in by_id or rule['verdict'] not in ('pass', 'candidate', 'unverified', 'not-applicable'):
                raise ValueError('Guideline ids must be unique and verdicts explicit')
            if norm(rule['quote']) not in norm(text):
                raise ValueError('Guideline requirement quote does not occur in the imported source')
            by_id[rule['id']] = rule
        body = prose_source(document.text, str(document.path), remove_headings=False)
        verified, seen, used = [], set(), set()
        for entry in findings:
            if not isinstance(entry, dict) or set(entry) != {'ruleId', 'file', 'line', 'anchor', 'reason', 'suggestion'}:
                raise ValueError('Invalid journal finding fields')
            rule = by_id.get(entry['ruleId'])
            if rule is None or rule['verdict'] != 'candidate' or entry['file'] not in document.files:
                raise ValueError('Journal finding must reference a candidate requirement and a manuscript file')
            if type(entry['line']) is not int or entry['line'] < 0:
                raise ValueError('Journal finding line must be nonnegative')
            for key, limit in [('anchor', 1000), ('reason', 2000), ('suggestion', 1000)]:
                if not isinstance(entry[key], str) or len(entry[key]) > limit or (key != 'anchor' and not entry[key].strip()):
                    raise ValueError('Invalid journal finding evidence')
            if entry['line'] == 0:
                if entry['anchor'] or entry['file'] != str(document.path):
                    raise ValueError('A missing-item finding uses the main file, line 0 and an empty anchor')
            else:
                if not entry['anchor'].strip():
                    raise ValueError('A located journal finding needs a nonempty quote')
                located = []
                for match in matches(body, document.text, entry['anchor']):
                    line = body.count('\n', 0, match.start()) + 1
                    if norm(match[0]) == norm(entry['anchor']) and document.location(line) == (entry['file'], entry['line']):
                        located.append(match)
                if len(located) != 1:
                    raise ValueError('Journal finding quote does not uniquely match its manuscript location')
            identity = (entry['ruleId'], entry['file'], entry['line'], entry['anchor'])
            if identity in seen:
                continue
            seen.add(identity)
            used.add(entry['ruleId'])
            verified.append({'file': entry['file'], 'line': entry['line'], 'rule': 'journal-guideline',
                             'message': entry['reason'], 'snippet': entry['anchor'], 'suggestion': entry['suggestion'],
                             'guidelineQuote': rule['quote'], 'guidelineLocation': rule['location']})
        if any(rule['verdict'] == 'candidate' and rule['id'] not in used for rule in rules):
            raise ValueError('Each candidate requirement needs a saved manuscript finding')
        report['findings'].extend(verified)
        report['candidateCount'] += len(verified)
        summary.update(aiDetectionReviewId=value['reviewId'], aiDetectionUncovered=[],
                       aiDetectionCoverage=[{'id': 'journal-document', 'reviewId': value['reviewId'], 'count': len(verified)}],
                       journalRules=rules, journalUnverified=sum(rule['verdict'] == 'unverified' for rule in rules))
    except (OSError, UnicodeError, ValueError, KeyError, TypeError) as error:
        summary['journalGuidelineError'] = str(error)
    return summary, states


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('file')
    parser.add_argument('--format', required=True, choices=['txt', 'md', 'html', 'htm', 'docx', 'pdf'])
    args = parser.parse_args()
    try:
        print(json.dumps({'text': extract(args.file, args.format)}, ensure_ascii=False))
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
