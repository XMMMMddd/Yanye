#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 path/to/main.tex" >&2
  exit 2
fi

file=$1
if [[ ! -f "$file" ]]; then
  echo "File not found: $file" >&2
  exit 2
fi

if ! command -v rg >/dev/null 2>&1; then
  echo "This audit requires rg (ripgrep)." >&2
  exit 2
fi

script_dir=$(cd -- "$(dirname -- "$0")" && pwd)

scan() {
  local title=$1
  local pattern=$2
  echo
  echo "[$title]"
  rg -n --pcre2 "$pattern" "$file" || true
}

run_checker() {
  local title=$1
  local script=$2
  shift 2
  echo
  echo "[$title]"
  if command -v python3 >/dev/null 2>&1 && [[ -f "$script_dir/$script" ]]; then
    python3 "$script_dir/$script" "$file" "$@" || true
  else
    echo "  skipped: python3 or $script unavailable"
  fi
}

echo "Auditing: $file"
echo "Matches are review candidates; inspect English text, paths, labels, and citation keys before editing."

scan "Statistical terminology" 'p值|统计功效|统计效能|α错误|覆盖水平|效应大小|因果影响|逻辑回归|逻辑斯谛回归'
scan "Genetics and family terminology" '后代|变异-协方差|遗传率|基因型填充|SNP芯片|复杂特征|基因变异|对偶基因|遗传型|表现型|遗传培育效应'
scan "Nuisance parameter preference" '滋扰参数|非目标参数'
echo
echo "[Plural abbreviations in Chinese context]"
perl -CS -pe 's{图片/[^{}]*}{}g; s/^%%.*$//' "$file" \
  | rg -n --pcre2 '个\s*(?:SNPs|IVs)|(?:SNPs|IVs)\s*(?:的|为|作为|均|中|数量|集合|效应|筛选|存在|无效|有效|之间)' \
  || true
scan "Unbraced bold commands" '\\(?:mathbf|bm)(?!\{)\s*(?:\\[A-Za-z]+|[A-Za-z])'
scan "Matrix or vector font mismatch" '\\bm\{(?:\\Sigma|\\Omega|A|K|C|V|I)\}|\\mathbf\{(?:\\beta|\\gamma|\\eta|\\delta|e|r|s|l|phi|pi|theta|b)\}'
scan "Suspicious zero type" '\\Cov\([^\n]+\)=\\bm\{0\}|\\Var\([^\n]+\)=\\mathbf\{0\}(?!_)'
scan "Inline environment starts" '.+\\begin\{(?:align\*?|equation\*?|algorithm|enumerate)\}'
scan "Repeated or broken punctuation" '的的|了了|并且并|以及以及|因此因此|从而从而|，。|。。|，，|；。|：。|\s+[，。；：、]'
scan "Known symbol collision" '\\mathbf\{\\Omega\}\(\\alpha\)'

run_checker "Paragraph structure" check-paragraph-structure.py
run_checker "Heading abbreviations" check-heading-abbreviations.py
run_checker "Sentence length and complexity" check-sentence-length.py --top 30
run_checker "Connective repetition" check-connective-repetition.py --top 8
run_checker "Claim strength" check-claim-strength.py
run_checker "Plain language: defensive wording, stock contrasts and awkward expressions" check-plain-language.py
run_checker "Method descriptions and extra explanations" check-method-exposition.py
run_checker "Mathematical notation and formulas" check-mathematical-notation.py
run_checker "Figure and table references" check-figure-table.py
run_checker "Cross references" check-cross-reference.py
run_checker "Citation consistency" check-citation-consistency.py
run_checker "Number reporting" check-number-reporting.py
run_checker "Unfinished content" check-unfinished-content.py
run_checker "Table numbers" check-table-numbers.py
run_checker "Abbreviation first use" check-abbreviation-first-use.py
run_checker "Terminology consistency" check-terminology-consistency.py
run_checker "Multiple consecutive nouns" check-noun-chains.py
run_checker "Abbreviation frequency" check-abbreviation-frequency.py

echo
echo "Audit complete. First-use, terminology, claim-strength, figure/table, cross-reference, citation and number-reporting rows are candidates: confirm them against the field's established names, the bibliography and the surrounding evidence before editing."
